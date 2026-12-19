import Foundation
import zlib

public struct InstalledTinyASRModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let fileURL: URL
    public let fileSizeBytes: Int64
    public let pack: TinyASRModelPack?

    let release: ModelRelease?
    let modified: Date?
    let hasBackup: Bool

    public var displayName: String {
        pack?.displayName ?? id
    }

    public var shortCode: String {
        pack?.shortCode ?? id.uppercased()
    }

    public var sizeMB: Double {
        Double(fileSizeBytes) / (1024.0 * 1024.0)
    }
}

@MainActor
@Observable
public final class ModelManager {
    public let modelsDirectory: URL
    public private(set) var installedModels: [InstalledTinyASRModel] = []
    public private(set) var downloadingProgress: [String: Double] = [:]
    public private(set) var downloadingBytes: [String: (received: Int64, total: Int64)] = [:]
    public private(set) var lastError: String?

    private let logs: AppLogStore
    private var activeTasks: [String: Task<Void, Never>] = [:]

    public init(modelsDirectory: URL? = nil, logs: AppLogStore) {
        self.logs = logs
        if let modelsDirectory {
            self.modelsDirectory = modelsDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.modelsDirectory = appSupport.appendingPathComponent("S2T/models", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.modelsDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL), let saved = try? JSONDecoder().decode(ModelIndex.self, from: data) {
            index = saved
        }
        refreshInstalledModels()
    }

    public func refreshInstalledModels() {
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: modelsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var found: [InstalledTinyASRModel] = []
        for url in urls where url.pathExtension.lowercased() == "tzf" {
            let id = url.deletingPathExtension().lastPathComponent
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let bytes = Int64(values?.fileSize ?? 0)
            guard bytes > 0 else { continue }
            found.append(InstalledTinyASRModel(
                id: id,
                fileURL: url,
                fileSizeBytes: bytes,
                pack: ModelCatalog.pack(for: id), release: ModelRelease.read(url),
                modified: values?.contentModificationDate, hasBackup: canRollback(id)
            ))
        }

        // Keep catalog order first, then custom models alphabetically
        let catalogOrder = Dictionary(uniqueKeysWithValues: ModelCatalog.allPacks.enumerated().map { ($0.element.id, $0.offset) })
        installedModels = found.sorted { a, b in
            let ia = catalogOrder[a.id] ?? Int.max
            let ib = catalogOrder[b.id] ?? Int.max
            if ia != ib { return ia < ib }
            return a.id < b.id
        }
    }

    public func isInstalled(_ modelID: String) -> Bool {
        installedModels.contains(where: { $0.id == modelID })
    }

    public func modelURL(for modelID: String) -> URL? {
        installedModels.first(where: { $0.id == modelID })?.fileURL
    }

    public func isDownloading(_ modelID: String) -> Bool {
        activeTasks[modelID] != nil
    }

    public var totalInstalledSizeMB: Double {
        installedModels.reduce(0) { $0 + $1.sizeMB }
    }

    private(set) var index = ModelIndex()
    private(set) var checking = false
    private var indexURL: URL { modelsDirectory.appendingPathComponent(".releases.json") }

    var hasUpdates: Bool {
        installedModels.contains { item in
            guard let latest = index.releases[item.id] else { return false }
            return latest.sha256 != item.release?.sha256
        }
    }

    func checkUpdates() async {
        guard !checking, activeTasks.isEmpty else { return }
        checking = true
        defer { checking = false }
        lastError = nil
        do {
            let releases = try await ModelRelease.fetch()
            for item in installedModels where item.pack != nil && item.release == nil {
                guard let pack = item.pack, let release = releases[item.id], !isDownloading(item.id) else { continue }
                if try await release.matchesLegacyFile(item.fileURL, pack: pack), !isDownloading(item.id),
                   item.modified == (try item.fileURL.resourceValues(forKeys: [.contentModificationDateKey])).contentModificationDate {
                    try release.mark(item.fileURL)
                }
            }
            refreshInstalledModels()
            index = ModelIndex(checked: Date(), releases: releases)
            try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
        } catch {
            lastError = "Не удалось проверить обновления: \(error.localizedDescription)"
        }
    }

    private func backup(_ id: String) -> URL {
        modelsDirectory.appendingPathComponent(".\(id).previous")
    }

    func canRollback(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: backup(id).path)
    }

    func rollback(_ id: String) -> Bool {
        guard let file = modelURL(for: id), !isDownloading(id), canRollback(id) else { return false }
        guard rename(backup(id).path, file.path) == 0 else {
            lastError = "Не удалось восстановить предыдущую версию"
            return false
        }
        lastError = nil
        refreshInstalledModels()
        return true
    }

