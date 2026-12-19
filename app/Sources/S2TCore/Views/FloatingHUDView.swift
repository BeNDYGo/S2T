import SwiftUI

struct FloatingHUDView: View {
    let coordinator: DictationCoordinator
    let attachedToNotch: Bool
    let notchTopInset: CGFloat
    let minNotchWidth: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            if attachedToNotch {
                Color.clear.frame(height: notchTopInset)
            }
            Group {
                if let completion = coordinator.hudCompletionState, !coordinator.state.isActive {
                    completionRow(completion)
                } else {
                    controls
                }
            }
            .padding(.horizontal, 12)
            .frame(minWidth: attachedToNotch ? minNotchWidth + 24 : 210, minHeight: 40)
        }
        .modifier(IndicatorBackground(attached: attachedToNotch))
        .fixedSize()
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button("Остановить диктовку", systemImage: "stop.circle.fill") {
                Task { await coordinator.stopDictation() }
            }
            .labelStyle(.iconOnly)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .red)
            .font(.title2)
            .buttonStyle(.plain)
            .help("Остановить диктовку")
            .disabled(coordinator.state.phase == .finalizing)

            if coordinator.state.phase == .recording {
                VoiceWave(levels: coordinator.state.levelHistory)
                    .foregroundStyle(LinearGradient(colors: [.cyan, .mint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 64, height: 20)
            } else {
                ProgressView().controlSize(.small).frame(width: 64, height: 20)
            }

            ElapsedTime(seconds: coordinator.state.elapsedSeconds).font(.callout.weight(.medium))
            Button(languageLabel) { coordinator.cycleLanguagePreset() }
                .font(.caption.bold())
                .buttonStyle(.plain)
                .padding(.horizontal, 7)
                .frame(minWidth: 48, minHeight: 22)
                .background(.primary.opacity(0.12), in: Capsule())
                .help("Переключить язык")
                .disabled(coordinator.engine.availableSubLanguages.count < 2)
        }
    }

    private var languageLabel: String {
        let languages = coordinator.effectiveSessionLanguages
        return languages.count > 2 ? "×\(languages.count)" : languages.joined(separator: "·").uppercased()
    }

    @ViewBuilder private func completionRow(_ completion: DictationCoordinator.HUDCompletionState) -> some View {
        switch completion {
        case .pasted:
            Label("Вставлено", systemImage: "checkmark.circle.fill").foregroundStyle(.mint)
        case .copied:
            Label("Скопировано", systemImage: "doc.on.doc")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

private struct IndicatorBackground: ViewModifier {
    let attached: Bool

    func body(content: Content) -> some View {
        if attached {
            content
                .background(.black, in: .rect(bottomLeadingRadius: 18, bottomTrailingRadius: 18))
                .environment(\.colorScheme, .dark)
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

#Preview("Индикатор") {
    HStack {
        VoiceWave(levels: [0.1, 0.4, 0.9, 0.6, 0.3, 0.4, 0.7, 0.2])
            .frame(width: 44, height: 20).foregroundStyle(.mint)
        ElapsedTime(seconds: 83)
    }
    .padding()
    .modifier(IndicatorBackground(attached: false))
    .padding()
}
