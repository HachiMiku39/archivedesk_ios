#if DEBUG
import Foundation
import CArchive

/// Deterministic local-only fixtures; not included in Release builds.
enum DebugArchiveFixture {
    static func bytes(_ records: [(String, Data)]) -> Data {
        encodedBytes(records.map { (Data($0.0.utf8), $0.1) }, flags: 0x800)
    }
    static func encodedBytes(_ records: [(Data, Data)], flags: UInt16 = 0, deflated: Bool = false, extra: Data = Data()) -> Data {
        var archive = Data(), directory = Data()
        for (rawName, payload) in records {
            let crc = CRC32.checksum(payload), offset = archive.count
            let encoded: Data
            if deflated {
                var size = compressBound(uLong(payload.count))
                var compressed = [UInt8](repeating: 0, count: Int(size))
                let status = payload.withUnsafeBytes { source in
                    compress2(&compressed, &size, source.bindMemory(to: Bytef.self).baseAddress, uLong(payload.count), Z_DEFAULT_COMPRESSION)
                }
                precondition(status == Z_OK)
                encoded = Data(compressed[2..<Int(size) - 4]) // remove zlib wrapper + Adler32
            } else { encoded = payload }
            let method: UInt16 = deflated ? 8 : 0
            archive.le32(0x04034b50); archive.le16(20); archive.le16(flags); archive.le16(method); archive.le16(0); archive.le16(0)
            archive.le32(crc); archive.le32(UInt32(encoded.count)); archive.le32(UInt32(payload.count))
            archive.le16(UInt16(rawName.count)); archive.le16(UInt16(extra.count)); archive.append(rawName); archive.append(extra); archive.append(encoded)
            directory.le32(0x02014b50); directory.le16(20); directory.le16(20); directory.le16(flags); directory.le16(method); directory.le16(0); directory.le16(0)
            directory.le32(crc); directory.le32(UInt32(encoded.count)); directory.le32(UInt32(payload.count))
            directory.le16(UInt16(rawName.count)); directory.le16(UInt16(extra.count)); directory.le16(0); directory.le16(0); directory.le16(0)
            directory.le32(0); directory.le32(UInt32(offset)); directory.append(rawName); directory.append(extra)
        }
        let offset = archive.count
        archive.append(directory)
        archive.le32(0x06054b50); archive.le16(0); archive.le16(0); archive.le16(UInt16(records.count)); archive.le16(UInt16(records.count))
        archive.le32(UInt32(directory.count)); archive.le32(UInt32(offset)); archive.le16(0)
        return archive
    }

