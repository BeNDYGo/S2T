import Foundation
import CryptoKit
import zlib

struct ModelRelease: Codable, Sendable, Hashable {
    let sha256: String
    let date: Date
    let revision: String
    let size: Int

    func url(_ pack: TinyASRModelPack) -> URL {
        URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(revision)/models/\(pack.remoteFileName)")!
    }

    static func parse(_ data: Data) throws -> [String: ModelRelease] {
        struct Entry: Decodable {
            struct Commit: Decodable { let date: String; let id: String }
            struct LFS: Decodable { let oid: String; let size: Int }
            let path: String
            let lastCommit: Commit?
            let lfs: LFS?
        }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var releases = [String: ModelRelease]()
        for pack in ModelCatalog.allPacks {
            guard let entry = entries.first(where: { $0.path == "models/" + pack.remoteFileName }),
                  let lfs = entry.lfs, let commit = entry.lastCommit,
                  lfs.oid.count == 64, lfs.oid.allSatisfy(\.isHexDigit), lfs.size > 8,
                  commit.id.count == 40, commit.id.allSatisfy(\.isHexDigit),
                  let date = (try? format.parse(commit.date)) ?? (try? Date(commit.date, strategy: .iso8601))
            else { continue }
            releases[pack.id] = ModelRelease(sha256: lfs.oid, date: date, revision: commit.id, size: lfs.size)
        }
        guard !releases.isEmpty else { throw URLError(.cannotParseResponse) }
        return releases
    }

    static func fetch() async throws -> [String: ModelRelease] {
        let url = URL(string: "https://huggingface.co/api/models/TelegramMessenger/TinyASR/tree/main/models?expand=true")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try parse(data)
    }

    // Older installations kept only the decompressed file. Compare gzip CRC and
    // uncompressed size once, without downloading the archive during a check.
    func matchesLegacyFile(_ file: URL, pack: TinyASRModelPack) async throws -> Bool {
        var request = URLRequest(url: url(pack), timeoutInterval: 30)
        request.setValue("bytes=\(size-8)-\(size-1)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 206 else { throw URLError(.badServerResponse) }
        var trailer = Data()
        for try await byte in bytes.prefix(8) { trailer.append(byte) }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)) }
        return trailer == [UInt32(crc).littleEndian, UInt32(data.count).littleEndian].withUnsafeBytes { Data($0) }
    }

    func unpack(_ archive: URL, to file: URL) throws {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard data.count == size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw URLError(.cannotDecodeContentData)
        }
        try ModelManager.decompressGzip(from: archive, to: file)
        try mark(file)
    }

    // Keep version metadata attached to the file through backup and rollback.
    private static let attribute = "io.github.bendygo.S2T.release"
    func mark(_ file: URL) throws {
        let data = try JSONEncoder().encode(self)
        let status = data.withUnsafeBytes { setxattr(file.path, Self.attribute, $0.baseAddress, $0.count, 0, 0) }
        guard status == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func read(_ file: URL) -> ModelRelease? {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let n = getxattr(file.path, attribute, &buffer, buffer.count, 0, 0)
        guard n > 0 else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(buffer.prefix(n)))
    }
}

struct ModelIndex: Codable {
    var checked: Date?
    var releases: [String: ModelRelease] = [:]
    var due: Bool { checked.map { Date().timeIntervalSince($0) >= 7 * 86400 } ?? true }
}
