import Foundation
import AppKit
import ServiceManagement

@MainActor
@Observable
public final class DictationCoordinator {
    public let settings: AppSettings
    public let state: DictationState
    public let logs: AppLogStore
    public let modelManager: ModelManager
    public let engine: TinyASREngine
    public let historyStore: HistoryStore
    public let hotkeys: HotkeyService

    public private(set) var records: [TranscriptRecord] = []
    public var searchQuery: String = "" {
        didSet { reloadRecords() }
    }
    public var selectedRecordID: UUID?

    public var micAuthorized: Bool = false
    public var accessibilityTrusted: Bool = false
    public private(set) var launchAtLogin: Bool = false
    public private(set) var launchAtLoginRequiresApproval: Bool = false
    public private(set) var launchAtLoginError: String?
    public var hudToastMessage: String?
    public var hudCompletionState: HUDCompletionState?

    public enum HUDCompletionState: Equatable, Sendable {
        case pasted
        case copied
        case failed(String)
    }

    private(set) var installingComponents = false
    private(set) var installationError: String?

    var needsComponents: Bool {
        settings.byPause && !PauseDetector.installed
    }

    private var detector: PauseDetector?
    private var phraseTask: Task<Void, Never>?
    private var clipboardOnly = false
    private var stopDestination: pid_t?

    func installComponents() {
        guard !installingComponents else { return }
        installingComponents = true
        installationError = nil
        Task {
            defer { installingComponents = false }
            do {
                if try await !PauseDetector.install() {
                    installationError = "Не удалось установить компоненты. Проверьте интернет и наличие uv."
                }
            } catch {
                installationError = error.localizedDescription
            }
        }
    }

    private let audioCapture = AudioCaptureService()
    private let textInserter = TextInsertionService()

    private var sessionID = UUID()
    private var timerTask: Task<Void, Never>?
    private var permissionMonitorTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var sessionStartDate: Date?
    private var hudController: FloatingHUDPanelController?
    private var workspaceObserver: NSObjectProtocol?
    private var axDistributedObserver: NSObjectProtocol?

    public init(
        settings: AppSettings = AppSettings(),
        state: DictationState = DictationState(),
        historyStore: HistoryStore? = nil,
        modelsDirectory: URL? = nil
    ) {
        self.settings = settings
        self.state = state
        let logStore = AppLogStore()
        self.logs = logStore
        self.modelManager = ModelManager(modelsDirectory: modelsDirectory, logs: logStore)
        self.engine = TinyASREngine(logs: logStore)
        self.hotkeys = HotkeyService()

        if let historyStore {
            self.historyStore = historyStore
        } else {
            do {
                self.historyStore = try HistoryStore()
            } catch {
                let fallbackURL = FileManager.default.temporaryDirectory.appendingPathComponent("s2t-fallback.sqlite")
                self.historyStore = try! HistoryStore(databaseURL: fallbackURL)
            }
        }

        refreshPermissions()
        refreshLaunchAtLoginStatus()
        reloadRecords()
    }

    public func setHUDController(_ controller: FloatingHUDPanelController) {
        self.hudController = controller
    }

    private var updateMonitor: Task<Void, Never>?

