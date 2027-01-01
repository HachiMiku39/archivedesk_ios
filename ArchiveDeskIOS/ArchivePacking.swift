import Foundation
import Darwin
import CArchive

enum PackingFormat: String, CaseIterable, Identifiable, Sendable {
    case zip, tar
    var id: Self { self }
}

struct PackingItem: Sendable {
    let url: URL
    let path: String
    let size: UInt64
    let isDirectory: Bool
    // Capture from the coordinated source, never from our private 0600 copy.
    let mode: mode_t
    let modified: timespec
    var entry: ArchiveEntry {
        ArchiveEntry(id: 0, path: path, compressedSize: 0, uncompressedSize: size,
                     crc32: 0, compressionMethod: 0, localHeaderOffset: 0)
    }
}

struct PackingSource: Identifiable, Sendable {
    let id: UUID
    let name: String
    let snapshotDirectory: URL
    let items: [PackingItem]
    var bytes: UInt64 { items.reduce(0) { $0 + $1.size } }
}

enum PackingInput {
    /// The name index and suffix cursors live for one selection batch, including
    /// names from earlier selections. Preserve original spelling in the archive.
    struct Names {
        private var keys = Set<String>()
        private var nextSuffix: [String: Int] = [:]

        init<S: Sequence>(_ names: S) throws where S.Element == String {
            for name in names {
                try Task.checkCancellation()
                guard !name.contains("/"), keys.insert(try ArchiveSafety.safeRelativePath(name)).inserted else {
                    throw ArchiveFailure.unsafePath(name)
                }
            }
        }

        mutating func reserve(_ proposed: String) throws -> String {
            guard !proposed.contains("/") else { throw ArchiveFailure.unsafePath(proposed) }
            let key = try ArchiveSafety.safeRelativePath(proposed)
            if keys.insert(key).inserted { return proposed }
            let ext = (proposed as NSString).pathExtension
            let stem = ext.isEmpty ? proposed : (proposed as NSString).deletingPathExtension
            var number = nextSuffix[key] ?? 2
            while number <= ArchiveSafety.maximumEntries + 1 {
                try Task.checkCancellation()
                let candidate = stem + " (\(number))" + (ext.isEmpty ? "" : "." + ext)
                number += 1
                if keys.insert(try ArchiveSafety.safeRelativePath(candidate)).inserted {
                    nextSuffix[key] = number
                    return candidate
                }
            }
            throw ArchiveFailure.resourceLimit("100,000 duplicate source names")
        }
    }

    /// Account for the whole batch before copying a new payload. No need to
    /// repeatedly rebuild a combined validation array for each selected root.
    struct Budget {
        private(set) var count = 0
        private(set) var pathBytes = 0
        private(set) var bytes: UInt64 = 0

        mutating func include(path: String, size: UInt64) throws {
            try Task.checkCancellation()
            guard count < ArchiveSafety.maximumEntries else { throw ArchiveFailure.resourceLimit("100,000 source entries") }
            guard path.utf8.count <= 32 * 1024 * 1024 - pathBytes else { throw ArchiveFailure.resourceLimit("32 MiB source path metadata") }
            guard size <= ArchiveSafety.maximumExpandedBytes - bytes else { throw ArchiveFailure.resourceLimit("256 GiB source bytes") }
            count += 1
            pathBytes += path.utf8.count
            bytes += size
        }

        mutating func include(_ source: PackingSource) throws {
            for item in source.items { try include(path: item.path, size: item.size) }
        }
    }

    /// One immutable private tree per picked root. The provider grant is never
    /// retained after copying; adding sources from another provider is independent.
    static func snapshot(_ url: URL, name: String, coordinated: Bool = true, temporaryRoot: URL = FileManager.default.temporaryDirectory,
                         prior: Budget = Budget(), progress: @escaping ArchiveProgress = { _, _ in }) throws -> PackingSource {
        _ = try ArchiveSafety.safeRelativePath(name)
        guard !name.contains("/") else { throw ArchiveFailure.unsafePath(name) }
        let id = UUID()
        let directory = temporaryRoot.appendingPathComponent("ArchiveDesk-Pack-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: directory) } }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var result: Result<[PackingItem], Error>?
        var coordinationError: NSError?
        let copy: (URL) -> Void = { readable in result = Result { try copyTree(readable, name: name, into: directory, prior: prior, progress: progress) } }
        if coordinated {
            NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError, byAccessor: copy)
        } else { copy(url) } // Host tests only; the app always coordinates picked URLs.
        if let coordinationError { throw coordinationError }
        guard let result else { throw DestinationFailure.invalidDirectory }
        let items = try result.get()
        try Task.checkCancellation()
        succeeded = true
        return PackingSource(id: id, name: name, snapshotDirectory: directory, items: items)
    }

