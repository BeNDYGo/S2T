import SwiftUI

public struct MenuBarView: View {
    let coordinator: DictationCoordinator
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var inputDevices: [AudioInputDevice] = []

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("S2T")
                    .font(.system(.headline, design: .rounded, weight: .bold))
                Spacer()
                StatusDot(color: status.color)
                Text(status.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 5)

            modeControls.disabled(coordinator.state.isActive)
            if coordinator.installingComponents && coordinator.needsComponents {
                ProgressView("Установка компонентов…").controlSize(.small)
            } else if coordinator.needsComponents {
                Button("Установить детектор речи") {
                    coordinator.installComponents()
                }
                .buttonStyle(.borderedProminent)
                if let error = coordinator.installationError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            } else {
                modelDownloadButton
            }
            if let error = coordinator.state.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if coordinator.modelManager.hasUpdates {
                Text("Доступны обновления в «Настройки → Модели»")
                    .font(.caption).foregroundStyle(.secondary)
            }
            downloadProgress
            permissionActions

            if !coordinator.modelManager.installedModels.isEmpty {
                quickSettings
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
            }

            Divider()
            VStack(spacing: 1) {
                MenuAction("Стенограммы", icon: "clock.arrow.circlepath", shortcut: "⌘1") {
                    NSApp.activate()
                    openWindow(id: "transcripts")
                }
                .keyboardShortcut("1")
                MenuAction("Настройки…", icon: "gearshape", shortcut: "⌘,") {
                    NSApp.activate()
                    openSettings()
                }
                .keyboardShortcut(",")
                MenuAction("Выйти из S2T", icon: "power", shortcut: "⌘Q") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
        }
        .padding(12)
        .frame(width: 312)
        .onAppear {
            coordinator.refreshPermissions()
            coordinator.modelManager.refreshInstalledModels()
            inputDevices = AudioCaptureService.listInputDevices()
        }
    }

    private var modeControls: some View {
        @Bindable var settings = coordinator.settings
        return VStack(spacing: 8) {
            Picker("Режим", selection: $settings.byPause) {
                Text("После остановки").tag(false)
                Text("По паузам").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            if settings.byPause {
                HStack {
                    Text("Пауза")
                    Slider(value: Binding(get: { Double(settings.pauseMS) },
                                          set: { settings.pauseMS = Int($0.rounded()) }),
                           in: 300...1500, step: 100)
                    Text("\(settings.pauseMS) мс").monospacedDigit()
                }
                Toggle("Чистый текст", isOn: $settings.cleanPhrases)
                    .toggleStyle(.switch).controlSize(.small)
            }
        }.padding(.horizontal, 5)
    }

    private var status: (title: String, color: Color) {
        switch coordinator.state.phase {
        case .preparing: return ("Запуск…", .orange)
        case .recording: return ("Идёт запись", .red)
        case .finalizing: return ("Распознавание…", .orange)
        case .idle, .error: break
        }
        if !coordinator.micAuthorized { return ("Нужен микрофон", .orange) }
        if !coordinator.accessibilityTrusted { return ("Без автовставки", .orange) }
        if coordinator.needsComponents { return ("Нужна установка", .orange) }
        let engine = coordinator.engine.status
        return (engine.displayText, engine == .ready ? .green : engine == .error ? .red : .secondary)
    }

    @ViewBuilder private var modelDownloadButton: some View {
        if coordinator.modelManager.installedModels.isEmpty, !coordinator.state.isActive,
           let pack = ModelCatalog.pack(for: ModelCatalog.defaultModelID) {
            let loading = coordinator.modelManager.isDownloading(pack.id)
            Button {
                coordinator.downloadAndActivatePack(pack)
            } label: {
                Label(loading ? "Загрузка модели…" : "Скачать RU + EN · 33 МБ", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(loading)
        }
    }

    @ViewBuilder private var downloadProgress: some View {
        let manager = coordinator.modelManager
        ForEach(manager.downloadingProgress.keys.sorted(), id: \.self) { id in
            let bytes = manager.downloadingBytes[id]
            ModelDownloadProgressBar(
                downloadedMB: bytes.map { Double($0.received) / (1024 * 1024) },
                totalMB: bytes.map { Double($0.total) / (1024 * 1024) },
                progress: manager.downloadingProgress[id], modelName: id
            )
        }
        if let error = manager.lastError {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder private var permissionActions: some View {
        if !coordinator.micAuthorized {
            MenuAction("Разрешить микрофон", icon: "mic.slash") {
                Task { await coordinator.requestMicPermission() }
            }
        }
        if !coordinator.accessibilityTrusted {
            MenuAction("Настроить универсальный доступ", icon: "accessibility") {
                coordinator.openAccessibilitySettings()
            }
        }
    }

    private var quickSettings: some View {
        VStack(spacing: 11) {
            let available = coordinator.engine.availableSubLanguages
            if Set(available) == ["ru", "en"] {
                HStack {
                    Text("Язык")
                    Spacer()
                    Picker("Язык", selection: Binding(
                        get: { coordinator.effectiveSessionLanguages.count > 1 ? "both" : coordinator.effectiveSessionLanguages.first ?? "both" },
                        set: { coordinator.setEnabledLanguages($0 == "both" ? ["ru", "en"] : [$0]) }
                    )) {
                        Text("RU + EN").tag("both")
                        Text("RU").tag("ru")
                        Text("EN").tag("en")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 180)
                }
            } else if available.count > 1 {
                LabeledContent("Языки") {
                    Menu(coordinator.activeLanguagesShortLabel) {
                        ForEach(available, id: \.self) { language in
                            Toggle(language.uppercased(), isOn: coordinator.languageBinding(language))
                        }
                    }
                    .frame(maxWidth: 180)
                }
            }
            HStack {
                Text("Микрофон")
                Spacer()
                Picker("Микрофон", selection: Binding(
                    get: { coordinator.settings.inputDeviceUID },
                    set: { coordinator.settings.inputDeviceUID = $0 }
                )) {
                    Text("Системный").tag(String?.none)
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(Optional(device.id))
                    }
                    if let uid = coordinator.settings.inputDeviceUID,
                       !inputDevices.contains(where: { $0.id == uid }) {
                        Text("Недоступен").tag(Optional(uid))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 180)
                .disabled(coordinator.state.isActive)
            }
        }
    }
}

extension DictationCoordinator {
    func languageBinding(_ code: String) -> Binding<Bool> {
        Binding(get: { self.effectiveSessionLanguages.contains(code) }, set: { enabled in
            if self.effectiveSessionLanguages.contains(code) != enabled { self.toggleLanguage(code) }
        })
    }
}

private struct MenuAction: View {
    let title: String
    let icon: String
    let shortcut: String?
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, icon: String, shortcut: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                Text(title)
                Spacer()
                if let shortcut {
                    Text(shortcut).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .frame(minHeight: 29)
            .background(.primary.opacity(hovered ? 0.08 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
