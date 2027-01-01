import Foundation
import CArchive

@main
enum PackingRARVerification {
    static func verifyMetadata(_ url: URL) throws {
        let reader = try NativeArchiveReader(url: url)
        var seen = Set<String>()
        while let entry = try reader.next() {
            let path = try reader.path(entry)
            guard path == "SourceA/" || path == "other.txt" else { continue }
            seen.insert(path)
            precondition(archive_entry_perm(entry) == (path == "other.txt" ? 0o755 : 0o750), "lost ordinary mode or retained privileged bits")
            precondition(archive_entry_mtime(entry) == 1_600_000_000, "lost original modification time")
        }
        precondition(seen == ["SourceA/", "other.txt"])
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("work/Packing-RAR-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("SourceA")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("空文件夹"), withIntermediateDirectories: true)
        try Data("first source 日本語\n".utf8).write(to: folder.appendingPathComponent("中文.txt"))
        let other = root.appendingPathComponent("other.txt")
        try Data("second source\n".utf8).write(to: other)
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp, .posixPermissions: 0o750], ofItemAtPath: folder.path)
        try FileManager.default.setAttributes([.modificationDate: stamp, .posixPermissions: 0o1755], ofItemAtPath: other.path)
        let first = try PackingInput.snapshot(folder, name: "SourceA", coordinated: false)
        let second = try PackingInput.snapshot(other, name: "other.txt", coordinated: false)
        defer {
            try? FileManager.default.removeItem(at: first.snapshotDirectory)
            try? FileManager.default.removeItem(at: second.snapshotDirectory)
        }
        // Later source changes must not change the private snapshot metadata.
        try FileManager.default.setAttributes([.modificationDate: Date(), .posixPermissions: 0o600], ofItemAtPath: other.path)
        for format in PackingFormat.allCases {
            let packProgress = ProgressMailbox(), extractProgress = ProgressMailbox()
            let packed = try ArchivePacker.create(sources: [first, second], format: format, name: "Mixed", in: root,
                                                 progress: { packProgress.update($0, $1) })
            precondition(packProgress.read().bytes == first.bytes + second.bytes && packProgress.read().total == first.bytes + second.bytes)
            try verifyMetadata(packed)
            print("PASS: \(format) preserves file and directory times and permissions while clearing special bits")
            let archive = try ArchiveContainer.open(url: packed)
            precondition(archive.entries.contains { $0.path == "SourceA/空文件夹/" })
            let dest = try archive.extract(outputRoot: root, progress: { extractProgress.update($0, $1) })
            precondition(extractProgress.read().bytes == first.bytes + second.bytes)
            let firstBytes = try Data(contentsOf: dest.appendingPathComponent("SourceA/中文.txt"))
            let otherBytes = try Data(contentsOf: dest.appendingPathComponent("other.txt"))
            precondition(firstBytes == Data("first source 日本語\n".utf8))
            precondition(otherBytes == Data("second source\n".utf8))
            print("PASS: multi-source \(format) creation / byte-for-byte round trip / empty directory")
            let selectedFolder = ArchiveExtractionScope.folder("SourceA").entries(in: archive.entries)
            let folderOutput = try archive.extract(paths: Set(selectedFolder.map(\.path)), outputRoot: root)
            precondition(FileManager.default.fileExists(atPath: folderOutput.appendingPathComponent("SourceA/空文件夹").path))
            precondition(!FileManager.default.fileExists(atPath: folderOutput.appendingPathComponent("other.txt").path))
            let selectedFile = ArchiveExtractionScope.items(["SourceA/中文.txt"]).entries(in: archive.entries)
            let fileOutput = try archive.extract(paths: Set(selectedFile.map(\.path)), outputRoot: root)
            let selectedBytes = try Data(contentsOf: fileOutput.appendingPathComponent("SourceA/中文.txt"))
            precondition(selectedBytes == firstBytes)
            precondition(!FileManager.default.fileExists(atPath: fileOutput.appendingPathComponent("SourceA/空文件夹").path))
            precondition(!FileManager.default.fileExists(atPath: fileOutput.appendingPathComponent("other.txt").path))
            print("PASS: \(format) folder/subset extraction preserves empty directories and excludes unselected files")
        }
        let udfURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("work/format-fixtures/sample.udf.iso")
        let udf = try ArchiveContainer.open(url: udfURL)
        precondition(udf.formatName == "UDF")
        let udfOutput = try udf.extract(outputRoot: root)
        let udfSource = try PackingInput.snapshot(udfOutput, name: "UDF", coordinated: false, temporaryRoot: root)
        let udfZIP = try ArchivePacker.create(sources: [udfSource], format: .zip, name: "UDF-roundtrip", in: root)
        let udfPacked = try ArchiveContainer.open(url: udfZIP)
        let udfUnpacked = try udfPacked.extract(outputRoot: root)
        for entry in udf.entries where !entry.isDirectory {
            let original = try Data(contentsOf: udfOutput.appendingPathComponent(entry.path))
            let actual = try Data(contentsOf: udfUnpacked.appendingPathComponent("UDF/" + entry.path))
            precondition(original == actual)
        }
        print("PASS: independent small UDF -> ZIP -> extracted byte-for-byte round trip")
        let local20 = root.appendingPathComponent("Local20MiB", isDirectory: true)
        try FileManager.default.createDirectory(at: local20, withIntermediateDirectories: false)
        let payload20 = local20.appendingPathComponent("payload.bin")
        let localHandle = try StorageBudget.createFile(at: payload20)
        var block20 = Data(count: 256 * 1024), seed20: UInt32 = 0x12345678
        block20.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for index in bytes.indices {
                seed20 ^= seed20 << 13; seed20 ^= seed20 >> 17; seed20 ^= seed20 << 5
                bytes[index] = UInt8(truncatingIfNeeded: seed20)
            }
        }
        for _ in 0..<80 { try localHandle.write(contentsOf: block20) }
        try localHandle.close()
        let source20 = try PackingInput.snapshot(local20, name: "Local20MiB", coordinated: false, temporaryRoot: root)
        for format in PackingFormat.allCases {
            let packed20 = try ArchivePacker.create(sources: [source20], format: format, name: "Local20MiB", in: root)
            let decoded20 = try ArchiveContainer.open(url: packed20)
            let output20 = try decoded20.extract(outputRoot: root)
            let input20 = try FileHandle(forReadingFrom: output20.appendingPathComponent("Local20MiB/payload.bin"))
            for _ in 0..<80 {
                let restoredBlock = try input20.read(upToCount: block20.count)
                precondition(restoredBlock == block20)
            }
            let trailingByte = try input20.read(upToCount: 1)
            precondition(trailingByte?.isEmpty != false)
            try input20.close()
            precondition(archivedesk_codec_live_bytes() == 0)
            print("PASS: 20 MiB local folder -> \(format) -> extraction, bounded block comparison and released allocations")
        }
        var names = try PackingInput.Names(["other.txt", "other (3).txt", "é"])
        let renamed = try names.reserve("OTHER.txt")
        precondition(renamed == "OTHER (2).txt")
        let unicode = try names.reserve("e\u{301}")
        precondition(unicode == "é (2)")
        for index in 4...1000 {
            let duplicate = try names.reserve("Other.txt")
            precondition(duplicate == "Other (\(index)).txt")
        }
        do { _ = try names.reserve("../unsafe"); fatalError("unsafe source name accepted") } catch ArchiveFailure.unsafePath { }
        var limit = PackingInput.Budget()
        try limit.include(path: "full", size: ArchiveSafety.maximumExpandedBytes)
        let beforeFailure = try FileManager.default.contentsOfDirectory(atPath: root.path)
        do {
            _ = try PackingInput.snapshot(other, name: "test", coordinated: false, temporaryRoot: root, prior: limit)
            fatalError("cross-source byte limit ignored")
        } catch ArchiveFailure.resourceLimit { }
        let afterLimit = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(Set(beforeFailure) == Set(afterLimit))
        print("PASS: batch name reservation, Unicode aliases, cumulative byte limit and cleanup")
        do { _ = try ArchivePacker.create(sources: [first, first], format: .zip, name: "Bad", in: root); fatalError("duplicate accepted") } catch { }
        do { _ = try ArchivePacker.create(sources: [first], format: .tar, name: "../Bad", in: root); fatalError("unsafe name accepted") } catch { }
        print("PASS: duplicate roots and unsafe output names rejected")
        let large = root.appendingPathComponent("Many")
        try FileManager.default.createDirectory(at: large, withIntermediateDirectories: true)
        for index in 0..<1500 { try Data("file \(index)".utf8).write(to: large.appendingPathComponent("file-\(index).txt")) }
        let many = try PackingInput.snapshot(large, name: "Many", coordinated: false)
        defer { try? FileManager.default.removeItem(at: many.snapshotDirectory) }
        let batch = try ArchivePacker.create(sources: [many], format: .zip, name: "Batch", in: root)
        let manyArchive = try ArchiveContainer.open(url: batch)
        precondition(manyArchive.entries.count == 1501)
        print("PASS: 1500-file ZIP batch")
        let cancel = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ArchivePacker.create(sources: [many], format: .tar, name: "Cancel", in: root)
        }
        do { _ = try await cancel.value; fatalError("cancellation ignored") } catch is CancellationError { }
        let beforeCancel = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        let midCancel = Task.detached {
            try ArchivePacker.create(sources: [many], format: .zip, name: "MidCancel", in: root) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await midCancel.value; fatalError("mid-task cancellation ignored") } catch is CancellationError { }
        let afterCancel = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        precondition(beforeCancel == afterCancel, "packing cancellation rollback")
        let changed = many.items.first { !$0.isDirectory }!
        try Data("changed private snapshot with a different length".utf8).write(to: changed.url)
        do { _ = try ArchivePacker.create(sources: [many], format: .tar, name: "Changed", in: root); fatalError("changed snapshot accepted") } catch { }
        let afterFailure = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        precondition(beforeCancel == afterFailure, "packing failure rollback")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        do { _ = try PackingInput.snapshot(link, name: "link", coordinated: false); fatalError("symlink accepted") } catch { }
        print("PASS: cancellation and symbolic-link rejection")
        print("PASS: mid-task packing cancellation and changed-snapshot rollback")

        let fixtures = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("work/rar-fixtures")
        for version in [4, 5] {
            for suffix in ["encrypted", "encrypted_filenames", "solid_encrypted", "solid_encrypted_filenames"] {
                let url = fixtures.appendingPathComponent("test_read_format_rar\(version)_\(suffix).rar")
                let hidden = suffix.contains("filenames")
                if hidden {
                    do { _ = try RARArchive.open(url: url); fatalError("password not required") }
                    catch RARFailure.passwordRequired { }
                }
                let archive = try RARArchive.open(url: url, password: hidden ? "password" : nil)
                precondition(archive.entries.count == 4)
                let b = archive.entries.first { $0.path == "b.txt" }!
                let preview = try archive.previewText(b, password: "password")
                precondition(preview == "This is from b.txt")
                let rarProgress = ProgressMailbox()
                let output = try archive.extract(paths: ["b.txt"], outputRoot: root, password: "password",
                                                 progress: { rarProgress.update($0, $1) })
                precondition(rarProgress.read().bytes == b.uncompressedSize && rarProgress.read().total == b.uncompressedSize,
                             "RAR progress must not count preceding solid members")
                let extracted = try Data(contentsOf: output.appendingPathComponent("b.txt"))
                precondition(extracted == Data("This is from b.txt".utf8))
                let before = try FileManager.default.contentsOfDirectory(atPath: root.path)
                do { _ = try archive.extract(paths: ["b.txt"], outputRoot: root, password: "wrong"); fatalError("bad password accepted") } catch { }
                let after = try FileManager.default.contentsOfDirectory(atPath: root.path)
                precondition(Set(before) == Set(after), "bad-password rollback")
                if !hidden && !suffix.contains("solid") {
                    let d = archive.entries.first { $0.path == "d.txt" }!
                    let dText = try archive.previewText(d, password: "password2")
                    precondition(dText == "This is from d.txt")
                }
                precondition(archivedesk_codec_live_bytes() == 0, "native bounded allocation leak")
                print("PASS: RAR\(version) \(suffix), password preview/extraction and wrong-password rollback")
            }
        }
        let cancelledRAR = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try RARArchive.open(url: fixtures.appendingPathComponent("test_read_format_rar5_encrypted.rar"))
        }
        do { _ = try await cancelledRAR.value; fatalError("RAR cancellation ignored") } catch is CancellationError { }
        print("PASS: cancelled RAR initializer cleanup")
    }
}
