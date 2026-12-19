import Foundation

/// Two independent pipe tasks keep microphone delivery independent of ASR latency.
final class PauseDetector {
    let input: AsyncStream<[Float]>.Continuation
    let phrases: AsyncThrowingStream<DictationRecording, Error>
    private let process = Process()
    private let writer: Task<Void, Never>

    private static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/S2T/Silero")
    private static let python = root.appendingPathComponent("venv/bin/python")

    static func install() async throws -> Bool {
        guard let script = Bundle.main.url(forResource: "install-silero", withExtension: "sh")
                ?? Bundle.module.url(forResource: "install-silero", withExtension: "sh") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        try process.run()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 && installed)
            }
        }
    }

    static var installed: Bool {
        let packages = root.appendingPathComponent("venv/lib/python3.12/site-packages")
        return FileManager.default.isExecutableFile(atPath: python.path)
            && FileManager.default.fileExists(atPath: packages.appendingPathComponent("onnxruntime/__init__.py").path)
    }

    init(milliseconds: Int) throws {
        func resource(_ name: String, _ ext: String) throws -> URL {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext)
                ?? Bundle.module.url(forResource: name, withExtension: ext) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return url
        }
        let source = Pipe(), sink = Pipe()
        process.executableURL = Self.python
        process.arguments = try ["-I", "-B", resource("silero", "py").path,
                                 resource("silero_vad", "onnx").path, String(milliseconds)]
        process.standardInput = source
        process.standardOutput = sink
        try process.run()
        let (audio, continuation) = AsyncStream<[Float]>.makeStream()
        input = continuation
        let handle = source.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        writer = Task.detached {
            defer { try? handle.close() }
            do {
                for await samples in audio {
                    try samples.withUnsafeBytes { try handle.write(contentsOf: $0) }
                }
            } catch {
                continuation.finish()
            }
        }

        let output = sink.fileHandleForReading
        let child = process
        phrases = AsyncThrowingStream { stream in
            Task.detached {
                do {
                    while let prefix = try Self.read(output, count: 4) {
                        let bytes = Int(prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
                        guard bytes > 0, bytes <= 31 * 16000 * 4, bytes.isMultiple(of: 4),
                              let data = try Self.read(output, count: bytes) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        var phrase = DictationRecording()
                        phrase.append(data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
                        stream.yield(phrase)
                    }
                    child.waitUntilExit()
                    guard child.terminationStatus == 0 else {
                        throw NSError(domain: "S2T.VAD", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "Ошибка детектора речи Silero"])
                    }
                    stream.finish()
                } catch {
                    stream.finish(throwing: error)
                }
            }
        }
    }

    private static func read(_ handle: FileHandle, count: Int) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
                if data.isEmpty { return nil }
                throw CocoaError(.fileReadCorruptFile)
            }
            data.append(chunk)
        }
        return data
    }

    func cancel() {
        input.finish()
        writer.cancel()
        if process.isRunning { process.terminate() }
    }
}
