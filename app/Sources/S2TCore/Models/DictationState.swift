import Foundation

public enum DictationPhase: String, Sendable {
    case idle
    case preparing
    case recording
    case finalizing
    case error
}

public enum DictationTarget: String, Sendable {
    case externalApp
    case transcriptWindow
}

@MainActor
@Observable
public final class DictationState {
    public var phase: DictationPhase = .idle
    public var target: DictationTarget = .externalApp
    var phraseText = ""
    public var audioLevel: Float = 0
    public var levelHistory: [Float] = Array(repeating: 0, count: 16)
    public var elapsedSeconds: TimeInterval = 0
    public var errorMessage: String?
    public var activeRecordID: UUID?

    public init() {}

    public var isActive: Bool {
        phase == .preparing || phase == .recording || phase == .finalizing
    }

    public func pushAudioLevel(_ level: Float) {
        audioLevel = level
        levelHistory.removeFirst()
        levelHistory.append(level)
    }

    public func reset() {
        phase = .idle
        phraseText = ""
        audioLevel = 0
        levelHistory = Array(repeating: 0, count: 16)
        elapsedSeconds = 0
        errorMessage = nil
        activeRecordID = nil
    }
}