    private static func copyTree(_ root: URL, name: String, into directory: URL, prior: Budget, progress: @escaping ArchiveProgress) throws -> [PackingItem] {
        let fm = FileManager.default
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var pending: [(URL, String)] = [(root, name)]
        var items: [PackingItem] = []
        var budget = prior
        let meter = ExtractionProgress(total: 0, callback: progress)
        while let (inputURL, path) = pending.popLast() {
            try Task.checkCancellation()
            _ = try ArchiveSafety.safeRelativePath(path)
            let values = try inputURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true,
                  inputURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(with: canonicalRoot) else {
                throw ArchiveFailure.unsafePath(path)
            }
            let output = directory.appendingPathComponent(path)
            if values.isDirectory == true {
                var info = stat()
                guard lstat(inputURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw ArchiveFailure.unsafePath(path) }
                try budget.include(path: path + "/", size: 0)
                try fm.createDirectory(at: output, withIntermediateDirectories: false)
                items.append(PackingItem(url: output, path: path + "/", size: 0, isDirectory: true,
                                         mode: info.st_mode & 0o777, modified: info.st_mtimespec))
                let children = try fm.contentsOfDirectory(at: inputURL, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
                guard children.count <= ArchiveSafety.maximumEntries - budget.count - pending.count else { throw ArchiveFailure.resourceLimit("100,000 source entries") }
                for child in children.reversed() { pending.append((child, path + "/" + child.lastPathComponent)) }
            } else {
                guard values.isRegularFile == true else { throw ArchiveFailure.unsafePath(path) }
                let fd = Darwin.open(inputURL.path, O_RDONLY | O_NOFOLLOW)
                guard fd >= 0 else { throw ArchiveFailure.unsafePath(path) }
                let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? input.close() }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw ArchiveFailure.unsafePath(path) }
                let size = UInt64(info.st_size)
                try budget.include(path: path, size: size)
                try StorageBudget.require(size + 16 * 1024 * 1024, at: directory)
                let target = try StorageBudget.createFile(at: output)
                defer { try? target.close() }
                var written: UInt64 = 0
                while true {
                    try Task.checkCancellation()
                    let data = try autoreleasepool { try input.read(upToCount: 256 * 1024) ?? Data() }
                    if data.isEmpty { break }
                    guard UInt64(data.count) <= size - written else { throw ArchiveFailure.malformed("The source file changed while being copied.") }
                    try autoreleasepool { try target.write(contentsOf: data) }
                    written += UInt64(data.count)
                    meter.advance(data.count)
                }
                guard written == size else { throw ArchiveFailure.malformed("The source file changed while being copied.") }
                try target.synchronize()
                items.append(PackingItem(url: output, path: path, size: size, isDirectory: false,
                                         mode: info.st_mode & 0o777, modified: info.st_mtimespec))
            }
        }
        _ = try ArchiveSafety.validate(entries: items.lazy.map(\.entry), archiveBytes: 0)
        meter.complete()
        return items
    }
}

