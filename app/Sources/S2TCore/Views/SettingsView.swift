import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    let coordinator: DictationCoordinator

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        Group {
            if #available(macOS 15, *) {
                TabView {
                    Tab("Диктовка", systemImage: "mic") { DictationSettings(coordinator: coordinator) }
                    Tab("Модели", systemImage: "globe") { ModelSettings(coordinator: coordinator) }
                    Tab("Диагностика", systemImage: "waveform.path.ecg") { Diagnostics(coordinator: coordinator) }
                }
            } else {
                TabView {
                    DictationSettings(coordinator: coordinator).tabItem { Label("Диктовка", systemImage: "mic") }
                    ModelSettings(coordinator: coordinator).tabItem { Label("Модели", systemImage: "globe") }
                    Diagnostics(coordinator: coordinator).tabItem { Label("Диагностика", systemImage: "waveform.path.ecg") }
                }
            }
        }
        .frame(width: 550, height: 540)
        .onAppear {
            coordinator.refreshPermissions()
            coordinator.refreshLaunchAtLoginStatus()
            coordinator.modelManager.refreshInstalledModels()
            coordinator.engine.refreshMemoryUsage()
        }
    }
}

private struct DictationSettings: View {
    let coordinator: DictationCoordinator
    @State private var inputDevices: [AudioInputDevice] = []