    public func startAppServices() {
        updateMonitor?.cancel()
        updateMonitor = Task { [modelManager] in
            while !Task.isCancelled {
                if modelManager.index.due { await modelManager.checkUpdates() }
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
        installSystemObservers()
        refreshPermissions()
        reconfigureHotkeys()
        startPermissionMonitorIfNeeded()
        Task {
            await loadSelectedModelIfInstalled()
        }
    }

    public func shutdown() {
        updateMonitor?.cancel()
        permissionMonitorTask?.cancel()
        permissionMonitorTask = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        if let axDistributedObserver {
            DistributedNotificationCenter.default().removeObserver(axDistributedObserver)
            self.axDistributedObserver = nil
        }
        hotkeys.teardown()
        cancelDictation()
        Task {
            await engine.unloadModel()
        }
    }

    // MARK: - Models & Languages

    public var effectiveSessionLanguages: [String] {
        let available = engine.availableSubLanguages
        guard !available.isEmpty else {
            return settings.enabledLanguages.isEmpty ? ["ru", "en"] : settings.enabledLanguages
        }
        let filtered = settings.enabledLanguages.filter { code in
            available.contains(where: { $0.caseInsensitiveCompare(code) == .orderedSame })
        }
        return filtered.isEmpty ? available : filtered
    }

    public var activeLanguagesShortLabel: String {
        effectiveSessionLanguages.map { $0.uppercased() }.joined(separator: " + ")
    }

    public func setEnabledLanguages(_ languages: [String]) {
        let cleaned = AppSettings.sanitizeLanguages(languages)
        guard !cleaned.isEmpty else { return }
        settings.enabledLanguages = cleaned
    }

    public func toggleLanguage(_ code: String) {
        let normalized = code.lowercased()
        guard !ModelCatalog.globallyExcludedLanguages.contains(normalized) else { return }
        var current = effectiveSessionLanguages
        if let idx = current.firstIndex(of: normalized) {
            guard current.count > 1 else { return } // Keep at least one language active
            current.remove(at: idx)
        } else {
            current.append(normalized)
        }
        // Keep Russian first when present
        if let ruIdx = current.firstIndex(of: "ru"), ruIdx != 0 {
            current.remove(at: ruIdx)
            current.insert("ru", at: 0)
        }
        settings.enabledLanguages = current
    }

    public func cycleLanguagePreset() {
        let available = engine.availableSubLanguages
        guard available.count > 1 else { return }
        let current = effectiveSessionLanguages
        if available.contains("ru") && available.contains("en") {
            if current.count >= 2 {
                setEnabledLanguages(["ru"])
            } else if current == ["ru"] {
                setEnabledLanguages(["en"])
            } else {
                setEnabledLanguages(["ru", "en"])
            }
        } else {
            if current.count > 1 {
                setEnabledLanguages([available[0]])
            } else if let first = current.first, let idx = available.firstIndex(of: first), idx + 1 < available.count {
                setEnabledLanguages([available[idx + 1]])
            } else {
                setEnabledLanguages(available)
            }
        }
    }

    public func loadSelectedModelIfInstalled() async {
        modelManager.refreshInstalledModels()
        if !modelManager.isInstalled(settings.selectedModelID),
           let firstInstalled = modelManager.installedModels.first {
            settings.selectedModelID = firstInstalled.id
        }

        guard let asrURL = modelManager.modelURL(for: settings.selectedModelID) else {
            logs.log("Нет скачанных языковых пакетов. Откройте «Настройки → Модели».", level: .warning)
            return
        }

        await loadModel(id: settings.selectedModelID, asrURL: asrURL)
    }

    public func selectAndLoadModel(id: String) async {
        settings.selectedModelID = id
        guard let asrURL = modelManager.modelURL(for: id) else { return }
        await loadModel(id: id, asrURL: asrURL)
    }

    public func downloadAndActivatePack(_ pack: TinyASRModelPack) {
        modelManager.downloadPack(pack) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.selectAndLoadModel(id: pack.id)
            }
        }
    }

    private var pendingReload: String?

    func updatePack(_ pack: TinyASRModelPack) {
        modelManager.downloadPack(pack) { [weak self] in
            guard let self, self.settings.selectedModelID == pack.id else { return }
            if self.state.isActive {
                self.pendingReload = pack.id
            } else {
                Task { await self.loadSelectedModelIfInstalled() }
            }
        }
    }

    func rollbackPack(_ id: String) async {
        if modelManager.rollback(id), settings.selectedModelID == id {
            await loadSelectedModelIfInstalled()
        }
    }

    public func deleteModel(id: String) async {
        if engine.loadedModelID == id {
            await engine.unloadModel()
        }
        try? modelManager.deleteModel(id: id)
        if settings.selectedModelID == id {
            if let another = modelManager.installedModels.first {
                await selectAndLoadModel(id: another.id)
            }
        }
    }

    private func loadModel(id: String, asrURL: URL) async {
        do {
            let aux = try await modelManager.ensureAuxiliaryFiles()
            try await engine.loadModel(
                asrURL: asrURL,
                vadURL: aux.vadURL,
                paraURL: aux.paraURL,
                modelID: id
            )
            // Keep stored languages aligned with newly loaded pack
            let valid = settings.enabledLanguages.filter { engine.availableSubLanguages.contains($0) }
            if valid.isEmpty, !engine.availableSubLanguages.isEmpty {
                settings.enabledLanguages = engine.availableSubLanguages
            }
        } catch {
            logs.log("Ошибка загрузки модели \(id): \(error.localizedDescription)", level: .error)
        }
    }

    // MARK: - Hotkeys & Permissions

