import Foundation

@main
@MainActor
enum CoreVerification {
    static var checks = 0
    static func check(_ condition: Bool, _ message: String) {
        precondition(condition, message); checks += 1
    }
    static func rejects(_ message: String, _ body: () throws -> Void) {
        do { try body(); fatalError("Accepted: \(message)") } catch { checks += 1 }
    }

    @MainActor static func main() async throws {
        var meter = TransferMeter(now: 10)
        let live = meter.sample(bytes: 100, total: 200, now: 11)
        check(live.bytesPerSecond == 100 && live.fraction == 0.5, "Live transfer speed / fraction")
        let verifying = meter.sample(bytes: 200, total: 200, now: 12)
        check(verifying.fraction! < 1, "All bytes do not mean verified / committed")
        let committed = meter.sample(bytes: 200, total: 200, now: 14, finished: true, succeeded: true)
        check(committed.fraction == 1 && committed.bytesPerSecond == 50 && committed.seconds == 4, "Final average / commit")
        var emptyMeter = TransferMeter(now: 0)
        check(emptyMeter.sample(bytes: 0, total: 0, now: 0).fraction == nil, "Unknown / empty progress is indeterminate")
        check(emptyMeter.sample(bytes: 0, total: 0, now: 1, finished: true, succeeded: true).fraction == 1, "Empty archive completion")
        var stoppedMeter = TransferMeter(now: 1)
        let stopped = stoppedMeter.sample(bytes: 50, total: 100, now: 0, finished: true)
        check(stopped.bytesPerSecond == 0 && stopped.seconds == 0 && stopped.fraction == 0.5 && !stopped.succeeded, "Cancelled task / invalid time")
        let mailbox = ProgressMailbox()
        DispatchQueue.concurrentPerform(iterations: 1000) { index in mailbox.update(UInt64(index), UInt64(index * 2)) }
        let sample = mailbox.read()
        check(sample.bytes * 2 == sample.total, "Thread-safe bounded progress snapshot")
        check(MemoryPolicy.shouldStop(headroom: 63 * 1024 * 1024) && !MemoryPolicy.shouldStop(headroom: nil), "Low memory / unknown budget")
        check(!MemoryPolicy.allowsNewWork(headroom: 128 * 1024 * 1024) && MemoryPolicy.allowsNewWork(headroom: nil), "New task / preview memory policy")
        check(!MemoryPolicy.shouldStop(headroom: 64 * 1024 * 1024) && MemoryPolicy.allowsNewWork(headroom: 192 * 1024 * 1024),
              "Memory threshold boundaries")
        let preview = MediaPreviewModel()
        let previewID = preview.reset()
        check(preview.control(generation: previewID) == nil, "Empty preview does not keep a decoder worker alive")
        let previewInfo = ArchiveMediaInfo(hasVideo: true, hasAudio: false, width: 640, height: 360, duration: 1,
            videoCodec: "test", audioCodec: "", sampleRate: 0, channels: 0, bitRate: 0, tags: [], tagsLimited: false)
        preview.ready(previewInfo, kind: .video, budget: MediaPreviewBudget.choose(physicalMemory: 6 * 1024 * 1024 * 1024,
            headroom: nil, lowPower: false, thermalLimited: false), generation: previewID)
        check(preview.control(generation: previewID) != nil, "Ready preview accepts decoder controls")
        let frame = ArchiveMediaFrame(kind: 1, bytes: Data(repeating: 0, count: 4), width: 1, height: 1,
                                     samples: 0, time: 0, duration: 0.1)
        preview.seek(to: 0.5)
        try preview.show(frame, generation: previewID, serial: 0)
        check(preview.image == nil, "A thumbnail decoded before a newer seek cannot update the preview")
        check(!preview.fail(MediaPreviewFailure.limit, generation: previewID, serial: 0) && preview.phase == .ready,
              "A late error from a superseded seek leaves the current preview playable")
        try preview.show(frame, generation: previewID, serial: 1)
        check(preview.image != nil, "The current seek can publish its thumbnail")
        preview.fail(MediaPreviewFailure.limit, generation: previewID)
        check(preview.control(generation: previewID) == nil, "Failed presentation lets decoder worker release staged media")
        check(preview.drain(generation: previewID, serial: 1, end: 1), "EOF drain exits after presentation failure")
        let consumerExited = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { try await preview.consume(frame, generation: previewID, serial: 1); return true }
            group.addTask { try await Task.sleep(for: .seconds(2)); return false }
            defer { group.cancelAll() }
            return try await group.next()
        }
        check(consumerExited == true, "A failed presentation releases a waiting frame without requiring another selection")
        var sampler = ProcessSampler()
        let baseline = sampler.sample()
        check(baseline.cpuPercent == nil && (baseline.memoryBytes ?? 0) > 0, "First process CPU sample / footprint")
        let burn = Data(repeating: 0x6a, count: 256 * 1024)
        let until = ProcessInfo.processInfo.systemUptime + 0.2
        var checksum: UInt32 = 0
        while ProcessInfo.processInfo.systemUptime < until { checksum ^= CRC32.checksum(burn) }
        let active = sampler.sample()
        check((active.cpuPercent ?? 0) > 10 && active.cpuPercent!.isFinite, "Process CPU measures real work")
        _ = checksum
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveDesk-Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        func open(_ data: Data, name: String = UUID().uuidString) throws -> ZIPArchive {
            let url = temporary.appendingPathComponent(name + ".zip")
            try data.write(to: url)
            return try ZIPArchive.open(url: url)
        }
        let root = temporary.appendingPathComponent("outputs")

