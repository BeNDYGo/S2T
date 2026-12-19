import Foundation

public struct TranscriptRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var title: String
    public var text: String
    public var language: String
    public var durationSeconds: Double
    public var insertionMode: String

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        title: String,
        text: String,
        language: String,
        durationSeconds: Double,
        insertionMode: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title
        self.text = text
        self.language = language
        self.durationSeconds = durationSeconds
        self.insertionMode = insertionMode
    }

    public static func makeTitle(from text: String, fallbackDate: Date = Date()) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            let formatter = DateFormatter()
            formatter.dateStyle = .short
            formatter.timeStyle = .short
            return "Диктовка \(formatter.string(from: fallbackDate))"
        }
        let words = cleaned.split(whereSeparator: { $0.isWhitespace })
        let prefix = words.prefix(7).joined(separator: " ")
        return words.count > 7 ? "\(prefix)…" : prefix
    }
}
