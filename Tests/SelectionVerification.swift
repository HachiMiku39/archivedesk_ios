import Foundation

@main
enum SelectionVerification {
    static func entry(_ id: Int, _ path: String) -> ArchiveEntry {
        ArchiveEntry(id: id, path: path, compressedSize: 1024, uncompressedSize: 1024,
                     crc32: 0, compressionMethod: 8, localHeaderOffset: 0)
    }

    static func main() async throws {
        var sample = ["A/日本語.txt", "A/sub/e\u{301}.txt", "A2/ignored", "A/", "A.old", "空/", "A/sub/🔑.txt", "hidden"]
            .enumerated().map { entry($0.offset, $0.element) }
        sample[6].flags = 1
        sample[6].passwordDecodable = true
        sample[7].flags = 1
        let index = try ArchiveSelectionIndex(sample)
        let scope = ArchiveExtractionScope.items(["A", "A/sub", "A/日本語.txt", "空/"])
        let selected = try index.paths(for: scope)
        precondition(selected == Set([0,1,3,5,6].map { sample[$0].path }))
        let implicit = try index.paths(for: .folder("A/sub/"))
        precondition(implicit == Set([sample[1].path, sample[6].path]))
        precondition(index.entry("A/sub/é.txt")?.id == 1)
        precondition(index.availability(for: scope) == .init(allowed: true, needsPassword: true))
        precondition(!index.availability(for: .all).allowed)
        precondition(!index.availability(for: .items([])).allowed)
        precondition(!index.availability(for: .folder("A.old")).allowed)
        precondition(!index.availability(for: .folder("A2")).needsPassword)
        precondition(index.availability(for: .folder("空")).allowed)
        precondition(!index.availability(for: .entry("A")).allowed)
        let unusual = ["F/a", "F/\u{301}.txt", "F/日本", "F/😀", "F0", "F.old"]
        let special = try ArchiveSelectionIndex(unusual.enumerated().map { entry($0.offset, $0.element) })
        let children = try special.paths(for: .folder("F"))
        precondition(children == Set(unusual.prefix(4)))
        let rows = try ArchiveBrowser.folderItems(entries: unusual.enumerated().map { entry($0.offset, $0.element) }, folder: "F")
        precondition(Set(rows.map(\.path)) == children)
        let rootRows = try ArchiveBrowser.folderItems(entries: [entry(0, unusual[1])], folder: "")
        precondition(rootRows.count == 1 && rootRows[0].isDirectory && rootRows[0].path == "F")
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try index.paths(for: .all)
        }
        do { _ = try await cancelled.value; fatalError("Cancellation ignored") } catch is CancellationError {}
        print("PASS: indexed mixed selection, boundaries, empty directories, password flags and cancellation")

        let files = (0..<100_000).map { entry($0, "Media/Album\($0/100)/Images/file\($0).jpg") }
        let start = DispatchTime.now().uptimeNanoseconds
        let large = try ArchiveSelectionIndex(files)
        let indexing = DispatchTime.now().uptimeNanoseconds - start
        var paths = Set<String>(), times: [UInt64] = []
        for i in 0..<5 {
            paths.insert(files[i].path)
            let t = DispatchTime.now().uptimeNanoseconds
            let availability = large.availability(for: .items(paths))
            times.append(DispatchTime.now().uptimeNanoseconds - t)
            precondition(availability.allowed && !availability.needsPassword)
            let targets = try large.paths(for: .items(paths))
            precondition(targets == paths)
        }
        let subset = try large.paths(for: .items(["Media/Album999", files.last!.path]))
        precondition(subset.count == 100)
        print("PASS: 100,000 entries. Index build \(Double(indexing)/1e6) ms, availability samples \(times) ns")

        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("work/selection-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for version in [4, 5] {
            for suffix in ["encrypted", "encrypted_filenames", "solid_encrypted", "solid_encrypted_filenames"] {
                let file = "test_read_format_rar\(version)_\(suffix).rar"
                let url = URL(fileURLWithPath: "work/selection-fixtures/" + file)
                let archive = try RARArchive.open(url: url, password: "password")
                let mixed = suffix == "encrypted"
                let names: Set<String> = mixed ? ["a.txt", "b.txt", "c.txt"] : ["a.txt", "c.txt", "d.txt"]
                let requested = ArchiveExtractionScope.items(names)
                let flags = archive.selectionIndex.availability(for: requested)
                precondition(flags.allowed && flags.needsPassword)
                let paths = try archive.selectionIndex.paths(for: requested)
                let before = try fm.contentsOfDirectory(atPath: root.path)
                do {
                    _ = try archive.extract(paths: paths, outputRoot: root, password: "wrong")
                    fatalError("Wrong password accepted")
                } catch RARFailure.passwordOrDamage {}
                let after = try fm.contentsOfDirectory(atPath: root.path)
                precondition(Set(before) == Set(after))
                let output = try archive.extract(paths: paths, outputRoot: root, password: "password")
                let saved = try fm.contentsOfDirectory(atPath: output.path)
                precondition(Set(saved) == names)
                for name in names {
                    let data = try Data(contentsOf: output.appendingPathComponent(name))
                    precondition(data == Data("This is from \(name)".utf8))
                }
                print("PASS: RAR\(version) \(suffix) multi-entry extraction, rollback and retry")
            }
        }
    }
}