        check(CRC32.checksum(Data("123456789".utf8)) == 0xcbf43926, "CRC standard vector")
        let first = Data("1234".utf8).withUnsafeBytes { CRC32.update(bytes: $0) }
        check(Data("56789".utf8).withUnsafeBytes { CRC32.update(first, bytes: $0) } == 0xcbf43926, "Incremental CRC")
        for path in ["../escape", "/absolute", "A//B", "\\escape", "a/./b", "a\0b", "C:/escape", "/", "a/../b"] {
            rejects(path) { _ = try ArchiveSafety.safeRelativePath(path) }
        }

        let text = Data("ArchiveDesk\n".utf8)
        check(ArchiveTextPreview.decode(Data([0xff, 0xfe, 0x41, 0, 0x2c, 0x67])) == "A本", "Pure Swift UTF-16LE BOM preview")
        check(ArchiveTextPreview.decode(Data([0xfe, 0xff, 0, 0x41, 0x67, 0x2c])) == "A本", "Pure Swift UTF-16BE BOM preview")
        check(ArchiveTextPreview.decode(Data([0xff, 0xfe, 0])) == nil, "Reject truncated UTF-16")
        check(ArchiveTextPreview.decode(Data([0xff, 0xfe, 0, 0xd8])) == nil, "Reject unpaired UTF-16 surrogate")
        check(ArchiveTextPreview.decode(Data([0xc0, 0x80])) == nil, "Reject malformed UTF-8")
        var encryptedEntry = ArchiveEntry(id: 99, path: "visible.jpeg", compressedSize: 1, uncompressedSize: 1, crc32: 0, compressionMethod: 0, localHeaderOffset: 0)
        encryptedEntry.flags = 1
        check(ArchiveContainer.zip(try open(DebugArchiveFixture.bytes([]))).requiresPassword(encryptedEntry) && !encryptedEntry.isExtractable, "Visible encrypted ZIP filename cannot bypass password or unsupported decoder gates")
        let fixture = DebugArchiveFixture.bytes([("Folder/Readme.txt", text), ("Folder/日本語.txt", Data("日本語".utf8)), ("empty.bin", Data())])
        let archive = try open(fixture)
        check(archive.entries.count == 3, "Index count")
        check(ArchiveExtractionScope.folder("Folder").entries(in: archive.entries).count == 2, "Folder extraction includes implicit subdirectory files")
        check(ArchiveExtractionScope.folder("Fold").entries(in: archive.entries).isEmpty, "Folder extraction respects component boundaries")
        check(ArchiveExtractionScope.all.entries(in: archive.entries).count == 3, "Whole archive extraction")
        check(ArchiveExtractionScope.items(["Folder", "Folder/Readme.txt", "empty.bin"]).entries(in: archive.entries).count == 3, "Mixed folder/file selection deduplicates overlapping children")
        check(ArchiveExtractionScope.items(["Folder/日本語.txt"]).entries(in: archive.entries).count == 1, "Individual selection excludes siblings")
        check(ArchiveExtractionScope.items([]).entries(in: archive.entries).isEmpty, "Empty multi-selection")
        let initializationError = ArchiveFailure.codecInitialization("UTF-8 locale", 2, 0).localizedDescription
        check(initializationError.contains("UTF-8 locale") && initializationError.contains("errno=2") && !initializationError.contains("safety budget"), "Locale failure is not a claim of exhausted decoder budget")
        check(try archive.previewText(archive.entries[0]) == "ArchiveDesk\n", "Verified preview")
        let extractedProgress = ProgressMailbox()
        let output = try archive.extract(outputRoot: root, progress: { extractedProgress.update($0, $1) })
        check(extractedProgress.read().bytes == archive.entries.reduce(0) { $0 + $1.uncompressedSize }, "Stored ZIP output byte progress")
        check(try Data(contentsOf: output.appendingPathComponent("Folder/Readme.txt")) == text, "Preserved filename case")
        check(FileManager.default.fileExists(atPath: output.appendingPathComponent("empty.bin").path), "Zero byte output")

