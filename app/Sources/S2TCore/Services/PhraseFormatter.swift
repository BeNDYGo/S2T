import Foundation

enum PhraseFormatter {
    private static let commands = [
        "точка с запятой": ";", "вопросительный знак": "?", "знак вопроса": "?",
        "восклицательный знак": "!", "знак восклицания": "!",
        "запятая": ",", "точка": ".", "двоеточие": ":", "многоточие": "…",
        "тире": "—", "дефис": "-"
    ]

    // Match longer commands first, even if TinyASR punctuated their words.
    private static let commandPattern: NSRegularExpression = {
        let alternatives = commands.keys.sorted { $0.count > $1.count }.map {
            if $0 == "точка" {
                return #"точка(?!\s+(?:зрения|доступа|отсчёта|отсчета|кипения|опоры)\b)"#
            }
            return $0.replacingOccurrences(of: " ", with: #"[\s.,!?…:;]+"#)
        }.joined(separator: "|")
        return try! NSRegularExpression(
            pattern: #"\b(?:"# + alternatives + #")\b"#,
            options: .caseInsensitive
        )
    }()

    static func clean(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func format(_ text: String, cleanText: Bool) -> String {
        var output = ""
        var start = text.startIndex
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?…"))
        func appendWords(_ part: Substring, beforeCommand: Bool) {
            var words = String(part)
            if cleanText {
                words = clean(words)
            } else {
                if start != text.startIndex {
                    words = String(words.drop(while: { $0.isWhitespace || ".,;:!?…".contains($0) }))
                }
                words = words.trimmingCharacters(in: beforeCommand ? trim : .whitespacesAndNewlines)
            }
            guard !words.isEmpty else { return }
            if !output.isEmpty && !output.hasSuffix("-") { output += " " }
            output += words
        }
        for match in commandPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let mark = commands[clean(String(text[range]))] else { continue }
            appendWords(text[start..<range.lowerBound], beforeCommand: true)
            if mark == "—" && !output.isEmpty { output += " " }
            output += mark
            start = range.upperBound
        }
        appendWords(text[start...], beforeCommand: false)
        return output
    }

    static func separator(after previous: String, before next: String) -> String {
        guard !previous.isEmpty, !previous.hasSuffix("-"), let first = next.first,
              !".,;:!?…-".contains(first) else { return "" }
        return " "
    }
}