    var body: some View {
        @Bindable var settings = coordinator.settings
        Form {
            Section {
                Toggle("Завершать запись по Enter без отправки сообщения", isOn: $settings.stopOnEnter)
            }
            .onChange(of: settings.stopOnEnter) { coordinator.reconfigureHotkeys() }

            if !coordinator.micAuthorized || !coordinator.accessibilityTrusted {
                Section("Разрешения") {
                    if !coordinator.micAuthorized {
                        LabeledContent("Микрофон") {
                            Button("Разрешить") { Task { await coordinator.requestMicPermission() } }
                        }
                    }
                    if !coordinator.accessibilityTrusted {
                        LabeledContent("Универсальный доступ для вставки") {
                            Button("Настроить…") { coordinator.openAccessibilitySettings() }
                        }
                    }
                }
            }

            Section("Речь и ввод") {
                LabeledContent("Микрофон") {
                    Picker("Микрофон", selection: $settings.inputDeviceUID) {
                        Text("Системный").tag(String?.none)
                        ForEach(inputDevices) { device in
                            Text(device.name).tag(Optional(device.id))
                        }
                        if let uid = settings.inputDeviceUID, !inputDevices.contains(where: { $0.id == uid }) {
                            Text("Недоступен").tag(Optional(uid))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 255)
                    Button("Обновить устройства", systemImage: "arrow.clockwise") {
                        inputDevices = AudioCaptureService.listInputDevices()
                    }
                    .labelStyle(.iconOnly)
                    .help("Обновить устройства")
                }

                if coordinator.engine.availableSubLanguages.count > 1 {
                    ForEach(coordinator.engine.availableSubLanguages, id: \.self) { language in
                        Toggle(Locale(identifier: "ru").localizedString(forLanguageCode: language)?.capitalized
                               ?? language.uppercased(), isOn: coordinator.languageBinding(language))
                            .disabled(coordinator.effectiveSessionLanguages == [language])
                    }
                }
            }

            Section("Обратная связь") {
                Picker("Положение индикатора", selection: $settings.indicatorPlacement) {
                    ForEach(IndicatorPlacement.allCases) { placement in
                        Text(placement.displayName).tag(placement)
                    }
                }
                Toggle("Звуки начала и конца записи", isOn: $settings.playSounds)
            }

            Section("Система") {
                Toggle(
                    "Запускать при входе в систему",
                    isOn: Binding(
                        get: { coordinator.launchAtLogin },
                        set: { coordinator.setLaunchAtLogin($0) }
                    )
                )
                if coordinator.launchAtLoginRequiresApproval {
                    LabeledContent("Требуется подтверждение в macOS") {
                        Button("Открыть настройки…") { coordinator.openLoginItemsSettings() }
                    }
                }
                if let error = coordinator.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .toggleStyle(.switch)
        .formStyle(.grouped)
        .onAppear { inputDevices = AudioCaptureService.listInputDevices() }
    }
}

private struct ModelSettings: View {
    let coordinator: DictationCoordinator
    @State private var modelSearch = ""
    @State private var telegramImportNotice: String?
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Поиск языка…", text: $modelSearch)
                    .textFieldStyle(.roundedBorder)
                Menu("Импорт", systemImage: "square.and.arrow.down") {
                    Button("Из файла .tzf или .tzf.gz…") { importing = true }
                    Button("Из Telegram") { importTelegram() }
                }
                .fixedSize()
            }
            let manager = coordinator.modelManager
            HStack {
                Button("Проверить обновления") {
                    Task { await manager.checkUpdates() }
                }
                .disabled(manager.checking || !manager.downloadingProgress.isEmpty)
                if manager.checking {
                    ProgressView().controlSize(.small)
                } else if let date = manager.index.checked {
                    Text("Проверено \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("Автоматически раз в неделю").font(.caption).foregroundStyle(.secondary)
            }
            if let notice = telegramImportNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let err = importError ?? coordinator.modelManager.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            List {
                ForEach(customInstalledModels) { custom in
                    ModelPackRow(
                        shortCode: custom.shortCode,
                        title: custom.displayName,
                        subtitle: "Пользовательский файл .tzf",
                        sizeMB: custom.sizeMB,
                        isInstalled: true,
                        isActive: coordinator.settings.selectedModelID == custom.id,
                        progress: nil,
                        downloadedBytes: nil,
                        onSelect: { Task { await coordinator.selectAndLoadModel(id: custom.id) } },
                        onDownload: {},
                        onCancel: {},
                        onDelete: { Task { await coordinator.deleteModel(id: custom.id) } }
                    )
                }

                ForEach(filteredCatalogPacks) { pack in
                    let item = manager.installedModels.first { $0.id == pack.id }
                    let installed = item != nil
                    let active = coordinator.settings.selectedModelID == pack.id && installed
                    ModelPackRow(
                        shortCode: pack.shortCode,
                        title: pack.displayName,
                        subtitle: pack.languagesDescription,
                        sizeMB: pack.sizeMB,
                        isInstalled: installed,
                        isActive: active,
                        progress: coordinator.modelManager.downloadingProgress[pack.id],
                        downloadedBytes: coordinator.modelManager.downloadingBytes[pack.id],
                        onSelect: { Task { await coordinator.selectAndLoadModel(id: pack.id) } },
                        onDownload: { coordinator.downloadAndActivatePack(pack) },
                        onCancel: { coordinator.modelManager.cancelDownload(pack.id) },
                        onDelete: { Task { await coordinator.deleteModel(id: pack.id) } }
                    )
                    if let item, !manager.isDownloading(pack.id) {
                        HStack {
                            if let date = item.release?.date {
                                Text("Версия от \(date.formatted(date: .abbreviated, time: .omitted))")
                            } else if let date = item.modified {
                                Text("Локальный файл от \(date.formatted(date: .abbreviated, time: .omitted))")
                            }
                            Spacer()
                            if let latest = manager.index.releases[pack.id] {
                                if latest.sha256 == item.release?.sha256 {
                                    Text("Актуальная версия").foregroundStyle(.secondary)
                                } else {
                                    Button("Обновить до \(latest.date.formatted(date: .abbreviated, time: .omitted))") {
                                        coordinator.updatePack(pack)
                                    }
                                }
                            }
                            if item.hasBackup {
                                Button("Вернуть предыдущую") {
                                    Task { await coordinator.rollbackPack(pack.id) }
                                }
                            }
                        }
                        .font(.caption).controlSize(.small).buttonStyle(.bordered)
                        .disabled(coordinator.state.isActive || manager.checking)
                    }
                }
            }
            .listStyle(.inset)
            .overlay {
                if filteredCatalogPacks.isEmpty && customInstalledModels.isEmpty {
                    ContentUnavailableView.search(text: modelSearch)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(22)
        .fileImporter(isPresented: $importing, allowedContentTypes: [
            UTType(filenameExtension: "tzf") ?? .data, .gzip
        ]) { result in
            do {
                let id = try coordinator.modelManager.importCustomFile(url: result.get())
                importError = nil
                Task { await coordinator.selectAndLoadModel(id: id) }
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func importTelegram() {
        let count = coordinator.modelManager.importFromTelegramCache()
        telegramImportNotice = count > 0 ? "Импортировано: \(count)" : "Модели в кэше Telegram не найдены"
        Task {
            if count > 0 { await coordinator.loadSelectedModelIfInstalled() }
            try? await Task.sleep(for: .seconds(3))
            telegramImportNotice = nil
        }
    }

    private var filteredCatalogPacks: [TinyASRModelPack] {
        let q = modelSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ModelCatalog.allPacks }
        return ModelCatalog.allPacks.filter { pack in
            pack.id.localizedCaseInsensitiveContains(q)
                || pack.displayName.localizedCaseInsensitiveContains(q)
                || pack.languagesDescription.localizedCaseInsensitiveContains(q)
                || pack.shortCode.localizedCaseInsensitiveContains(q)
        }
    }

    private var customInstalledModels: [InstalledTinyASRModel] {
        coordinator.modelManager.installedModels.filter { $0.pack == nil && (modelSearch.isEmpty || $0.displayName.localizedCaseInsensitiveContains(modelSearch)) }
    }

}

private struct Diagnostics: View {
    let coordinator: DictationCoordinator
    @State private var copiedLogs = false

    var body: some View {
        VStack(spacing: 14) {
            GroupBox {
                VStack(spacing: 12) {
                    HStack {
                        Label("TinyASR", systemImage: "cpu")
                        Spacer()
                        Text("\(coordinator.engine.status.displayText) · \(Int(coordinator.engine.rssMB)) МБ")
                            .foregroundStyle(.secondary)
                        if coordinator.engine.status == .ready {
                            Button("Выгрузить") { Task { await coordinator.engine.unloadModel() } }
                                .disabled(coordinator.state.isActive)
                        } else {
                            Button("Загрузить") { Task { await coordinator.loadSelectedModelIfInstalled() } }
                                .disabled(coordinator.engine.status == .loading)
                        }
                    }
                    Divider()
                    HStack {
                        Label("Универсальный доступ", systemImage: "accessibility")
                        Spacer()
                        if coordinator.accessibilityTrusted {
                            Label("Разрешено", systemImage: "checkmark.circle").foregroundStyle(.green)
                        } else {
                            Button("Исправить") { coordinator.repairAccessibilityPermission() }
                        }
                        Button("Перезапустить") { coordinator.relaunchApp() }
                    }
                }
                .controlSize(.small)
                .padding(8)
            }

            HStack {
                Text("Журнал (\(coordinator.logs.lines.count))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if copiedLogs {
                    Text("Скопировано")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Button("Копировать") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(coordinator.logs.formattedText, forType: .string)
                    copiedLogs = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedLogs = false
                    }
                }
                .controlSize(.small)
                .disabled(coordinator.logs.lines.isEmpty)

                Button("Очистить") {
                    coordinator.logs.clear()
                }
                .controlSize(.small)
                .disabled(coordinator.logs.lines.isEmpty)
            }

            SelectableLogTextView(lines: coordinator.logs.lines)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxHeight: .infinity)
        }
        .padding(22)
    }

}

private struct ModelPackRow: View {
    let shortCode: String
    let title: String
    let subtitle: String
    let sizeMB: Double
    let isInstalled: Bool
    let isActive: Bool
    let progress: Double?
    let downloadedBytes: (received: Int64, total: Int64)?
    let onSelect: () -> Void
    let onDownload: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        if isActive {
                            Text("Активна")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                    Text("\(subtitle) · \(String(format: "%.1f", sizeMB)) МБ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if progress != nil {
                    Button("Отмена", action: onCancel)
                        .controlSize(.small)
                } else if isInstalled {
                    if !isActive {
                        Button("Выбрать", action: onSelect)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    Button(role: .destructive, action: onDelete) {
                        Label("Удалить модель", systemImage: "trash").labelStyle(.iconOnly)
                    }
                    .controlSize(.small)
                } else {
                    Button("Скачать", systemImage: "arrow.down.circle", action: onDownload)
                        .controlSize(.small)
                }
            }

            if let progress {
                ModelDownloadProgressBar(
                    downloadedMB: downloadedBytes.map { Double($0.received) / (1024 * 1024) },
                    totalMB: downloadedBytes.map { Double($0.total) / (1024 * 1024) },
                    progress: progress,
                    modelName: shortCode
                )
            }
        }
        .padding(.vertical, 3)
    }
}
