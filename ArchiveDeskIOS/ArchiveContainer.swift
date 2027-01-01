import Foundation

/// Immutable snapshot plus a format-specific, in-process reader.
enum ArchiveContainer: Sendable {
    case zip(ZIPArchive)
    case native(MultiFormatArchive)
    case rar(RARArchive)

    var url: URL { switch self { case .zip(let a): a.url; case .native(let a): a.url; case .rar(let a): a.url } }
    var entries: [ArchiveEntry] { switch self { case .zip(let a): a.entries; case .native(let a): a.entries; case .rar(let a): a.entries } }
    var selectionIndex: ArchiveSelectionIndex {
        switch self { case .zip(let a): a.selectionIndex; case .native(let a): a.selectionIndex; case .rar(let a): a.selectionIndex }
    }
    var formatName: String { switch self { case .zip: "ZIP"; case .native(let a): a.formatName; case .rar(let a): a.formatName } }
    func requiresPassword(_ entry: ArchiveEntry) -> Bool {
        if case .rar(let rar) = self { return rar.requiresPassword(entry) }
        return entry.isEncrypted
    }

    static func open(url: URL, password: String? = nil, zipEncoding: ArchiveEncoding = .auto) throws -> Self {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let signature = try handle.read(upToCount: 8) ?? Data()
        if signature.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07]) {
            return .rar(try RARArchive.open(url: url, password: password))
        }
        // Keep the stricter existing ZIP central/local-header validation.
        if signature.starts(with: [0x50, 0x4b]) || ["zip", "zipx", "ipa", "apk", "jar", "epub"].contains(url.pathExtension.lowercased()) {
            return .zip(try ZIPArchive.open(url: url, filenameEncoding: zipEncoding))
        }
        return .native(try MultiFormatArchive.open(url: url))
    }
    func previewText(_ entry: ArchiveEntry, password: String? = nil) throws -> String? {
        switch self { case .zip(let a): try a.previewText(entry); case .native(let a): try a.previewText(entry); case .rar(let a): try a.previewText(entry, password: password) }
    }
    func previewTextBytes(_ entry: ArchiveEntry, password: String? = nil) throws -> Data? {
        switch self { case .zip(let a): try a.previewTextBytes(entry); case .native(let a): try a.previewTextBytes(entry); case .rar(let a): try a.previewTextBytes(entry, password: password) }
    }
    func extract(paths: Set<String>? = nil, outputRoot: URL, createOutputRoot: Bool = true, password: String? = nil,
                 progress: @escaping ArchiveProgress = { _, _ in }, direct: DirectExtractionOutput? = nil) throws -> URL {
        switch self {
        case .zip(let a): try a.extract(paths: paths, outputRoot: outputRoot, createOutputRoot: createOutputRoot, progress: progress, direct: direct)
        case .native(let a): try a.extract(paths: paths, outputRoot: outputRoot, createOutputRoot: createOutputRoot, progress: progress, direct: direct)
        case .rar(let a): try a.extract(paths: paths, outputRoot: outputRoot, createOutputRoot: createOutputRoot, password: password, progress: progress, direct: direct)
        }
    }
    func extractForUser(paths: Set<String>? = nil, outputRoot: URL, createOutputRoot: Bool = true,
                        destinationKind: DestinationKind = .appDocuments, password: String? = nil,
                        progress: @escaping ArchiveProgress = { _, _ in }, mergeExisting: Bool, useStaging: Bool = false,
                        conflict: (String) throws -> ExtractionConflictChoice) throws -> ExtractionResult {
        try Task.checkCancellation()
        let selected = paths.map { requested in entries.filter { requested.contains($0.path) } } ?? entries
        if useStaging && !mergeExisting {
            let decoded = try extract(paths: paths, outputRoot: outputRoot, createOutputRoot: createOutputRoot,
                                      password: password, progress: progress)
            return ExtractionResult(directory: decoded, destination: destinationKind, savedCount: selected.count, skippedCount: 0)
        }
        if createOutputRoot { try FileManager.default.createDirectory(at: outputRoot, withIntermediateDirectories: true) }
        try ExtractionPublication.checkDirectory(outputRoot)
        let destination = mergeExisting ? outputRoot : outputRoot.appendingPathComponent("Extracted-" + UUID().uuidString, isDirectory: true)
        if !mergeExisting { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false) }
        let plan = try DirectExtractionOutput(entries: selected, directory: destination, conflict: conflict)
        let result = ExtractionResult(directory: destination, destination: destinationKind,
                                      savedCount: selected.count - plan.existingDirectories - plan.skipped.count,
                                      skippedCount: plan.skipped.count)
        try Task.checkCancellation()
        if result.allSkipped {
            progress(0, 0)
            return result
        }
        // Trim skipped members once, ahead of every reader's capacity check.
        // Solid codecs may still read through them to reach later members.
        let included = plan.skipped.isEmpty ? paths : Set(selected.lazy.map(\.path).filter { !plan.skipped.contains($0) })
        let decoded = try extract(paths: included, outputRoot: destination, createOutputRoot: false,
                                  password: password, progress: progress, direct: useStaging ? nil : plan)
        guard useStaging else { return result }
        do {
            try ExtractionPublication.merge(decoded, using: plan)
            try FileManager.default.removeItem(at: decoded)
            return result
        } catch {
            let original = error
            if FileManager.default.fileExists(atPath: decoded.path) {
                do { try FileManager.default.removeItem(at: decoded) }
                catch { throw ExtractionRollbackFailure(stagingFolder: decoded.lastPathComponent, cause: original.localizedDescription) }
            }
            throw original
        }
    }
}
