import Foundation

public enum AppLogLevel: String, Sendable {
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

@MainActor
@Observable
public final class AppLogStore {
    public private(set) var lines: [String] = []
    private let maxLines = 500
    private let formatter: DateFormatter

    public init() {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        self.formatter = df
    }

    public var formattedText: String {
        lines.joined(separator: "\n")
    }

    public func log(_ message: String, level: AppLogLevel = .info, source: String = "S2T") {
        let timestamp = formatter.string(from: Date())
        let entry = "[\(timestamp)] [\(source)] [\(level.rawValue)] \(message)"
        lines.append(entry)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
    }

    public func clear() {
        lines.removeAll()
    }
}
