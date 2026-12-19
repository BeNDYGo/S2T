import SwiftUI
import AppKit

public struct StatusDot: View {
    public let color: Color
    public var size: CGFloat = 7

    public init(color: Color, size: CGFloat = 7) {
        self.color = color
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
    }
}

enum VoiceStyle {
    static let indigo = Color(red: 0.34, green: 0.33, blue: 0.91)
    static let aqua = Color(red: 0.05, green: 0.72, blue: 0.75)
    static let gradient = LinearGradient(colors: [indigo, .blue, aqua], startPoint: .leading, endPoint: .trailing)
}

struct VoiceWave: View {
    var levels: [Float]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let resting: [Float] = [
        0.12, 0.24, 0.42, 0.26, 0.56, 0.9, 0.68, 0.38, 0.2, 0.32, 0.65, 1,
        0.8, 0.52, 0.32, 0.18, 0.36, 0.62, 0.45, 0.24, 0.12
    ]

    var body: some View {
        let values = levels ?? Self.resting
        GeometryReader { proxy in
            let step = proxy.size.width / CGFloat(max(values.count, 1))
            let width = step * 0.6
            Rectangle().mask {
                HStack(spacing: step - width) {
                    ForEach(values.indices, id: \.self) { index in
                        let amplitude = CGFloat(min(max(values[index], 0), 1))
                        Capsule()
                            .frame(width: width, height: max(width, proxy.size.height * amplitude))
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: values)
        }
        .accessibilityHidden(true)
    }
}

struct ElapsedTime: View {
    let seconds: TimeInterval

    var body: some View {
        Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))))
            .monospacedDigit()
    }
}

public struct ModelDownloadProgressBar: View {
    public let downloadedMB: Double?
    public let totalMB: Double?
    public let progress: Double?
    public let modelName: String

    public init(downloadedMB: Double?, totalMB: Double?, progress: Double?, modelName: String) {
        self.downloadedMB = downloadedMB
        self.totalMB = totalMB
        self.progress = progress
        self.modelName = modelName
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Скачивание \(modelName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let downloadedMB, let totalMB {
                    Text("\(Int(downloadedMB)) / \(Int(totalMB)) МБ")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: min(max(progress ?? 0, 0), 1))
                .progressViewStyle(.linear)
        }
    }
}

/// Native AppKit NSTextView log console adapting to Light & Dark mode.
public struct SelectableLogTextView: NSViewRepresentable {
    public let lines: [String]

    public init(lines: [String]) {
        self.lines = lines
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.allowsUndo = false
        textView.isRichText = true
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.autoresizingMask = [.width]
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView
        context.coordinator.lastLineCount = 0
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let joined = lines.joined(separator: "\n")
        guard context.coordinator.lastRenderedText != joined else { return }

        let wasAtBottom: Bool = {
            let clip = scrollView.contentView
            let docHeight = textView.bounds.height
            let visibleMaxY = clip.bounds.origin.y + clip.bounds.height
            return docHeight - visibleMaxY < 32
        }()

        let selectedRange = textView.selectedRange()
        let attributed = buildAttributedLog(lines: lines)
        textView.textStorage?.setAttributedString(attributed)
        context.coordinator.lastRenderedText = joined
        context.coordinator.lastLineCount = lines.count

        let maxLen = (textView.string as NSString).length
        if selectedRange.length > 0 && selectedRange.location + selectedRange.length <= maxLen {
            textView.setSelectedRange(selectedRange)
        } else if wasAtBottom && maxLen > 0 {
            textView.scrollRangeToVisible(NSRange(location: maxLen, length: 0))
        }
    }

    private func buildAttributedLog(lines: [String]) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        if lines.isEmpty {
            return NSAttributedString(
                string: "Логи появятся здесь после запуска...",
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.secondaryLabelColor
                ]
            )
        }

        let result = NSMutableAttributedString()
        for (idx, line) in lines.enumerated() {
            let color: NSColor
            if line.localizedCaseInsensitiveContains("[ERROR]") {
                color = .systemRed
            } else if line.localizedCaseInsensitiveContains("[WARN]") {
                color = .systemOrange
            } else {
                color = .labelColor
            }

            let suffix = idx == lines.count - 1 ? "" : "\n"
            result.append(NSAttributedString(
                string: line + suffix,
                attributes: [
                    .font: font,
                    .foregroundColor: color
                ]
            ))
        }
        return result
    }

    public final class Coordinator {
        var lastRenderedText: String = ""
        var lastLineCount: Int = 0
    }
}