enum ArchivePacker {
    static func create(sources: [PackingSource], format: PackingFormat, name: String, in outputRoot: URL,
                       progress: @Sendable (UInt64, UInt64) -> Void = { _, _ in }) throws -> URL {
        guard !sources.isEmpty, !name.contains("/"), !name.contains("\\") else { throw ArchiveFailure.unsafePath(name) }
        _ = try ArchiveSafety.safeRelativePath(name)
        let filename = name + "." + format.rawValue
        _ = try ArchiveSafety.safeRelativePath(filename)
        let items = sources.lazy.flatMap(\.items)
        guard items.reduce(0, { $0 + $1.path.utf8.count }) <= 32 * 1024 * 1024 else { throw ArchiveFailure.resourceLimit("32 MiB source path metadata") }
        let total = try ArchiveSafety.validate(entries: items.lazy.map(\.entry), archiveBytes: 0)
        try Task.checkCancellation()
        let values = try outputRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw DestinationFailure.invalidDirectory }
        // Include per-entry overhead and headroom; disk-write failures still roll back.
        let overhead = UInt64(items.count) * 8192 + 16 * 1024 * 1024
        try StorageBudget.require(total + overhead, at: outputRoot)
        let stage = outputRoot.appendingPathComponent(".ArchiveDesk-Pack-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        do {
        let file = stage.appendingPathComponent(filename)
        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        errno = 0
        guard let locale = archivedesk_codec_enter_utf8_locale() else {
            throw ArchiveFailure.codecInitialization("UTF-8 locale", errno, UInt64(archivedesk_codec_live_bytes()))
        }
        defer { archivedesk_codec_leave_utf8_locale(locale) }
        errno = 0
        guard let writer = archive_write_new() else {
            throw ArchiveFailure.codecInitialization("archive_write_new", errno, UInt64(archivedesk_codec_live_bytes()))
        }
        defer { archive_write_free(writer) }
        func check(_ status: Int32) throws {
            guard status == ARCHIVE_OK else {
                throw ArchiveFailure.malformed(archive_error_string(writer).map { String(cString: $0) } ?? "Archive creation failed.")
            }
        }
        if format == .zip {
            try check(archive_write_set_format_zip(writer))
            try check(archive_write_set_options(writer, "zip:compression=deflate"))
        } else { try check(archive_write_set_format_pax_restricted(writer)) }
        try check(archive_write_open_fd(writer, fd))
        var processed: UInt64 = 0
        var lastProgressTime = ProcessInfo.processInfo.systemUptime
        progress(0, total)
        for item in items {
            try Task.checkCancellation()
            errno = 0
            guard let entry = archive_entry_new() else {
                throw ArchiveFailure.codecInitialization("archive_entry_new", errno, UInt64(archivedesk_codec_live_bytes()))
            }
            defer { archive_entry_free(entry) }
            item.path.withCString { archive_entry_set_pathname_utf8(entry, $0) }
            archive_entry_set_filetype(entry, item.isDirectory ? UInt32(S_IFDIR) : UInt32(S_IFREG))
            archive_entry_set_perm(entry, item.mode & 0o777)
            archive_entry_set_mtime(entry, item.modified.tv_sec, item.modified.tv_nsec)
            archive_entry_set_size(entry, Int64(item.size))
            try check(archive_write_header(writer, entry))
            if !item.isDirectory {
                let inputFD = Darwin.open(item.url.path, O_RDONLY | O_NOFOLLOW)
                guard inputFD >= 0 else { throw ArchiveFailure.unsafePath(item.path) }
                let input = FileHandle(fileDescriptor: inputFD, closeOnDealloc: true)
                defer { try? input.close() }
                var fileBytes: UInt64 = 0
                while true {
                    try Task.checkCancellation()
                    let data = try autoreleasepool { try input.read(upToCount: 256 * 1024) ?? Data() }
                    if data.isEmpty { break }
                    guard UInt64(data.count) <= item.size - fileBytes else { throw ArchiveFailure.malformed("The packing snapshot changed.") }
                    try data.withUnsafeBytes { buffer in
                        var offset = 0
                        while offset < data.count {
                            try Task.checkCancellation()
                            let count = archive_write_data(writer, buffer.baseAddress!.advanced(by: offset), data.count - offset)
                            guard count > 0 else { throw ArchiveFailure.malformed("Writing archive data failed.") }
                            offset += count
                        }
                    }
                    fileBytes += UInt64(data.count); processed += UInt64(data.count)
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastProgressTime >= 0.1 {
                        progress(processed, total); lastProgressTime = now
                    }
                }
                guard fileBytes == item.size else { throw ArchiveFailure.malformed("The packing snapshot changed.") }
            }
            try check(archive_write_finish_entry(writer))
        }
        try check(archive_write_close(writer))
        try output.synchronize(); try output.close()
        try Task.checkCancellation()
        let destination = outputRoot.appendingPathComponent("Packed-\(UUID())", isDirectory: true)
        try FileManager.default.moveItem(at: stage, to: destination)
        progress(total, total)
        return destination.appendingPathComponent(filename)
        } catch {
            let original = error
            do { try FileManager.default.removeItem(at: stage) }
            catch { throw ExtractionRollbackFailure(stagingFolder: stage.lastPathComponent, cause: original.localizedDescription, packing: true) }
            throw original
        }
    }
}

extension CoordinatedFileAccess {
    static func pack(sources: [PackingSource], format: PackingFormat, name: String, to folder: URL,
                     progress: @escaping @Sendable (UInt64, UInt64) -> Void) throws -> URL {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        _ = try DestinationPolicy.validate(folder)
        var error: NSError?
        var result: Result<URL, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [.forMerging], error: &error) { writable in
            result = Result {
                _ = try DestinationPolicy.validate(writable)
                return try ArchivePacker.create(sources: sources, format: format, name: name, in: writable, progress: progress)
            }
        }
        if let error { throw error }
        guard let result else { throw DestinationFailure.invalidDirectory }
        return try result.get()
    }
}