        let container = ArchiveContainer.zip(archive)
        for staged in [false, true] {
            let destination = root.appendingPathComponent("save-during-prompt-\(staged)")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let edited = destination.appendingPathComponent("empty.bin")
            try Data("old".utf8).write(to: edited)
            do {
                _ = try container.extractForUser(paths: ["empty.bin"], outputRoot: destination, mergeExisting: true,
                                                 useStaging: staged, conflict: { _ in
                    try Data("new".utf8).write(to: edited, options: .atomic)
                    return .replace
                })
                fatalError("Accepted a conflict decision for an older version")
            } catch DestinationFailure.changed {
                check(try Data(contentsOf: edited) == Data("new".utf8), "Keep the concurrent save")
                check(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["empty.bin"], "No stale backup or staging directory")
            }
            for mode in ["mixed", "all", "cancel"] {
                FileHandle.standardError.write(Data("CONFLICT CASE staged=\(staged) mode=\(mode)\n".utf8))
                let destination = root.appendingPathComponent("conflicts-\(staged)-\(mode)")
                try FileManager.default.createDirectory(at: destination.appendingPathComponent("Folder"), withIntermediateDirectories: true)
                let old = Data("original file".utf8)
                for name in ["Folder/Readme.txt", "Folder/日本語.txt"] { try old.write(to: destination.appendingPathComponent(name)) }
                var prompts = 0
                do {
                    let measured = ProgressMailbox()
                    let receipt = try container.extractForUser(outputRoot: destination, createOutputRoot: false,
                        progress: { measured.update($0, $1) }, mergeExisting: true, useStaging: staged, conflict: { path in
                        prompts += 1
                        if mode == "cancel" { return .cancel }
                        if mode == "all" { return .replaceAll }
                        return path == "Folder/Readme.txt" ? .replace : .skip
                    })
                    check(mode != "cancel" && receipt.directory == destination, "Merged extraction returns selected directory")
                    let skipped = mode == "mixed" ? 1 : 0
                    let savedBytes = UInt64(text.count + (skipped == 0 ? Data("日本語".utf8).count : 0))
                    check(receipt.savedCount == 3 - skipped && receipt.skippedCount == skipped, "Mixed outcome counts include empty files")
                    check(measured.read().bytes == savedBytes && measured.read().total == savedBytes, "Skipped bytes excluded from progress and speed")
                    check(prompts == (mode == "all" ? 1 : 2), "Replace all applies to the current task only")
                } catch is CancellationError { check(mode == "cancel", "Conflict cancellation") }
                check(try Data(contentsOf: destination.appendingPathComponent("Folder/Readme.txt")) == (mode == "cancel" ? old : text), "Replace or cancel preserves correct content")
                check(try Data(contentsOf: destination.appendingPathComponent("Folder/日本語.txt")) == (mode == "all" ? Data("日本語".utf8) : old), "Skip preserves user content")
                let files = try FileManager.default.contentsOfDirectory(at: destination.appendingPathComponent("Folder"), includingPropertiesForKeys: nil)
                let backups = files.filter { $0.lastPathComponent.hasPrefix("ArchiveDesk-backup-") }
                check(backups.count == (mode == "cancel" ? 0 : mode == "all" ? 2 : 1), "Original backups retained")
                for backup in backups { check(try Data(contentsOf: backup) == old, "Backup bytes match original") }
                check(try !FileManager.default.contentsOfDirectory(atPath: destination.path).contains { $0.hasPrefix(".ArchiveDesk-") || $0.hasPrefix("Extracted-") }, "No completed staging or random folder in merge mode")
                check(mode != "cancel" || !FileManager.default.fileExists(atPath: destination.appendingPathComponent("empty.bin").path), "Cancel decisions precede output writes")
            }
            let skippedMeter = ProgressMailbox()
            let skipped = try container.extractForUser(outputRoot: output, progress: { skippedMeter.update($0, $1) },
                                                        mergeExisting: true, useStaging: staged, conflict: { _ in .skip })
            check(skipped.allSkipped && skipped.skippedCount == 3 && skipped.savedCount == 0, "All entries skipped, including empty file")
            check(skippedMeter.read().bytes == 0 && skippedMeter.read().total == 0, "No bytes to decode or publish")
            let random = try container.extractForUser(outputRoot: root, mergeExisting: false, useStaging: staged, conflict: { _ in fatalError("Unexpected new-folder conflict") }).directory
            check(random != root && random.lastPathComponent.hasPrefix("Extracted-"), "Random folder remains optional")
            check(try Data(contentsOf: random.appendingPathComponent("Folder/Readme.txt")) == text, "Optional random folder bytes")
        }
        let protected = root.appendingPathComponent("direct-symlink")
        let outside = root.appendingPathComponent("outside-merge")
        try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: protected.appendingPathComponent("Folder"), withDestinationURL: outside)
        rejects("Direct extraction refuses existing symlink parent") {
            _ = try container.extractForUser(outputRoot: protected, mergeExisting: true, conflict: { _ in .replaceAll })
        }
        check(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty, "No symlink write outside destination")

        check(try DestinationPolicy.classify(inAppDocuments: true, isUbiquitous: false, volumeIsLocal: true, volumeIsInternal: true) == .appDocuments, "App Documents writable")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: true, volumeIsLocal: true, volumeIsInternal: true) == .iCloud, "System iCloud writable")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: true, volumeIsInternal: false) == .externalVolume, "External local volume writable")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: true, volumeIsInternal: nil, differentFromAppVolume: true) == .externalVolume, "External volume with missing bus metadata")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: nil, volumeIsInternal: nil, differentFromAppVolume: true, fileSystemIsLocal: true) == .externalVolume, "Local filesystem proof for missing optional metadata")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: true, volumeIsInternal: nil, differentFromAppVolume: false) == .authorizedDirectory, "Missing bus metadata does not reject a picked directory")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: false, volumeIsInternal: nil, differentFromAppVolume: true, fileSystemIsLocal: true) == .authorizedDirectory, "Nonlocal provider is not mislabeled as external storage")
        check(StorageBudget.available(important: 500_000_000_000, ordinary: 2_000_000_000, fileSystem: nil) == 500_000_000_000, "23 GB write uses important-usage capacity including reclaimable space")
        check(StorageBudget.available(important: 0, ordinary: 0, fileSystem: 82 * 1024 * 1024 * 1024) == 82 * 1024 * 1024 * 1024, "Unsupported zero metadata does not hide filesystem capacity")
        check(StorageBudget.available(important: nil, ordinary: nil, fileSystem: nil) == nil, "Unknown capacity is not zero")
        check(StorageBudget.available(important: 0, ordinary: 0, fileSystem: 0) == 0, "Actual zero capacity remains zero")
        check(!ArchiveFailure.memoryLimit.localizedDescription.contains("not enough available storage"), "Memory limit is not a disk-space error")
        var udfRecognition = Data(repeating: 0, count: 2048 * 3)
        udfRecognition.replaceSubrange(2049..<2054, with: Data("NSR02".utf8))
        check(MultiFormatArchive.hasUDFRecognition(udfRecognition), "UDF hybrid image must not be mistaken for its ISO9660 README")
        check(!MultiFormatArchive.hasUDFRecognition(Data(repeating: 0, count: 2048)), "Ordinary ISO9660 is not marked UDF")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: true, volumeIsInternal: true, isWritable: true) == .authorizedDirectory, "Picked local Downloads or provider cache can attempt authorized writes")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: nil, volumeIsLocal: nil, volumeIsInternal: nil) == .authorizedDirectory, "Unknown capacity/provider metadata is not a permission denial")
        check(try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: false, volumeIsLocal: false, volumeIsInternal: false, isWritable: true) == .authorizedDirectory, "Writable third-party provider uses system authorization")
        rejects("Explicit read-only provider is still rejected") {
            _ = try DestinationPolicy.classify(inAppDocuments: false, isUbiquitous: nil, volumeIsLocal: nil, volumeIsInternal: nil, isWritable: false)
        }
        let missingRoot = temporary.appendingPathComponent("do-not-create")
        rejects("Missing external root is never recreated") { _ = try archive.extract(outputRoot: missingRoot, createOutputRoot: false) }
        check(!FileManager.default.fileExists(atPath: missingRoot.path), "No external ancestor creation")
        let existing = root.appendingPathComponent("keep.txt")
        try text.write(to: existing)
        _ = try archive.extract(paths: ["Folder/Readme.txt"], outputRoot: root, createOutputRoot: false)
        check(try Data(contentsOf: existing) == text, "Existing destination content preserved")
        let symlinkRoot = temporary.appendingPathComponent("root-link")
        try FileManager.default.createSymbolicLink(at: symlinkRoot, withDestinationURL: root)
        rejects("Output root symlink") { _ = try archive.extract(outputRoot: symlinkRoot, createOutputRoot: false) }

        // On macOS the harness workspace is inside Documents. On iOS the app's
        // Documents root is sandbox-specific; production never grants all Documents.
        let coordinatedRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("work/Coordinated-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: coordinatedRoot) }
        do {
            try FileManager.default.createDirectory(at: coordinatedRoot, withIntermediateDirectories: true)
            let coordinated = try CoordinatedFileAccess.extract(archive, paths: ["Folder/Readme.txt"], to: coordinatedRoot)
            check(coordinated.destination == .appDocuments || coordinated.destination == .authorizedDirectory, "Coordinated granted-directory result")
            check(try Data(contentsOf: coordinated.directory.appendingPathComponent("Folder/Readme.txt")) == text, "Coordinated output bytes verified")
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteUnknownError {
            // The desktop workspace is iCloud-backed; this sandbox cannot perform
            // its coordinated writes. This is a reported skip, never a passed check.
            print("SKIP: desktop coordinated-write integration (Cocoa 512); verify with the iOS system picker UI test")
        }
        do {
            let snapshot = try CoordinatedFileAccess.snapshot(of: archive.url)
            defer { try? FileManager.default.removeItem(at: snapshot.deletingLastPathComponent()) }
            check(try Data(contentsOf: snapshot) == fixture, "External read snapshot preserves source")
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadUnknownError {
            print("SKIP: desktop coordinated-read integration (Cocoa 256); native iOS verification required")
        }

        let rootItems = ArchiveBrowser.items(entries: archive.entries, navigation: ArchiveNavigation())
        check(rootItems.map(\.name) == ["Folder", "empty.bin"], "Implicit folder browsing")
        check(try ArchiveBrowser.search(rootItems, query: "EMPTY").map(\.name) == ["empty.bin"], "Cached rows case-insensitive search")
        check(try ArchiveBrowser.search(rootItems, query: "missing").isEmpty, "Empty search results")
        check(try ArchiveBrowser.search(rootItems, query: "").map(\.id) == rootItems.map(\.id), "Empty search preserves row identity")
        var navigation = ArchiveNavigation()
        navigation.enter("Folder")
        check(ArchiveBrowser.items(entries: archive.entries, navigation: navigation).count == 2, "Nested browsing")
        navigation.selection = "Folder/Readme.txt"
        navigation.goUp()
        check(navigation.folder.isEmpty && navigation.selection == nil, "Parent routing")

        rejects("Case alias at parent") {
            _ = try open(DebugArchiveFixture.bytes([("A/x", text), ("a/y", text)]))
        }
        rejects("Unicode alias") {
            _ = try open(DebugArchiveFixture.bytes([("é.txt", text), ("e\u{301}.txt", text)]))
        }
        rejects("File-directory conflict") {
            _ = try open(DebugArchiveFixture.bytes([("A", text), ("A/file", text)]))
        }
        rejects("Traversal archive") { _ = try open(DebugArchiveFixture.bytes([("../outside", text)])) }
        rejects("Truncated archive") { _ = try open(fixture.dropLast(12)) }

        var badCRC = DebugArchiveFixture.bytes([("bad.txt", text)])
        badCRC[30 + "bad.txt".utf8.count] ^= 0xff
        let damaged = try open(badCRC)
        rejects("CRC corruption") { _ = try damaged.extract(outputRoot: temporary.appendingPathComponent("corruption")) }
        check(try FileManager.default.contentsOfDirectory(atPath: temporary.appendingPathComponent("corruption").path).isEmpty, "Failure cleans staging")
        let directFailure = temporary.appendingPathComponent("direct-corruption")
        try FileManager.default.createDirectory(at: directFailure, withIntermediateDirectories: false)
        try text.write(to: directFailure.appendingPathComponent("bad.txt"))
        try text.write(to: directFailure.appendingPathComponent("keep.txt"))
        rejects("Direct CRC failure retains destination and original backup") {
            _ = try ArchiveContainer.zip(damaged).extractForUser(outputRoot: directFailure, mergeExisting: true, conflict: { _ in .replace })
        }
        check(FileManager.default.fileExists(atPath: directFailure.path), "Direct failure never deletes chosen folder")
        check(try Data(contentsOf: directFailure.appendingPathComponent("keep.txt")) == text, "Direct failure preserves unrelated files")
        let failureBackups = try FileManager.default.contentsOfDirectory(at: directFailure, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("ArchiveDesk-backup-") }
        let originalBackup = try failureBackups.first.map { try Data(contentsOf: $0) }
        check(failureBackups.count == 1 && originalBackup == text, "Original bytes survive failed replacement")

        var link = DebugArchiveFixture.bytes([("link.txt", text)])
        let central = 30 + "link.txt".utf8.count + text.count
        link.set32(central + 38, 0xa1ff0000)
        rejects("Unix symlink") { _ = try open(link) }

        var encrypted = DebugArchiveFixture.bytes([("secret.txt", text)])
        let secretCentral = 30 + "secret.txt".utf8.count + text.count
        encrypted.set16(6, 0x801); encrypted.set16(secretCentral + 8, 0x801)
        let secret = try open(encrypted)
        check(secret.entries[0].isEncrypted && !secret.entries[0].isExtractable, "Encrypted capability reporting")
        rejects("Encrypted stored extraction") { _ = try secret.extract(outputRoot: root) }

        var mismatchedName = DebugArchiveFixture.bytes([("name.txt", text)])
        mismatchedName[30] = UInt8(ascii: "N")
        let mismatched = try open(mismatchedName)
        rejects("Local central name mismatch") { _ = try mismatched.extract(outputRoot: root) }

        var legacy = DebugArchiveFixture.bytes([("e.txt", text)])
        let legacyCentral = 30 + "e.txt".utf8.count + text.count
        legacy.set16(6, 0); legacy.set16(legacyCentral + 8, 0)
        legacy[30] = 0x82; legacy[legacyCentral + 46] = 0x82
        let legacyZIP = try open(legacy)
        check(legacyZIP.entries[0].path == "é.txt", "ZIP CP437 filename")
        _ = try legacyZIP.extract(outputRoot: root)
        checks += 1

        var deflated = DebugArchiveFixture.bytes([("deflate.txt", text)])
        let deflateCentral = 30 + "deflate.txt".utf8.count + text.count
        deflated.set16(8, 8); deflated.set16(deflateCentral + 10, 8)
        let indexedDeflate = try open(deflated)
        check(indexedDeflate.entries[0].isExtractable, "Deflate decoder advertised")
        rejects("Stored bytes mislabeled as Deflate") { _ = try indexedDeflate.extract(outputRoot: root) }

        // Convert a tiny archive to a ZIP64 EOCD/locator fixture; no huge RAM allocation.
        var wide = DebugArchiveFixture.bytes([("wide.txt", text)])
        let oldEnd = wide.count - 22
        let directory = UInt64(30 + "wide.txt".utf8.count + text.count)
        let directorySize = UInt64(oldEnd) - directory
        let oldEOCD = wide.suffix(22)
        wide.removeLast(22)
        wide.le32(0x06064b50); wide.le64(44); wide.le16(45); wide.le16(45); wide.le32(0); wide.le32(0)
        wide.le64(1); wide.le64(1); wide.le64(directorySize); wide.le64(directory)
        wide.le32(0x07064b50); wide.le32(0); wide.le64(UInt64(oldEnd)); wide.le32(1)
        let newEnd = wide.count
        wide.append(oldEOCD)
        wide.set16(newEnd + 8, 0xffff); wide.set16(newEnd + 10, 0xffff)
        wide.set32(newEnd + 12, 0xffffffff); wide.set32(newEnd + 16, 0xffffffff)
        let zip64 = try open(wide)
        check(zip64.entries.count == 1, "ZIP64 end record")
        _ = try zip64.extract(outputRoot: root)
        checks += 1

        var perEntryWide = DebugArchiveFixture.bytes([("entry64.txt", text)])
        let wideCentral = 30 + "entry64.txt".utf8.count + text.count
        let wideExtraOffset = wideCentral + 46 + "entry64.txt".utf8.count
        var wideExtra = Data()
        wideExtra.le16(1); wideExtra.le16(24); wideExtra.le64(UInt64(text.count)); wideExtra.le64(UInt64(text.count)); wideExtra.le64(0)
        perEntryWide.insert(contentsOf: wideExtra, at: wideExtraOffset)
        perEntryWide.set32(wideCentral + 20, 0xffffffff); perEntryWide.set32(wideCentral + 24, 0xffffffff)
        perEntryWide.set32(wideCentral + 42, 0xffffffff); perEntryWide.set16(wideCentral + 30, UInt16(wideExtra.count))
        perEntryWide.set32(perEntryWide.count - 22 + 12, UInt32(46 + "entry64.txt".utf8.count + wideExtra.count))
        let entry64 = try open(perEntryWide)
        check(entry64.entries[0].uncompressedSize == UInt64(text.count), "ZIP64 entry values")
        _ = try entry64.extract(outputRoot: root)
        checks += 1

        // A 3 MiB stored file exercises multiple bounded read/write/CRC iterations.
        let large = Data(repeating: 0x6a, count: 3 * 1_024 * 1_024)
        let streaming = try open(DebugArchiveFixture.bytes([("large.bin", large)]))
        let largeOutput = try streaming.extract(outputRoot: root)
        check(try Data(contentsOf: largeOutput.appendingPathComponent("large.bin")) == large, "Streaming multi-chunk extraction")
        let cancelledRoot = temporary.appendingPathComponent("cancelled")
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try streaming.extract(outputRoot: cancelledRoot)
        }
        do { _ = try await cancelled.value; fatalError("Cancellation ignored") } catch is CancellationError { checks += 1 }
        check((try? FileManager.default.contentsOfDirectory(atPath: cancelledRoot.path).isEmpty) != false, "Cancelled staging removed")

        // Resizing and hinge diagnostics cannot mutate domain navigation or preview.
        let encryptedModel = WorkspaceModel()
        encryptedModel.archive = .zip(secret)
        encryptedModel.select(secret.entries[0].path)
        check(encryptedModel.isPasswordPresented && encryptedModel.previewText == nil && encryptedModel.mediaPreview.phase == .locked && encryptedModel.mediaPreview.info == nil,
              "Encrypted ZIP selection requests a password before preview")
        encryptedModel.submitPassword("test-only-password")
        check(!encryptedModel.isPasswordPresented && encryptedModel.mediaPreview.message == nil,
              "Submitting dismisses the sheet before starting the password check")
        encryptedModel.finishPasswordDismissal()
        check(!encryptedModel.isPasswordPresented && encryptedModel.previewText == nil && encryptedModel.mediaPreview.phase == .locked && encryptedModel.mediaPreview.info == nil,
              "Unsupported encrypted ZIP remains locked after password input; no decoder starts")
        check(encryptedModel.mediaPreview.message != nil, "Password check has run after dismissal")
        encryptedModel.select(secret.entries[0].path)
        encryptedModel.submitPassword("cancel-before-dismissal")
        encryptedModel.cancel()
        encryptedModel.finishPasswordDismissal()
        check(encryptedModel.mediaPreview.phase == .empty && !encryptedModel.isPasswordPresented,
              "Cancelling during sheet dismissal discards the submitted password action")
        encryptedModel.select(secret.entries[0].path)
        encryptedModel.setForeground(false)
        encryptedModel.setForeground(true)
        check(encryptedModel.mediaPreview.phase == .locked && !encryptedModel.isPasswordPresented &&
              !encryptedModel.hasTextPreviewBytes, "Foreground never reuses a password or reopens a password sheet")
        encryptedModel.setForeground(false)
        let retryDirectory = temporary.appendingPathComponent("password-retry")
        try FileManager.default.createDirectory(at: retryDirectory, withIntermediateDirectories: false)
        let retryURL = retryDirectory.appendingPathComponent("snapshot.zip")
        try fixture.write(to: retryURL)
        encryptedModel.importArchive(retryURL, alreadyPrivate: true, password: "test-only-password")
        encryptedModel.cancel()
        for _ in 0..<400 where encryptedModel.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        check(!encryptedModel.isBusy && !FileManager.default.fileExists(atPath: retryDirectory.path),
              "Cancelling a password retry before decoder startup releases its private snapshot")
        try await verifyTaskResults(container, root: root)
        let conflictModel = WorkspaceModel()
        let oldPrompt = ExtractionConflictPrompt(path: "same.txt")
        let newPrompt = ExtractionConflictPrompt(path: "same.txt")
        conflictModel.extractionConflict = oldPrompt
        conflictModel.setForeground(false)
        conflictModel.extractionConflict = newPrompt
        conflictModel.resolveExtractionConflict(oldPrompt, .replaceAll)
        check(conflictModel.extractionConflict === newPrompt, "Dismissed sheet cannot approve another prompt for the same name")
        conflictModel.resolveExtractionConflict(newPrompt, .skip)
        conflictModel.finishConflictDismissal()
        check(try newPrompt.wait() == .skip && oldPrompt.wait() == .cancel, "Each worker receives its own decision")
        let model = WorkspaceModel()
        model.importArchive(archive.url, alreadyPrivate: true)
        for _ in 0..<400 where model.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        check(model.archive != nil && !model.isBusy, "Workspace import completes")
        for _ in 0..<400 where model.isListing { try await Task.sleep(for: .milliseconds(5)) }
        check(model.browserItems.map(\.name) == ["Folder", "empty.bin"], "Async root listing")
        model.navigation.search = "Folder"; model.navigation.search = "empty"
        for _ in 0..<400 where model.isListing { try await Task.sleep(for: .milliseconds(5)) }
        check(model.browserItems.map(\.name) == ["empty.bin"], "Latest debounced search wins")
        model.navigation.search = ""
        for _ in 0..<400 where model.isListing { try await Task.sleep(for: .milliseconds(5)) }
        check(model.browserItems.count == 2, "Cached unfiltered rows restored")
        model.enterFolder("Folder"); model.select("Folder/Readme.txt")
        for _ in 0..<400 where model.previewText == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.changeTextEncoding(.utf8)
        model.setForeground(false)
        check(!model.hasTextPreviewBytes && model.previewText == nil, "Background clears decoded content")
        model.setForeground(true)
        for _ in 0..<400 where model.previewText == nil { try await Task.sleep(for: .milliseconds(5)) }
        check(model.previewText == "ArchiveDesk\n" && model.textEncoding == .utf8, "Foreground restores plaintext and chosen encoding")
        let retained = model.navigation
        for _ in 0..<400 where model.isListing { try await Task.sleep(for: .milliseconds(5)) }
        check(model.selectedEntry?.path == "Folder/Readme.txt" && model.browserItems.count == 2 && !model.isListing,
              "Selection uses cached detail without rebuilding folder")
        for dimensions in [(382.0, 644.0), (669, 951), (951, 669), (400, 700)] {
            model.diagnostics = LayoutDiagnostics(width: dimensions.0, height: dimensions.1, divisionCount: 1)
            model.hingeStatus = "Partially open"
            check(model.navigation == retained && model.previewText == "ArchiveDesk\n", "Layout keeps selection and preview")
        }
        model.extractSelected()
        check(model.previewText == "ArchiveDesk\n", "Starting extraction retains the bounded preview result")
        model.handleMemoryPressure()
        for _ in 0..<400 where model.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        check(!model.isBusy && model.transferMetrics?.finished == true && model.transferMetrics?.succeeded == false,
              "Memory-pressure cancellation does not publish success")
        check(model.errorMessage != nil && model.exportedURL == nil && model.previewText == nil, "Memory-pressure explanation / release preview / no output receipt")
        model.errorMessage = nil
        model.importArchive(archive.url, alreadyPrivate: true)
        for _ in 0..<400 where model.isBusy { try await Task.sleep(for: .milliseconds(5)) }
        check(model.archive != nil && !model.isBusy && model.errorMessage == nil && model.transferMetrics?.succeeded == true,
              "A fresh task clears memory cancellation and old metrics")
        check(model.canExtract(.all) && model.canExtract(.all), "Whole extraction availability is stable across refreshes")
        check(model.canExtract(.folder("Folder")) && !model.canExtract(.folder("Fold")), "Folder availability cache keys respect boundaries")
        check(model.canExtract(.items(["empty.bin"])) && !model.canExtract(.items([])), "Multi-selection availability refreshes when selection changes")
        model.archive = nil
        check(!model.canExtract(.all), "Closing an archive invalidates extraction availability")
        model.archive = try ArchiveContainer.open(url: archive.url)
        check(model.canExtract(.all), "New archive resets extraction availability caches")
        print("PASS: \(checks) archive, metrics, streaming, cancellation, Unicode, ZIP64 and workspace checks")
    }

    private static func verifyTaskResults(_ archive: ArchiveContainer, root: URL) async throws {
        let model = WorkspaceModel()
        model.archive = archive
        let fm = FileManager.default
        let a = root.appendingPathComponent("A", isDirectory: true)
        let b = root.appendingPathComponent("B", isDirectory: true)
        try fm.createDirectory(at: a.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: false)
        let path = "Folder/Readme.txt"
        let original = a.appendingPathComponent(path)
        try Data("OLD".utf8).write(to: original)
        func waitForTask() async throws {
            for _ in 0..<1000 where model.isBusy {
                if let prompt = model.extractionConflict {
                    model.resolveExtractionConflict(prompt, .skip)
                    model.finishConflictDismissal()
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            check(!model.isBusy && model.errorMessage == nil, "Task result available")
        }
        let source = try PackingInput.snapshot(original, name: "Readme.txt", coordinated: false)
        defer { try? fm.removeItem(at: source.snapshotDirectory) }
        model.packingSources = [source]
        model.extract(scope: .entry(path), to: a)
        try await waitForTask()
        check(model.status == String(localized: "Skipped") && model.extractionReceipt?.entryPath == path,
              "Single skipped item has a specific receipt")
        check(model.exportedURL == nil && model.taskSavedFolder == nil, "No false output link after skip")
        check(model.transferMetrics?.succeeded == false && model.transferMetrics?.bytes == 0 &&
              model.transferMetrics?.bytesPerSecond == 0, "Skip is neither success nor work")
        check(try Data(contentsOf: original) == Data("OLD".utf8), "Skip keeps original bytes")
        model.extract(scope: .entry("Folder/日本語.txt"), to: a)
        try await waitForTask()
        check(model.taskSavedFolder == "A/Folder", "Receipt points to the extracted file's actual parent")
        model.createArchive(to: b)
        check(model.extractionReceipt == nil && model.taskSavedFolder == nil, "New task clears the previous receipt")
        try await waitForTask()
        guard let folder = model.taskSavedFolder, let receipt = model.packingReceipt else { fatalError("Missing archive receipt") }
        check(folder.hasPrefix("B/Packed-") && receipt == folder + "/Archive.zip", "Task and packing receipts agree")
        check(fm.fileExists(atPath: root.appendingPathComponent(receipt).path), "Task receipt points to real output")
        model.extract(scope: .all, to: a)
        try await waitForTask()
        check(model.packingReceipt == nil && model.taskSavedFolder == "A" &&
              model.status.contains(String(localized: "Skipped")), "Mixed extraction replaces prior packing result")
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) { append(UInt8(value & 0xff)); append(UInt8(value >> 8)) }
    mutating func le32(_ value: UInt32) { le16(UInt16(value & 0xffff)); le16(UInt16(value >> 16)) }
    mutating func le64(_ value: UInt64) { le32(UInt32(value & 0xffffffff)); le32(UInt32(value >> 32)) }
    mutating func set16(_ offset: Int, _ value: UInt16) { self[offset] = UInt8(value & 0xff); self[offset + 1] = UInt8(value >> 8) }
    mutating func set32(_ offset: Int, _ value: UInt32) { set16(offset, UInt16(value & 0xffff)); set16(offset + 2, UInt16(value >> 16)) }
}
