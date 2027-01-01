import Foundation
import CArchive

struct ArchiveEntry: Identifiable, Hashable, Sendable {
    let id: Int
    let path: String
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let crc32: UInt32
    let compressionMethod: UInt16
    let localHeaderOffset: UInt64
    var flags: UInt16 = 0
    var isLink: Bool = false
    var rawName: Data = Data()
    var nativeFormat: String? = nil
    var hasCRC: Bool = true
    var passwordDecodable: Bool = false
    var isDirectory: Bool { path.hasSuffix("/") }
    var isEncrypted: Bool { flags & 0x41 != 0 }
    var isExtractable: Bool { (!isEncrypted || passwordDecodable) && !isLink && (isDirectory || compressionMethod == 0 || compressionMethod == 8 || nativeFormat != nil) }
    var methodName: String {
        if nativeFormat != nil { return String(localized: "Native format decoder") }
        if compressionMethod == 0 { return String(localized: "Stored") }
        if compressionMethod == 8 { return "Deflate" }
        return String(localized: "Not yet supported")
    }
}

enum WorkspaceSection: String, CaseIterable, Identifiable {
    case files, packing, tasks, information
    var id: Self { self }
    var title: String {
        switch self {
        case .files: return String(localized: "Files")
        case .packing: return String(localized: "Create archive")
        case .tasks: return String(localized: "Tasks")
        case .information: return String(localized: "Information")
        }
    }
    var symbol: String {
        switch self { case .files: "archivebox"; case .packing: "archivebox.fill"; case .tasks: "list.bullet.rectangle"; case .information: "info.circle" }
    }
}

enum CollisionPolicy: Sendable { case skip, replace, keepBoth }

/// Capture the user's extraction scope before presenting a destination/password.
enum ArchiveExtractionScope: Equatable, Sendable {
    case entry(String), folder(String), items(Set<String>), all

    /// Convenience for one-off callers without an open container. Interactive
    /// callers use the index already attached to their archive snapshot.
    func entries(in archive: [ArchiveEntry]) -> [ArchiveEntry] {
        guard let paths = try? ArchiveSelectionIndex(archive).paths(for: self) else { return [] }
        return archive.filter { paths.contains($0.path) }
    }
}

/// Built after validation on the opening worker. Retains just one COW reference
/// to entries, sorted offsets and two prefix counts. A subtree occupies a
/// contiguous interval, including an explicit empty directory if present.
/// Never reorder entries sent to decoders (especially solid archives).
struct ArchiveSelectionIndex: Sendable {
    struct Availability: Equatable {
        var allowed: Bool
        var needsPassword: Bool
    }
    private let entries: [ArchiveEntry]
    private let order: [Int]
    private let unavailable: [Int32]
    private let encrypted: [Int32]

    init(_ entries: [ArchiveEntry], headersEncrypted: Bool = false) throws {
        self.entries = entries
        try Task.checkCancellation()
        var comparisons = 0
        let offsets = try entries.indices.sorted {
            comparisons += 1
            if comparisons.isMultiple(of: 4096) { try Task.checkCancellation() }
            return entries[$0].path < entries[$1].path
        }
        var blocked: [Int32] = [0], locked: [Int32] = [0]
        blocked.reserveCapacity(entries.count + 1)
        locked.reserveCapacity(entries.count + 1)
        for offset in offsets {
            try Task.checkCancellation()
            let entry = entries[offset]
            blocked.append(blocked[blocked.count - 1] + (entry.isExtractable ? 0 : 1))
            locked.append(locked[locked.count - 1] + (headersEncrypted || entry.isEncrypted ? 1 : 0))
        }
        order = offsets
        unavailable = blocked
        encrypted = locked
    }