    func installStaged(_ staged: URL, pack: TinyASRModelPack) throws {
        let file = modelsDirectory.appendingPathComponent(pack.id + ".tzf")
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path) {
            let copy = modelsDirectory.appendingPathComponent(".backup-\(UUID())")
            defer { try? fm.removeItem(at: copy) }
            try fm.copyItem(at: file, to: copy)
            guard rename(copy.path, backup(pack.id).path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        guard rename(staged.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        refreshInstalledModels()
    }

    public func downloadPack(_ pack: TinyASRModelPack, onInstalled: (@MainActor () -> Void)? = nil) {
        let id = pack.id
        guard !isDownloading(id) else { return }
        lastError = nil
        downloadingProgress[id] = 0
        activeTasks[id] = Task {
            let staged = modelsDirectory.appendingPathComponent(".stage-\(UUID())")
            defer {
                try? FileManager.default.removeItem(at: staged)
                activeTasks[id] = nil
                downloadingProgress[id] = nil
                downloadingBytes[id] = nil
            }
            do {
                let releases = try await ModelRelease.fetch()
                guard let release = releases[id] else { throw URLError(.resourceUnavailable) }
                let delegate = DownloadDelegate { received, _ in
                    Task { @MainActor in
                        guard self.isDownloading(id) else { return }
                        self.downloadingBytes[id] = (received, Int64(release.size))
                        self.downloadingProgress[id] = min(Double(received) / Double(release.size), 0.99)
                    }
                }
                let (archive, response) = try await URLSession.shared.download(from: release.url(pack), delegate: delegate)
                defer { try? FileManager.default.removeItem(at: archive) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try await Task.detached { try release.unpack(archive, to: staged) }.value
                let aux = try await ensureAuxiliaryFiles()
                let probe = TinyASREngine(logs: logs)
                try await probe.loadModel(asrURL: staged, vadURL: aux.vadURL, paraURL: aux.paraURL, modelID: id)
                await probe.unloadModel()
                try Task.checkCancellation()
                try installStaged(staged, pack: pack)
                index.releases[id] = release
                try? JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
                onInstalled?()
            } catch {
                if !Task.isCancelled {
                    lastError = "Не удалось установить \(id): \(error.localizedDescription)"
                    logs.log(lastError ?? "", level: .error, source: "Models")
                }
            }
        }
    }

    public func cancelDownload(_ modelID: String) {
        activeTasks[modelID]?.cancel()
    }

    public func deleteModel(id: String) throws {
        guard let item = installedModels.first(where: { $0.id == id }) else { return }
        try FileManager.default.removeItem(at: item.fileURL)
        try? FileManager.default.removeItem(at: backup(id))
        refreshInstalledModels()
        logs.log("Модель \(id) удалена", source: "Models")
    }

    public func importCustomFile(url: URL) throws -> String {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let filename = url.lastPathComponent
        if filename.lowercased().hasSuffix(".tzf.gz") {
            let baseID = String(filename.dropLast(7))
            let dest = modelsDirectory.appendingPathComponent("\(baseID).tzf")
            try Self.decompressGzip(from: url, to: dest)
            refreshInstalledModels()
            logs.log("Импортирован и распакован файл \(filename)", source: "Models")
            return baseID
        } else if url.pathExtension.lowercased() == "tzf" {
            let baseID = url.deletingPathExtension().lastPathComponent
            let dest = modelsDirectory.appendingPathComponent("\(baseID).tzf")
            let tmp = modelsDirectory.appendingPathComponent("\(baseID).tzf.tmp")
            try? FileManager.default.removeItem(at: tmp)
            try FileManager.default.copyItem(at: url, to: tmp)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            refreshInstalledModels()
            logs.log("Импортирован файл \(filename)", source: "Models")
            return baseID
        } else {
            throw NSError(
                domain: "S2T.Models",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Поддерживаются только файлы .tzf и .tzf.gz"]
            )
        }
    }

    public func importFromTelegramCache() -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let searchRoots = [
            home.appendingPathComponent("Library/Application Support/Telegram/OnDeviceSpeech", isDirectory: true),
            home.appendingPathComponent("Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram", isDirectory: true),
            home.appendingPathComponent("Library/Application Support/Telegram Desktop", isDirectory: true)
        ]

        var importedCount = 0
        for root in searchRoots where FileManager.default.fileExists(atPath: root.path) {
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let fileURL as URL in enumerator {
                let lower = fileURL.lastPathComponent.lowercased()
                if lower.hasSuffix(".tzf") || lower.hasSuffix(".tzf.gz") {
                    if (try? importCustomFile(url: fileURL)) != nil {
                        importedCount += 1
                    }
                } else if lower.hasSuffix(".model"),
                          !lower.hasPrefix("silero"),
                          !lower.hasPrefix("tinylid"),
                          Self.looksLikeTinyASRFile(url: fileURL) {
                    let rawStem = fileURL.deletingPathExtension().lastPathComponent
                    // Telegram macOS names files like "en,ru,uk-523456.model" -> normalize to "en-ru-uk"
                    let keyPart = rawStem.split(separator: "-", maxSplits: 1).first.map(String.init) ?? rawStem
                    let normalizedID = keyPart.replacingOccurrences(of: ",", with: "-")
                    let dest = modelsDirectory.appendingPathComponent("\(normalizedID).tzf")
                    let tmp = modelsDirectory.appendingPathComponent("\(normalizedID).tzf.tmp")
                    do {
                        try? FileManager.default.removeItem(at: tmp)
                        try FileManager.default.copyItem(at: fileURL, to: tmp)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tmp, to: dest)
                        importedCount += 1
                    } catch {
                        try? FileManager.default.removeItem(at: tmp)
                    }
                }
            }
        }

        if importedCount > 0 {
            refreshInstalledModels()
            logs.log("Найдено и импортировано моделей из кэша Telegram: \(importedCount)", source: "Models")
        } else {
            logs.log("Модели TinyASR в локальном кэше Telegram не найдены", level: .warning, source: "Models")
        }
        return importedCount
    }

    private nonisolated static func looksLikeTinyASRFile(url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4), header.count >= 3 else { return false }
        // TinyASR TZF1..TZF9 magic starts with ASCII "TZF"
        return header[0] == 0x54 && header[1] == 0x5A && header[2] == 0x46
    }

