import Foundation
import CTinyASR
import Darwin
import os

public enum EngineStatus: String, Sendable {
    case unloaded
    case loading
    case ready
    case error

    public var displayText: String {
        switch self {
        case .unloaded: return "Модель не загружена"
        case .loading: return "Загрузка модели..."
        case .ready: return "Готов"
        case .error: return "Ошибка"
        }
    }
}

public struct TinyASRWord: Codable, Equatable, Sendable {
    public let text: String
    public let start: Double?
    public let end: Double?
    public let join: Bool

    public init(text: String, start: Double? = nil, end: Double? = nil, join: Bool = false) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.text = (try? c.decode(String.self, forKey: .text)) ?? ""
        self.start = try? c.decodeIfPresent(Double.self, forKey: .start)
        self.end = try? c.decodeIfPresent(Double.self, forKey: .end)
        self.join = (try? c.decodeIfPresent(Bool.self, forKey: .join)) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case text, start, end, join
    }
}

public struct Transcription: Sendable {
    public let text: String
    public let language: String?
}

public enum TinyASRTextFormatter {
    public static func appendWords(_ words: [TinyASRWord], to base: String) -> String {
        var out = base
        for w in words {
            if w.text.isEmpty { continue }
            let needsSpace = !out.isEmpty
                && !out.hasSuffix("\n")
                && !out.hasSuffix(" ")
                && !w.join
                && w.text != "\n"
                && w.text != "\n\n"
            if needsSpace {
                out.append(" ")
            }
            out.append(w.text)
        }
        return out
    }

    public static func joinWords(_ words: [TinyASRWord]) -> String {
        appendWords(words, to: "")
    }
}

private final class TinyASRCoreBox: @unchecked Sendable {
    var models: OpaquePointer?
    func freeModels() {
        if let m = models {
            tinyasr_free(m)
            models = nil
        }
    }

    deinit {
        freeModels()
    }
}

@MainActor
@Observable
public final class TinyASREngine {
    public private(set) var status: EngineStatus = .unloaded
    public private(set) var loadedModelID: String?
    public private(set) var availableSubLanguages: [String] = []
    public private(set) var rssMB: Double = 0
    public private(set) var errorMessage: String?

    private let logs: AppLogStore
    private let queue = DispatchQueue(label: "io.github.bendygo.S2T.tinyasr", qos: .userInitiated)
    private let core = TinyASRCoreBox()

    public init(logs: AppLogStore) {
        self.logs = logs
        refreshMemoryUsage()
    }

    public func refreshMemoryUsage() {
        rssMB = Self.currentProcessRSSMB()
    }

    public func loadModel(
        asrURL: URL,
        vadURL: URL,
        paraURL: URL?,
        modelID: String
    ) async throws {
        status = .loading
        errorMessage = nil
        logs.log("Загрузка модели \(modelID) (\(asrURL.lastPathComponent))...", source: "TinyASR")

        let box = self.core
        let perfCores = Self.performanceCoreCount()

        let langs: [String] = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                box.freeModels()

                do {
                    let asrData = try Data(contentsOf: asrURL, options: .mappedIfSafe)
                    let vadData = try Data(contentsOf: vadURL, options: .mappedIfSafe)
                    let paraData = paraURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }

                    var errBuf = [CChar](repeating: 0, count: 512)
                    let modelsPtr: OpaquePointer? = asrData.withUnsafeBytes { asrRaw in
                        vadData.withUnsafeBytes { vadRaw in
                            guard let asrBase = asrRaw.bindMemory(to: UInt8.self).baseAddress,
                                  let vadBase = vadRaw.bindMemory(to: UInt8.self).baseAddress else {
                                return nil
                            }
                            return tinyasr_load(
                                asrBase,
                                asrData.count,
                                vadBase,
                                vadData.count,
                                &errBuf,
                                errBuf.count
                            )
                        }
                    }

                    guard let modelsPtr else {
                        let reason = Self.cString(from: errBuf)
                        throw NSError(
                            domain: "S2T.TinyASR",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: reason.isEmpty ? "Не удалось загрузить модель \(modelID)" : reason]
                        )
                    }

                    tinyasr_set_threads(modelsPtr, UInt32(max(1, perfCores)))