    private func lowerBound(_ key: String) -> Int {
        var low = 0, high = order.count
        while low < high {
            let mid = low + (high - low) / 2
            if entries[order[mid]].path < key { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func entry(_ path: String) -> ArchiveEntry? {
        let offset = lowerBound(path)
        guard offset < order.count, entries[order[offset]].path == path else { return nil }
        return entries[order[offset]]
    }

    private func range(_ path: String, directory: Bool? = nil) -> Range<Int> {
        if directory != true {
            let offset = lowerBound(path)
            if offset < order.count, entries[order[offset]].path == path,
               directory == false || !path.hasSuffix("/") { return offset..<(offset + 1) }
            if directory == false { return 0..<0 }
        }
        guard !path.isEmpty else { return 0..<0 }
        // In Swift string ordering the next scalar after "/" is "0".
        // Using two lower bounds also handles filenames starting with a
        // combining mark, for which Character-based hasPrefix can be false.
        let folder = path.hasSuffix("/") ? String(path.dropLast()) : path
        return lowerBound(folder + "/")..<lowerBound(folder + "0")
    }

    private func visit(_ scope: ArchiveExtractionScope, _ body: (Range<Int>) throws -> Void) rethrows {
        switch scope {
        case .entry(let path): try body(range(path, directory: false))
        case .folder(let path): try body(range(path, directory: true))
        case .items(let paths): for path in paths { try body(range(path)) }
        case .all: try body(order.indices)
        }
    }

    func availability(for scope: ArchiveExtractionScope) -> Availability {
        var found = false, blocked = false, locked = false
        visit(scope) { range in
            found = found || !range.isEmpty
            blocked = blocked || unavailable[range.upperBound] != unavailable[range.lowerBound]
            locked = locked || encrypted[range.upperBound] != encrypted[range.lowerBound]
        }
        return Availability(allowed: found && !blocked, needsPassword: locked)
    }

    /// Materialize only for a confirmed operation, never on the UI thread.
    func paths(for scope: ArchiveExtractionScope) throws -> Set<String> {
        try Task.checkCancellation()
        var ranges: [Range<Int>] = []
        try visit(scope) { range in
            try Task.checkCancellation()
            if !range.isEmpty { ranges.append(range) }
        }
        var result = Set<String>()
        var end = 0
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.upperBound > end {
            for offset in max(end, range.lowerBound)..<range.upperBound {
                try Task.checkCancellation()
                result.insert(entries[order[offset]].path)
            }
            end = range.upperBound
        }
        return result
    }
}

enum ArchivePreviewKind: Sendable {
    case text, image, audio, video
    static func forPath(_ path: String) -> Self? {
        switch (path as NSString).pathExtension.lowercased() {
        case "txt", "md", "json", "xml", "csv", "log", "swift", "plist", "yaml", "yml": .text
        case "jpg", "jpeg", "png", "webp": .image
        case "flac", "mp3", "m4a", "aac", "wav", "ogg", "opus": .audio
        case "mp4", "mov", "mkv", "webm": .video
        default: nil
        }
    }
}

enum ArchiveEncoding: String, CaseIterable, Identifiable, Sendable {
    case auto, utf8 = "UTF-8", utf16LE = "UTF-16LE", utf16BE = "UTF-16BE"
    case gb18030 = "GB18030", gbk = "GBK", shiftJIS = "CP932", big5 = "BIG5", korean = "CP949"
    case cp437 = "CP437", cp850 = "CP850", western = "WINDOWS-1252", cp866 = "CP866", cyrillic = "WINDOWS-1251"
    var id: Self { self }
    var title: String { self == .auto ? String(localized: "Auto") : rawValue }
    static var filenameOptions: [Self] { allCases.filter { $0 != .utf16LE && $0 != .utf16BE } }
    private static let commonHan: Set<UInt32> = Set("的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经之进着等部度家电力里如水化高自二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天日那社义事平形相全表间样与关各重新线内数正心看原文无位入常你压缩文件目录读刷砖最说明书核硬版本再对应固件音楽日本語説明書測試檔案資料繁體中文".unicodeScalars.map(\.value))

    /// Strict, bounded conversion through the already-linked open-source iconv
    /// implementation. Never use replacement characters or //IGNORE.
    static func convert(_ data: Data, from: String, to: String) -> Data? {
        // UTF-8 round-trip input can be larger than the original legacy bytes.
        guard data.count <= 1024 * 1024 else { return nil }
        let descriptor = iconv_open(to, from)
        guard descriptor != OpaquePointer(bitPattern: -1), let descriptor else { return nil }
        defer { iconv_close(descriptor) }
        var input = Array(data), output = [UInt8](repeating: 0, count: max(16, data.count * 4 + 16))
        var remaining = input.count, available = output.count
        let status = input.withUnsafeMutableBytes { source in
            output.withUnsafeMutableBytes { destination in
                var sourcePointer = source.baseAddress?.assumingMemoryBound(to: CChar.self)
                var destinationPointer = destination.baseAddress?.assumingMemoryBound(to: CChar.self)
                return iconv(descriptor, &sourcePointer, &remaining, &destinationPointer, &available)
            }
        }
        guard status == 0, remaining == 0 else { return nil }
        return Data(output.prefix(output.count - available))
    }
    func decode(_ data: Data) -> String? {
        guard data.count <= 256 * 1024, self != .auto, let bytes = Self.convert(data, from: rawValue, to: "UTF-8"),
              let text = String(data: bytes, encoding: .utf8),
              Self.convert(bytes, from: "UTF-8", to: rawValue) == data else { return nil }
        return text
    }
    /// Conservative fallback, not universal encoding detection. Short/ambiguous
    /// names retain CP437; the user can override the choice independently.
    static func guess(_ data: Data) -> Self? {
        guard data.filter({ $0 >= 128 }).count >= 4 else { return nil }
        var candidates: [(Self, Int)] = []
        for encoding: Self in [.gb18030, .shiftJIS, .big5, .korean] {
            if Task.isCancelled { return nil }
            guard let text = encoding.decode(data) else { continue }
            var score = 0
            for scalar in text.unicodeScalars {
                let n = scalar.value
                if commonHan.contains(n) { score += 6 }
                else if (0x4e00...0x9fff).contains(n) { score += 1 }
                else if (0x3040...0x30ff).contains(n) || (0xac00...0xd7af).contains(n) { score += 4 }
                else if (0xff61...0xff9f).contains(n) { score -= 3 }
                else if n >= 128 { score -= 4 }
            }
            candidates.append((encoding, score))
        }
        candidates.sort { $0.1 > $1.1 }
        guard let first = candidates.first, first.1 >= 8,
              candidates.count == 1 || first.1 - candidates[1].1 >= 3 else { return nil }
        return first.0
    }
}

/// Unicode uses Swift codecs; legacy text uses strict iconv, bounded to 256 KiB.
enum ArchiveTextPreview {
    static func decode(_ data: Data, encoding: ArchiveEncoding = .auto) -> String? {
        guard data.count <= 256 * 1024 else { return nil }
        let result: String?
        if encoding != .auto { result = encoding.decode(data) }
        else { result = unicode(data) ?? (hasBOM(data) ? nil : ArchiveEncoding.guess(data)?.decode(data)) }
        guard let result, !result.unicodeScalars.contains(where: {
            $0.value == 0 || ($0.value < 32 && ![9, 10, 13].contains($0.value)) || (127...159).contains($0.value)
        }) else { return nil }
        return result
    }
    private static func hasBOM(_ data: Data) -> Bool {
        data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) || data.starts(with: [0xef, 0xbb, 0xbf])
    }
    private static func unicode(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            guard data.count % 2 == 0 else { return nil }
            let little = data.first == 0xff
            let bytes = Array(data.dropFirst(2))
            let units = stride(from: 0, to: bytes.count, by: 2).map { i in
                little ? UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8 : UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1])
            }
            let text = String(decoding: units, as: UTF16.self)
            return Array(text.utf16) == units ? text : nil
        }
        let bytes = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data[...]
        let text = String(decoding: bytes, as: UTF8.self)
        return text.utf8.elementsEqual(bytes) ? text : nil
    }
}

