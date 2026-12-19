import Foundation
import AVFoundation
import CoreAudio
import CoreMedia

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let deviceID: AudioDeviceID

    public init(id: String, name: String, deviceID: AudioDeviceID) {
        self.id = id
        self.name = name
        self.deviceID = deviceID
    }
}

public enum AudioPermissionStatus: Sendable {
    case authorized
    case denied
    case notDetermined

    public var isAuthorized: Bool { self == .authorized }
}

struct DictationRecording: Sendable {
    private static let sampleRate = 16_000
    private static let leadIn = sampleRate / 5
    private(set) var samples: [Float] = []

    var duration: TimeInterval {
        Double(max(0, samples.count - Self.leadIn)) / Double(Self.sampleRate)
    }

    mutating func append(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        // TinyASR can miss the first word when speech begins at sample zero.
        if samples.isEmpty {
            samples = Array(repeating: 0, count: Self.leadIn)
        }
        samples.append(contentsOf: chunk)
    }
}

@MainActor
public final class AudioCaptureService {
    private var session: AVCaptureSession?
    private var audioOutput: AVCaptureAudioDataOutput?
    private var captureDelegate: CaptureDelegate?
    private let captureQueue = DispatchQueue(label: "io.github.bendygo.S2T.audioCapture", qos: .userInitiated)

    public init() {}