    public func reconfigureHotkeys() {
        hotkeys.configure(
            toggleKeyCode: settings.toggleKeyCode,
            toggleModifiers: settings.toggleModifiers,
            useF5DictationKey: settings.useF5DictationKey,
            stopOnEnter: settings.stopOnEnter,
            triggerMode: settings.triggerMode,
            pushToTalkKey: settings.pushToTalkKey,
            isDictationActive: { [weak self] in
                self?.state.isActive ?? false
            },
            onToggle: { [weak self] in
                Task { @MainActor in
                    await self?.toggleDictation(target: .externalApp)
                }
            },
            onPushStart: { [weak self] in
                Task { @MainActor in
                    guard let self, !self.state.isActive else { return }
                    await self.startDictation(target: .externalApp)
                }
            },
            onPushStop: { [weak self] in
                Task { @MainActor in
                    guard let self, self.state.phase == .recording || self.state.phase == .preparing else { return }
                    await self.stopDictation()
                }
            },
            onCancel: { [weak self] in
                self?.cancelDictation()
            },
            onEnterStop: { [weak self] in
                Task { @MainActor in await self?.stopDictation() }
            }
        )
    }

    public func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = (status == .enabled)
        launchAtLoginRequiresApproval = (status == .requiresApproval)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
                logs.log("Автозапуск при входе в систему включён", source: "System")
            } else {
                try SMAppService.mainApp.unregister()
                logs.log("Автозапуск при входе в систему отключён", source: "System")
            }
        } catch {
            launchAtLoginError = error.localizedDescription
            logs.log("Не удалось изменить автозапуск: \(error.localizedDescription)", level: .error, source: "System")
        }
        refreshLaunchAtLoginStatus()
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func refreshPermissions() {
        let wasAXTrusted = accessibilityTrusted
        micAuthorized = AudioCaptureService.permissionStatus().isAuthorized
        accessibilityTrusted = TextInsertionService.isAccessibilityTrusted(prompt: false)

        if !wasAXTrusted && accessibilityTrusted {
            logs.log("Доступ Accessibility получен — автовставка включена", source: "Permissions")
            reconfigureHotkeys()
            permissionMonitorTask?.cancel()
            permissionMonitorTask = nil
        } else if !accessibilityTrusted {
            startPermissionMonitorIfNeeded()
        }
    }

    public func requestMicPermission() async {
        if AudioCaptureService.permissionStatus() == .denied,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
            return
        }
        micAuthorized = await AudioCaptureService.requestPermission()
    }

    public func requestAccessibilityPermission() {
        accessibilityTrusted = TextInsertionService.isAccessibilityTrusted(prompt: true)
        startPermissionMonitorIfNeeded()
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionMonitorIfNeeded()
    }

    /// Resets stale macOS TCC Accessibility entry for this bundle ID (fixes ad-hoc rebuild mismatch)
    /// and immediately prompts macOS for fresh Accessibility approval.
    public func repairAccessibilityPermission() {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.github.bendygo.S2T"
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleID]
            try? process.run()
            process.waitUntilExit()
            await MainActor.run {
                self.logs.log("Сброшена старая запись Accessibility (tccutil reset)", source: "Permissions")
                self.requestAccessibilityPermission()
                self.openAccessibilitySettings()
            }
        }
    }

    public func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                self.shutdown()
                NSApp.terminate(nil)
            }
        }
    }

    public func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private func installSystemObservers() {
        if workspaceObserver == nil {
            workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshPermissions() }
            }
        }

        if axDistributedObserver == nil {
            axDistributedObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.accessibility.api"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    self?.refreshPermissions()
                }
            }
        }
    }

    private func startPermissionMonitorIfNeeded() {
        guard !accessibilityTrusted, permissionMonitorTask == nil else { return }
        permissionMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard let self else { return }
                let trusted = TextInsertionService.isAccessibilityTrusted(prompt: false)
                if trusted {
                    self.refreshPermissions()
                    return
                }
            }
        }
    }

    // MARK: - Dictation Lifecycle

    public func toggleDictation(target: DictationTarget = .externalApp) async {
        if state.phase == .recording || state.phase == .preparing {
            await stopDictation()
        } else if state.phase == .idle || state.phase == .error {
            await startDictation(target: target)
        }
    }

    public func startDictation(target: DictationTarget = .externalApp) async {
        guard !state.isActive else { return }
        let id = UUID()
        sessionID = id
        state.reset()
        state.target = target
        state.phase = .preparing

        toastDismissTask?.cancel()
        toastDismissTask = nil
        hudToastMessage = nil
        hudCompletionState = nil

        refreshPermissions()
        if !micAuthorized {
            let granted = await AudioCaptureService.requestPermission()
            guard sessionID == id else { return }
            micAuthorized = granted
            if !granted {
                state.phase = .error
                state.errorMessage = "Нет доступа к микрофону"
                if target == .externalApp {
                    showCompletion(.failed("Нет доступа к микрофону"), duration: 2.4)
                }
                return
            }
        }

        guard sessionID == id else { return }
        if target == .externalApp {
            playCueSound(.start)
            hudController?.show()
        }

        do {
            if needsComponents {
                throw NSError(domain: "S2T.VAD", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Установите компоненты в меню S2T"])
            }
            if engine.status != .ready || pendingReload == settings.selectedModelID {
                pendingReload = nil
                await loadSelectedModelIfInstalled()
            }
            guard sessionID == id else { return }
            guard engine.status == .ready else {
                state.phase = .error
                state.errorMessage = "Модель RU + EN не скачана"
                if target == .externalApp {
                    showCompletion(.failed("Скачайте модель RU + EN"), duration: 2.6)
                }
                return
            }

            if settings.byPause {
                detector = try PauseDetector(milliseconds: settings.pauseMS)
            }
            try audioCapture.startCapture(
                deviceUID: settings.inputDeviceUID,
                phraseInput: detector?.input,
                onLevel: { [weak self] level in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionID == id, self.state.phase == .recording else { return }
                        self.state.pushAudioLevel(level)
                    }
                }
            )

            sessionStartDate = Date()
            state.phase = .recording
            startDurationTimer()
            if let detector {
                clipboardOnly = target == .externalApp && !TextInsertionService.isAccessibilityTrusted()
                phraseTask = Task { await consumePhrases(detector.phrases, id: id) }
            }
        } catch {
            cancelPhrases()
            audioCapture.stopCapture()
            state.phase = .error
            state.errorMessage = error.localizedDescription
            logs.log("Ошибка диктовки: \(error.localizedDescription)", level: .error)
            if target == .externalApp {
                showCompletion(.failed("Не удалось распознать речь"), duration: 2.4)
            }
        }
    }

    private func cancelPhrases() {
        phraseTask?.cancel()
        phraseTask = nil
        detector?.cancel()
        detector = nil
    }

    private func transcribe(_ recording: DictationRecording) async throws -> Transcription {
        return try await engine.transcribe(recording, languages: effectiveSessionLanguages)
    }

    private func consumePhrases(_ phrases: AsyncThrowingStream<DictationRecording, Error>, id: UUID) async {
        do {
            for try await phrase in phrases {
                guard sessionID == id, !Task.isCancelled else { return }
                let result = try await transcribe(phrase)
                guard sessionID == id, !Task.isCancelled else { return }
                let text = PhraseFormatter.format(result.text, cleanText: settings.cleanPhrases)
                guard !text.isEmpty else { continue }
                let separator = PhraseFormatter.separator(after: state.phraseText, before: text)
                let previous = String(state.phraseText.suffix(32))
                state.phraseText += separator + text
                guard state.target == .externalApp, !clipboardOnly else { continue }
                if state.phase == .finalizing && (stopDestination == nil ||
                    NSWorkspace.shared.frontmostApplication?.processIdentifier != stopDestination) {
                    clipboardOnly = true
                    continue
                }
                // Only separate consecutive phrases within this dictation.
                let prefix = separator.isEmpty ? nil : TextInsertionService.focusedTextPrefixBeforeCaret()
                let continues = prefix?.hasSuffix(previous) ?? true
                clipboardOnly = !textInserter.insertText((continues ? separator : "") + text)
                // Let the target consume Cmd+V before a queued phrase replaces the pasteboard.
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            guard sessionID == id, !Task.isCancelled else { return }
            cancelDictation()
            state.phase = .error
            state.errorMessage = error.localizedDescription
            logs.log(error.localizedDescription, level: .error)
            if state.target == .externalApp { showCompletion(.failed("Ошибка диктовки"), duration: 2.4) }
        }
    }

    public func stopDictation() async {
        if state.phase == .preparing {
            cancelDictation()
            return
        }
        guard state.phase == .recording else { return }
        let id = sessionID
        state.phase = .finalizing
        timerTask?.cancel()
        timerTask = nil
        stopDestination = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let recording = audioCapture.stopCapture()
        let byPause = detector != nil
        let duration = byPause ? Date().timeIntervalSince(sessionStartDate ?? Date()) : recording.duration
        state.elapsedSeconds = duration
        let wasExternal = state.target == .externalApp
        let result: Transcription
        do {
            if let detector {
                detector.input.finish()
                await phraseTask?.value
                guard sessionID == id else { return }
                self.detector = nil
                phraseTask = nil
                result = Transcription(text: state.phraseText, language: nil)
            } else {
                result = try await transcribe(recording)
            }
        } catch {
            guard sessionID == id else { return }
            state.phase = .error
            state.errorMessage = error.localizedDescription
            logs.log("Ошибка распознавания: \(error.localizedDescription)", level: .error)
            if wasExternal { showCompletion(.failed("Ошибка распознавания"), duration: 2.4) }
            return
        }
        guard sessionID == id else { return }
        let finalText = byPause ? result.text : PhraseFormatter.format(result.text, cleanText: false)
        var fellBackToClipboard = false
        if wasExternal && !finalText.isEmpty {
            let lostTarget = stopDestination == nil ||
                stopDestination != NSWorkspace.shared.frontmostApplication?.processIdentifier ||
                !TextInsertionService.isAccessibilityTrusted()
            if byPause ? clipboardOnly : lostTarget {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(finalText, forType: .string)
                fellBackToClipboard = true
            } else if !byPause {
                fellBackToClipboard = !textInserter.insertText(finalText)
            }
        }

        if !finalText.isEmpty {
            let langLabel = result.language ?? activeLanguagesShortLabel
            let record = TranscriptRecord(
                createdAt: sessionStartDate ?? Date(),
                updatedAt: Date(),
                title: TranscriptRecord.makeTitle(from: finalText),
                text: finalText,
                language: langLabel,
                durationSeconds: duration,
                insertionMode: byPause ? "byPause" : "onStop"
            )
            try? historyStore.insert(record)
            reloadRecords()
            selectedRecordID = record.id
            state.activeRecordID = record.id
        }

        state.reset()
        if wasExternal {
            if finalText.isEmpty {
                hudController?.hide()
            } else if fellBackToClipboard {
                refreshPermissions()
                playCueSound(.done)
                showCompletion(.copied, duration: 1.5)
            } else {
                playCueSound(.done)
                showCompletion(.pasted, duration: 0.75)
            }
        } else {
            hudController?.hide()
        }
    }

    public func cancelDictation() {
        timerTask?.cancel()
        timerTask = nil
        sessionID = UUID()
        cancelPhrases()
        engine.cancelTranscription()
        audioCapture.stopCapture()
        hudToastMessage = nil
        hudCompletionState = nil
        hudController?.hide()
        state.reset()
    }

    private func showCompletion(_ completion: HUDCompletionState, duration: TimeInterval) {
        hudCompletionState = completion
        if case .failed(let msg) = completion {
            hudToastMessage = msg
        } else {
            hudToastMessage = nil
        }
        hudController?.show()
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(duration * 1000)))
            guard !Task.isCancelled, let self else { return }
            self.hudCompletionState = nil
            self.hudToastMessage = nil
            if !self.state.isActive {
                self.hudController?.hide()
            }
        }
    }

    private enum CueSound {
        case start
        case done
    }

    private func playCueSound(_ cue: CueSound) {
        guard settings.playSounds else { return }
        let soundName: NSSound.Name = cue == .start ? "Tink" : "Pop"
        if let sound = NSSound(named: soundName) {
            sound.volume = 0.22
            sound.play()
        }
    }

    // MARK: - History & Windows

    public func reloadRecords() {
        records = (try? historyStore.fetchAll(query: searchQuery)) ?? []
        if selectedRecordID == nil {
            selectedRecordID = records.first?.id
        }
    }

    public func updateRecord(_ record: TranscriptRecord) {
        try? historyStore.update(record)
        reloadRecords()
    }

    public func deleteRecord(id: UUID) {
        try? historyStore.delete(id: id)
        if selectedRecordID == id {
            selectedRecordID = nil
        }
        reloadRecords()
    }

    private func startDurationTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let start = self.sessionStartDate else { return }
                self.state.elapsedSeconds = Date().timeIntervalSince(start)
            }
        }
    }
}