                    if let paraData, !paraData.isEmpty {
                        var paraErr = [CChar](repeating: 0, count: 256)
                        let ok = paraData.withUnsafeBytes { paraRaw -> Int32 in
                            guard let base = paraRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                            return tinyasr_set_para(modelsPtr, base, paraData.count, &paraErr, paraErr.count)
                        }
                        if ok != 1 {
                            // Non-fatal; paragraphing just stays disabled
                        }
                    }

                    var modelLangs: [String] = []
                    let count = tinyasr_lang_count(modelsPtr)
                    for i in 0..<count {
                        if let ptr = tinyasr_lang(modelsPtr, i) {
                            let code = String(cString: ptr).lowercased()
                            if !ModelCatalog.globallyExcludedLanguages.contains(code) {
                                modelLangs.append(code)
                            }
                        }
                    }
                    // Prioritize Russian first when present alongside English
                    if let ruIdx = modelLangs.firstIndex(of: "ru"), ruIdx != 0 {
                        modelLangs.remove(at: ruIdx)
                        modelLangs.insert("ru", at: 0)
                    }

                    box.models = modelsPtr
                    continuation.resume(returning: modelLangs)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        self.loadedModelID = modelID
        self.availableSubLanguages = langs
        self.status = .ready
        refreshMemoryUsage()
        logs.log(
            "TinyASR v\(tinyasr_version()) готов: \(modelID) [\(langs.joined(separator: ", "))], потоки: \(perfCores), RAM: \(Int(rssMB)) МБ",
            source: "TinyASR"
        )
    }

    public func unloadModel() async {
        let box = self.core
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                box.freeModels()
                cont.resume()
            }
        }
        loadedModelID = nil
        availableSubLanguages = []
        status = .unloaded
        refreshMemoryUsage()
        logs.log("Модель выгружена из памяти (RAM: \(Int(rssMB)) МБ)", source: "TinyASR")
    }

    private var cancellation: OSAllocatedUnfairLock<Bool>?

    func cancelTranscription() {
        cancellation?.withLock { $0 = true }
    }

    func transcribe(_ recording: DictationRecording, languages: [String]) async throws -> Transcription {
        let samples = recording.samples
        guard !samples.isEmpty else { return Transcription(text: "", language: nil) }
        let selected = languages.map { $0.lowercased() }.filter { availableSubLanguages.contains($0) }
        let csv = (selected.isEmpty ? availableSubLanguages : selected).joined(separator: ",")
        guard status == .ready, !csv.isEmpty else {
            throw NSError(domain: "S2T.TinyASR", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Нет доступной модели для выбранных языков"])
        }

        let box = core
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        cancellation = cancelled
        let started = ContinuousClock.now
        let result: Transcription = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    let beam: UInt32 = ProcessInfo.processInfo.activeProcessorCount <= 4 ? 2 : 4
                    let handle = samples.withUnsafeBufferPointer { buffer in
                        tinyasr_file_new(box.models, buffer.baseAddress, buffer.count, csv, beam)
                    }
                    guard let handle else {
                        throw NSError(domain: "S2T.TinyASR", code: 3,
                                      userInfo: [NSLocalizedDescriptionKey: "Не удалось обработать аудиозапись"])
                    }
                    defer { tinyasr_file_free(handle) }

                    let decoder = JSONDecoder()
                    var words: [TinyASRWord] = []
                    while true {
                        if cancelled.withLock({ $0 }) { throw CancellationError() }
                        guard let json = tinyasr_file_next(handle) else { break }
                        let data = Data(bytes: json, count: strlen(json))
                        words += try decoder.decode([TinyASRWord].self, from: data)
                    }
                    let language = tinyasr_file_lang(handle).map { String(cString: $0) }
                    return Transcription(text: TinyASRTextFormatter.joinWords(words), language: language)
                })
            }
        }
        let elapsed = started.duration(to: .now).formatted(.units(allowed: [.milliseconds]))
        refreshMemoryUsage()
        logs.log("Аудио: \(Int(recording.duration * 1000)) мс, распознавание: \(elapsed), языки: \(csv)", source: "TinyASR")
        return result
    }

    private nonisolated static func cString(from buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private nonisolated static func performanceCoreCount() -> Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0 && count > 0 {
            return min(Int(count), 8)
        }
        return min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 1), 4)
    }

    public nonisolated static func currentProcessRSSMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            return Double(info.resident_size) / (1024.0 * 1024.0)
        }
        return 0
    }
}