/// Navigation belongs to the workspace, not the presentation or device pose.
struct ArchiveNavigation: Equatable, Sendable {
    var folder = ""
    var selection: String?
    var search = ""

    mutating func enter(_ path: String) {
        folder = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        selection = nil
        search = ""
    }
    mutating func goUp() { enter((folder as NSString).deletingLastPathComponent) }
}

struct BrowserItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let isDirectory: Bool
    let entry: ArchiveEntry?
}

enum ArchiveBrowser {
    static func items(entries: [ArchiveEntry], navigation: ArchiveNavigation) -> [BrowserItem] {
        guard let rows = try? folderItems(entries: entries, folder: navigation.folder) else { return [] }
        return (try? search(rows, query: navigation.search)) ?? []
    }
    static func folderItems(entries: [ArchiveEntry], folder: String) throws -> [BrowserItem] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        let prefixLength = prefix.utf8.count
        var items: [String: BrowserItem] = [:]
        for entry in entries {
            try Task.checkCancellation()
            // Separators are individual scalars even when the next filename
            // begins with a combining mark. The validator preserves raw spelling.
            let bytes = entry.path.utf8
            guard bytes.starts(with: prefix.utf8) else { continue }
            let suffix = bytes.dropFirst(prefixLength)
            guard !suffix.isEmpty else { continue }
            let end = suffix.firstIndex(of: UInt8(ascii: "/")) ?? suffix.endIndex
            let name = String(decoding: suffix[..<end], as: UTF8.self)
            let directory = end != suffix.endIndex
            let path = prefix + name
            items[path] = BrowserItem(path: path, name: name, isDirectory: directory, entry: directory ? nil : entry)
        }
        let sorted = items.values.sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        try Task.checkCancellation()
        return sorted
    }
    static func search(_ items: [BrowserItem], query: String) throws -> [BrowserItem] {
        try Task.checkCancellation()
        guard !query.isEmpty else { return items }
        return try items.filter {
            try Task.checkCancellation()
            return $0.name.localizedStandardContains(query)
        }
    }
}