    public static func permissionStatus() -> AudioPermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .authorized
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    public static func requestPermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public static func listInputDevices() -> [AudioInputDevice] {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        ) == noErr else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        var devices: [AudioInputDevice] = []
        for devID in deviceIDs {
            guard hasInputStreams(deviceID: devID),
                  let uid = stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID: devID, selector: kAudioObjectPropertyName) else {
                continue
            }
            devices.append(AudioInputDevice(id: uid, name: name, deviceID: devID))
        }
        return devices
    }

    public func startCapture(
        deviceUID: String?,
        phraseInput: AsyncStream<[Float]>.Continuation? = nil,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        stopCapture()

        let device: AVCaptureDevice
        if let deviceUID,
           let matched = AVCaptureDevice(uniqueID: deviceUID),
           matched.hasMediaType(.audio) {
            device = matched
        } else if let defaultDevice = AVCaptureDevice.default(for: .audio) {
            device = defaultDevice
        } else {
            throw NSError(
                domain: "S2T.Audio",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Микрофон недоступен"]
            )
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(
                domain: "S2T.Audio",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось создать формат PCM Float32 16 кГц"]
            )
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw NSError(
                domain: "S2T.Audio",
                code: 4,
                userInfo: [
                    NSLocalizedDescriptionKey: "Не удалось открыть микрофон «\(device.localizedName)»: \(error.localizedDescription)"
                ]
            )
        }

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let session = AVCaptureSession()
        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw NSError(
                domain: "S2T.Audio",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось выбрать микрофон «\(device.localizedName)»"]
            )
        }
        session.addInput(input)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw NSError(
                domain: "S2T.Audio",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось настроить аудиовыход для «\(device.localizedName)»"]
            )
        }
        session.addOutput(output)
        session.commitConfiguration()

        let delegate = CaptureDelegate(targetFormat: targetFormat, phraseInput: phraseInput, onLevel: onLevel)
        output.setSampleBufferDelegate(delegate, queue: captureQueue)

        session.startRunning()
        guard session.isRunning else {
            output.setSampleBufferDelegate(nil, queue: nil)
            throw NSError(
                domain: "S2T.Audio",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось запустить захват с микрофона «\(device.localizedName)»"]
            )
        }

        self.session = session
        self.audioOutput = output
        self.captureDelegate = delegate
    }

    @discardableResult
    func stopCapture() -> DictationRecording {
        session?.stopRunning()
        audioOutput?.setSampleBufferDelegate(nil, queue: nil)
        session = nil
        audioOutput = nil
        // Drain callbacks already queued before reading the recording.
        let delegate = captureDelegate
        captureDelegate = nil
        return captureQueue.sync { delegate?.recording ?? DictationRecording() }
    }

    nonisolated static func extractSamples(
        from sampleBuffer: CMSampleBuffer,
        targetFormat: AVAudioFormat,
        converter: inout AVAudioConverter?
    ) -> [Float]? {
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }

        var asbd = asbdPtr.pointee
        let isFloat32 = asbd.mFormatID == kAudioFormatLinearPCM
            && (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && asbd.mBitsPerChannel == 32
            && (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0

        if isFloat32,
           asbd.mChannelsPerFrame == 1,
           abs(asbd.mSampleRate - targetFormat.sampleRate) < 1.0,
           let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) {
            let byteCount = frameCount * MemoryLayout<Float>.size
            guard CMBlockBufferGetDataLength(blockBuffer) >= byteCount else {
                return nil
            }
            var samples = [Float](repeating: 0, count: frameCount)
            let status = samples.withUnsafeMutableBytes { raw in
                guard let baseAddress = raw.baseAddress else { return OSStatus(-1) }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: byteCount,
                    destination: baseAddress
                )
            }
            return status == kCMBlockBufferNoErr ? samples : nil
        }

        // Fallback if macOS delivers a format different from the requested 16 kHz mono Float32.
        guard let sourceFormat = AVAudioFormat(streamDescription: &asbd),
              let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        let copyStatus = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frameCount),
            into: pcmBuffer.mutableAudioBufferList
        )
        guard copyStatus == noErr else { return nil }

        if converter == nil || converter?.inputFormat != sourceFormat {
            converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
        }
        guard let activeConverter = converter else { return nil }
        return convert(pcmBuffer, using: activeConverter)
    }

    nonisolated static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter) -> [Float]? {
        let targetFormat = converter.outputFormat
        let inputFormat = converter.inputFormat
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let convertedBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: outputCapacity
        ) else {
            return nil
        }

        final class InputBox: @unchecked Sendable {
            var consumed = false
            let buffer: AVAudioPCMBuffer
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let box = InputBox(buffer)

        var error: NSError?
        let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
            if box.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            box.consumed = true
            outStatus.pointee = .haveData
            return box.buffer
        }

        guard status != .error, error == nil, convertedBuffer.frameLength > 0,
              let channelData = convertedBuffer.floatChannelData else {
            return nil
        }

        let count = Int(convertedBuffer.frameLength)
        return Array(UnsafeBufferPointer(start: channelData[0], count: count))
    }

    private nonisolated static func computeRMSLevel(samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples {
            sum += s * s
        }
        let rms = sqrt(sum / Float(samples.count))
        return min(max((rms - 0.002) * 9.0, 0), 1)
    }

    private static func hasInputStreams(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else {
            return false
        }
        return size > 0
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let unmanaged = cfStr else {
            return nil
        }
        return unmanaged.takeRetainedValue() as String
    }

    private final class CaptureDelegate: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let targetFormat: AVAudioFormat
        private(set) var recording = DictationRecording()
        private let onLevel: @Sendable (Float) -> Void
        private let phraseInput: AsyncStream<[Float]>.Continuation?
        private var sampleCount = 0
        private var nextLevelSample = 0
        private var fallbackConverter: AVAudioConverter?

        init(
            targetFormat: AVAudioFormat,
            phraseInput: AsyncStream<[Float]>.Continuation?,
            onLevel: @escaping @Sendable (Float) -> Void
        ) {
            self.targetFormat = targetFormat
            self.phraseInput = phraseInput
            self.onLevel = onLevel
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard let samples = AudioCaptureService.extractSamples(
                from: sampleBuffer,
                targetFormat: targetFormat,
                converter: &fallbackConverter
            ), !samples.isEmpty else {
                return
            }
            if let phraseInput {
                phraseInput.yield(samples)
            } else {
                recording.append(samples)
            }
            sampleCount += samples.count
            if sampleCount >= nextLevelSample {
                nextLevelSample = sampleCount + 800 // At most 20 HUD updates per second at 16 kHz.
                onLevel(AudioCaptureService.computeRMSLevel(samples: samples))
            }
        }
    }
}