    static func create() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchiveDesk-Debug-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if ProcessInfo.processInfo.arguments.contains("--fixture-single-conflict") {
            let url = directory.appendingPathComponent("Single.zip")
            try bytes([("Skip-" + UUID().uuidString + ".txt", Data("ArchiveDesk".utf8))]).write(to: url)
            return url
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-conflicts") {
            let folder = "Conflict-" + UUID().uuidString
            let url = directory.appendingPathComponent("Conflicts.zip")
            try bytes([(folder + "/a.txt", Data("first".utf8)), (folder + "/b.txt", Data("second".utf8))]).write(to: url)
            return url
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-legacy-encoding") {
            let url = directory.appendingPathComponent("Legacy Encoding.zip")
            let rawName = Data([0xb2, 0xbb, 0xb6, 0xc1, 0xce, 0xd2, 0xcb, 0xa2, 0xb3, 0xc9, 0xd7, 0xa9]) + Data(".txt".utf8)
            let body = Data([0xd6, 0xd0, 0xce, 0xc4, 0xb2, 0xe2, 0xca, 0xd4, 10])
            try encodedBytes([(rawName, body), (Data("Western.txt".utf8), Data([67, 97, 102, 0xe9, 10]))]).write(to: url)
            return url
        }
        if ProcessInfo.processInfo.arguments.contains("--fixture-rar-headers") {
            // libarchive 3.8.9 test_read_format_rar5_encrypted_filenames.rar,
            // public upstream test fixture. Password: password. Payloads: a–d.txt.
            let encoded = "UmFyIRoHAQCuI9KQIQQAAAEPaAuw0KfIvaHedKdxMjSbGbcKghg7J7kA48ppJRDshMehHkYtfQ41TsTW1krt6Tl3x7oj46TcFBvKdO5M3PzcxjhfvPaKM+6VdtWzTK5WbLTVjAZAKU39cHaXSmTHGareMmi1q2J0+Rt3M4QJjUwX3IACEDNux82FP6G5qdUhXD3hLZOVH//RjmJUmafz277uR1+RWwOL0xV4OHCguxCdWrT6eabORj2lcFFtRNvxTsQm67rpS0z3AOSzmSQc60PMdPI3rULZC8LqGEHJ/T2Mm3Ffd+7tpOW7qhPeQ2V30iTNxp2cTxHfLL4EQ9f42IflyMXRjh4iusRr0VhKYKGL0gW9h/JKrh9F2TzMQibzIs3R2OhoO1W1Qu8NFBgqZxNmqF+HvJIqyVLSzEVqvP4hT3Utzq7ySXFw/UEnh3z3BzzIUph/NJ6a7af2VkBmg0nnZsQBR0m7ahocZnQO7HFXN8aeCGIY5D6DWSb1OaMTLdcElWzYjQSp7Pcv6eneNTwR5cHq3/mqP92qNxXphWUcfAbn03co9gd5zQJzK8fzr4xEoO5Bc6rA7R7f6I8I/89e1a/0rPlottbw3qfTA5ZzWGFWsg0QN1cGUl7L/me6FLrm3HG3eAMOd9Dzpbh75hJbutWAVrQRq9gp0WvY3DB9OhEF/Vt8l9zQGckAC0MaoXeO0vwijsZEjCn1Sc3Jx8ZhiqsoVXcEDbGFc+uDNu7VrlfAVWM3zoncn1UBBOLg61LVu8bq7XqNKKyD28RZcpbv7pFfNQQS1MYyEO+tPwY39fSWuL2iVN8iDXbz2b/sDFUwxTWwi00menGYlJJgOoQRxagRx+O525pnIfDSazWQUk8Hj31OBaNlAdbU2mzLr1ssqcSngnENtmV2XS055B91I1iUXTvfA1Hd3HDk8UhFzN/mfPg9zJt1eO72RA=="
            let url = directory.appendingPathComponent("Password RAR5.rar")
            try Data(base64Encoded: encoded)!.write(to: url)
            return url
        }
        if let kind = ProcessInfo.processInfo.arguments.first(where: { $0 == "--fixture-7z" || $0 == "--fixture-deflate" || $0 == "--fixture-cp437" }) {
            let is7z = kind == "--fixture-7z"
            let encoded = is7z
                ? "N3q8ryccAAQKE/GxUwEAAAAAAAAjAAAAAAAAAFK22V7gAXkAnV0AEYgGSIIBw39DfCCmhq1Qth8OMWgOqvqHeNgLDFPHEKt/xZYn69JcmyMW81EO4VXknBw3OTuBN0NBAK+ZfJH7czlupFD+Hq3dDlkA4y9NNjT0sHWupYC7/8Lr1tXqv8QikuK/HmBprgQ5vXyl/w0OQEyH0n2XND4Y4PuhpJmj0LKDF2kblVyPP+xQHWN1pv04pbMKKnbIl1rnKrPc7gAAAIEzB64P1TB5Vlck0/6zcBiBQB5Fw0kcia4wGzNGfbbgZTgs1tubU1GpkO1LVOzKPUoWDqng+HaqQzUR7zb9+Mo1fMFUGThUeN9gpRVIw0HTnVjPH9xebbJidsHbkrYDLw+uFeYcYHa6mv/WleysXwHnNRRAQRy/rG3k5NoQJgZKYQxvLmnP59mOkKxdnYMp/Ddwl3NBgCXv6rQsyN594WnyxiZVovHsZYYAAAAXBoClAQmArgAHCwEAASMDAQEFXQAQAAAMgOIKAV9mtDUAAA=="
                : "UEsDBBQAAAAIAMFZRF0bM50vaQAAAPQAAAAIAAAATm90ZXMubWTNyjEOQDAUgOG9p2hidweJ2R2knmgkmiBmvMFmkbCIzSKYO7jNaxrH0GPY/vz5PB6pGirGglJksoEQqpwXce2SC5WA4A2UMpXCLVX4v2ZGX3YejB7tstv1fI+NuptwITwJJ8Kd8KG2Zx9QSwMECgAAAAAAaFlEXQAAAAAAAAAAAAAAAAkAAABlbXB0eS50eHRQSwECPwMUAAAACADBWURdGzOdL2kAAAD0AAAACAAkAAAAAAAAACCApIEAAAAATm90ZXMubWQKACAAAAAAAAEAGADEOIxmrlPdAQAAAAAAAAAAAAAAAAAAAABQSwECPwMKAAAAAABoWURdAAAAAAAAAAAAAAAACQAkAAAAAAAAACCApIGPAAAAZW1wdHkudHh0CgAgAAAAAAABABgAgjNuBK5T3QEAAAAAAAAAAAAAAAAAAAAAUEsFBgAAAAACAAIAtQAAALYAAAAAAA=="
            let url = directory.appendingPathComponent(is7z ? "Native Sample.7z" : "Deflate Sample.zip")
            var data = Data(base64Encoded: encoded)!
            if kind == "--fixture-cp437" {
                let central = data.range(of: Data([0x50, 0x4b, 0x01, 0x02]))!.lowerBound
                data[30] = 0x82; data[central + 46] = 0x82
                data[7] &= 0xf7; data[central + 9] &= 0xf7
            }
            try data.write(to: url)
            return url
        }
        let url = directory.appendingPathComponent("Duo Sample.zip")
        try bytes([
            ("Readme.txt", Data("ArchiveDesk\n\nOpen a folder, select a file, and change the window size. Your archive, selection, preview, and task should remain available.\n".utf8)),
            ("Documents/Notes.md", Data("# Notes\n\nA small UTF-8 preview.\n".utf8)),
            ("Documents/日本語.txt", Data("アーカイブのプレビュー。\n".utf8)),
            ("Documents/中文.txt", Data("归档预览与文件选择状态。\n".utf8))
        ]).write(to: url)
        return url
    }

    static func packingSources() throws -> [URL] {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PackingFixtures", isDirectory: true)
        if ProcessInfo.processInfo.arguments.contains("--performance-fixture") {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("Performance.bin")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            try output.truncate(atOffset: 0)
            var block = Data(count: 256 * 1024)
            var seed: UInt32 = 0x12345678
            block.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for index in bytes.indices {
                    seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                    bytes[index] = UInt8(truncatingIfNeeded: seed)
                }
            }
            // Use a longer transfer when the UI test needs to navigate between tabs before cancelling.
            let blockCount = ProcessInfo.processInfo.arguments.contains("--long-task-ui-fixture") ? 4096 : 512
            for _ in 0..<blockCount { try output.write(contentsOf: block) }
            try output.synchronize()
            return [file]
        }
        let folder = root.appendingPathComponent("SourceA", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data("first source 日本語".utf8).write(to: folder.appendingPathComponent("中文.txt"))
        let second = root.appendingPathComponent("other.txt")
        try Data("second source".utf8).write(to: second)
        return [folder, second]
    }
}

private extension Data {
    mutating func le16(_ value: UInt16) { append(UInt8(value & 0xff)); append(UInt8(value >> 8)) }
    mutating func le32(_ value: UInt32) { le16(UInt16(value & 0xffff)); le16(UInt16(value >> 16)) }
}
#endif