    public func ensureAuxiliaryFiles() async throws -> (vadURL: URL, paraURL: URL?) {
        let vadURL = modelsDirectory.appendingPathComponent("silero_vad.onnx")
        let paraURL = modelsDirectory.appendingPathComponent("tinypar.tpar")

        if !FileManager.default.fileExists(atPath: vadURL.path) {
            if let bundled = Self.findBundledResource(name: "silero_vad", ext: "onnx") {
                try FileManager.default.copyItem(at: bundled, to: vadURL)
            } else {
                logs.log("Скачивание Silero VAD (1.9 МБ)...", source: "Models")
                let remote = URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/silero_vad.onnx.gz")!
                try await downloadAndGunzip(from: remote, to: vadURL)
            }
        }

        if !FileManager.default.fileExists(atPath: paraURL.path) {
            if let bundled = Self.findBundledResource(name: "tinypar", ext: "tpar") {
                try? FileManager.default.copyItem(at: bundled, to: paraURL)
            } else {
                logs.log("Скачивание TinyPar (0.7 МБ)...", source: "Models")
                let remote = URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/tinypar.tpar.gz")!
                try? await downloadAndGunzip(from: remote, to: paraURL)
            }
        }

        let resolvedPara = FileManager.default.fileExists(atPath: paraURL.path) ? paraURL : nil
        return (vadURL, resolvedPara)
    }

    private func downloadAndGunzip(from url: URL, to destination: URL) async throws {
        let (tempURL, response) = try await URLSession.shared.download(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let gzTemp = FileManager.default.temporaryDirectory.appendingPathComponent("s2t-aux-\(UUID().uuidString).gz")
        try? FileManager.default.removeItem(at: gzTemp)
        try FileManager.default.moveItem(at: tempURL, to: gzTemp)
        defer { try? FileManager.default.removeItem(at: gzTemp) }
        try await Task.detached(priority: .userInitiated) {
            try Self.decompressGzip(from: gzTemp, to: destination)
        }.value
    }

    private nonisolated static func findBundledResource(name: String, ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        if let url = Bundle.module.url(forResource: name, withExtension: ext) {
            return url
        }
        return nil
    }

    public nonisolated static func decompressGzip(from sourceURL: URL, to destinationURL: URL) throws {
        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tmpURL = parentDir.appendingPathComponent(destinationURL.lastPathComponent + ".tmp")
        try? FileManager.default.removeItem(at: tmpURL)

        guard let gz = gzopen(sourceURL.path, "rb") else {
            throw NSError(
                domain: "S2T.Gzip",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось открыть gzip-файл \(sourceURL.lastPathComponent)"]
            )
        }
        defer { gzclose(gz) }

        FileManager.default.createFile(atPath: tmpURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: tmpURL)
        defer { try? outHandle.close() }

        let bufferSize = 65536
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while true {
            let readBytes = gzread(gz, &buffer, UInt32(bufferSize))
            if readBytes > 0 {
                try outHandle.write(contentsOf: buffer[0..<Int(readBytes)])
            } else if readBytes == 0 {
                break
            } else {
                var errNum: Int32 = 0
                let msg = gzerror(gz, &errNum).map { String(cString: $0) } ?? "Ошибка чтения gzip"
                try? FileManager.default.removeItem(at: tmpURL)
                throw NSError(domain: "S2T.Gzip", code: Int(errNum), userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.moveItem(at: tmpURL, to: destinationURL)
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
    }
}