enum ArchiveFailure: LocalizedError {
    case malformed(String), unsafePath(String), unsupported(String), capacity, memoryLimit, codecInitialization(String, Int32, UInt64), resourceLimit(String), storageSpace(UInt64, UInt64), crcMismatch(String), cancelled
    var errorDescription: String? {
        switch self {
        case .malformed(let message): message
        case .unsafePath(let path): "Unsafe archive path: \(path)"
        case .unsupported(let message): message
        case .capacity: String(localized: "The operation exceeded an application resource limit. This does not mean the disk is full.")
        case .memoryLimit: String(localized: "The decoder could not allocate memory within the app's safety budget. Free disk space cannot resolve this memory limit.")
        case .codecInitialization(let step, let code, let live): String(localized: "Archive engine initialization failed.") + "\n" + step + "; errno=" + String(code) + (code != 0 ? " (" + NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription + ")" : "") + "; " + String(localized: "Codec memory in use:") + " " + live.formatted(.byteCount(style: .memory))
        case .resourceLimit(let detail): String(localized: "Application safety limit exceeded:") + " " + detail
        case .storageSpace(let needed, let available): String(localized: "Not enough space on the destination volume.") + " " + String(localized: "Required:") + " " + needed.formatted(.byteCount(style: .file)) + "; " + String(localized: "Available:") + " " + available.formatted(.byteCount(style: .file))
        case .crcMismatch(let path): "CRC verification failed for \(path)."
        case .cancelled: "The operation was cancelled."
        }
    }
}
