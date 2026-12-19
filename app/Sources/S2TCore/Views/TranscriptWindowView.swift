import SwiftUI
import UniformTypeIdentifiers

public struct TranscriptWindowView: View {
    @Bindable public var coordinator: DictationCoordinator

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    private var isLive: Bool {
        coordinator.state.isActive && coordinator.state.target == .transcriptWindow
    }

    public var body: some View {
        NavigationSplitView {
            List(coordinator.records, selection: $coordinator.selectedRecordID) { record in
                VStack(alignment: .leading, spacing: 5) {
                    Text(record.title.isEmpty ? "Без заголовка" : record.title)
                        .font(.headline).lineLimit(2)
                    HStack {
                        Text(record.createdAt, format: .dateTime.day().month().hour().minute())
                        Spacer()
                        Image(systemName: "waveform")
                        ElapsedTime(seconds: record.durationSeconds)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 5)
                .tag(record.id)
            }
            .listStyle(.sidebar)
            .searchable(text: $coordinator.searchQuery, prompt: "Поиск по тексту")
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 360)
        } detail: {
            if isLive {
                liveDetail
            } else if let record = coordinator.records.first(where: { $0.id == coordinator.selectedRecordID }) {
                TranscriptEditor(draft: record, coordinator: coordinator)
                    .id(record.id)
            } else if coordinator.records.isEmpty && !coordinator.searchQuery.isEmpty {
                ContentUnavailableView.search(text: coordinator.searchQuery)
            } else {
                VStack(spacing: 14) {
                    VoiceWave().foregroundStyle(VoiceStyle.gradient).frame(width: 112, height: 50)
                    Text(coordinator.records.isEmpty ? "Первая стенограмма" : "Выберите стенограмму")
                        .font(.title2.bold())
                    Text("Для диктовки в любом приложении нажмите \(coordinator.settings.formattedToggleShortcut).")
                        .foregroundStyle(.secondary)
                    Button("Новая запись", systemImage: "mic.fill", action: startRecording)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(coordinator.state.isActive)
                }
                .multilineTextAlignment(.center)
                .padding()
            }
        }
        .toolbar {
            if !isLive {
                ToolbarItem(placement: .primaryAction) {
                    Button("Новая запись", systemImage: "mic.fill", action: startRecording)
                        .disabled(coordinator.state.isActive)
                        .help("Новая запись")
                }
            }
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    private func startRecording() {
        Task { await coordinator.startDictation(target: .transcriptWindow) }
    }

    private var liveDetail: some View {
        let state = coordinator.state
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                StatusDot(color: .red, size: 9)
                ElapsedTime(seconds: state.elapsedSeconds).font(.title2.bold())
                Text(coordinator.activeLanguagesShortLabel).foregroundStyle(.secondary)
                Spacer()
                VoiceWave(levels: state.levelHistory)
                    .foregroundStyle(VoiceStyle.gradient)
                    .frame(width: 96, height: 32)
            }
            Divider()
            ScrollView {
                if !state.phraseText.isEmpty {
                    Text(state.phraseText).textSelection(.enabled)
                } else {
                    Text(state.phase == .finalizing ? "Распознаём речь…" :
                         coordinator.settings.byPause ? "Текст появится после паузы." : "Текст появится после остановки записи.")
                        .foregroundStyle(.secondary)
                }
            }
            .defaultScrollAnchor(.bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            HStack {
                Spacer()
                Button("Отменить") { coordinator.cancelDictation() }
                Button("Остановить и сохранить", systemImage: "stop.fill") {
                    Task { await coordinator.stopDictation() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(state.phase == .finalizing)
            }
        }
        .padding(28)
    }
}

private struct WordCount: View {
    let text: String

    var body: some View {
        Text("Слов: \(text.split(whereSeparator: \.isWhitespace).count)")
            .font(.callout).foregroundStyle(.secondary)
    }
}

private struct TranscriptEditor: View {
    @State var draft: TranscriptRecord
    let coordinator: DictationCoordinator
    @State private var copied = false
    @State private var confirmDelete = false
    @State private var exporting = false
    @State private var markdown = false
    @State private var exportError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("Заголовок", text: $draft.title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.title.bold())
                .lineLimit(1...3)
            HStack(spacing: 12) {
                Image(systemName: "waveform").foregroundStyle(VoiceStyle.gradient)
                ElapsedTime(seconds: draft.durationSeconds)
                Text(draft.createdAt, format: .dateTime.day().month().year().hour().minute())
                Text(draft.language.uppercased())
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            Divider()
            TextEditor(text: $draft.text)
                .font(.title3)
                .lineSpacing(6)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, -5)
            Divider()
            HStack(spacing: 12) {
                WordCount(text: draft.text)
                Spacer()
                Button("Удалить", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .labelStyle(.iconOnly)
                    .help("Удалить стенограмму")
                    .confirmationDialog("Удалить стенограмму?", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("Удалить", role: .destructive) { coordinator.deleteRecord(id: draft.id) }
                    }
                Menu("Экспорт", systemImage: "square.and.arrow.up") {
                    Button("Текст (.txt)") { markdown = false; exporting = true }
                    Button("Markdown (.md)") { markdown = true; exporting = true }
                }
                .fixedSize()
                Button(copied ? "Скопировано" : "Копировать", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(draft.text, forType: .string)
                }
                .buttonStyle(.borderedProminent)
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
        }
        .padding(28)
        .onChange(of: draft) { _, record in coordinator.updateRecord(record) }
        .fileExporter(isPresented: $exporting,
                      document: TranscriptFile(text: markdown ? HistoryStore.formatMarkdown(draft) : HistoryStore.formatTXT(draft)),
                      contentType: markdown ? TranscriptFile.markdown : .plainText,
                      defaultFilename: filename) { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .alert("Не удалось сохранить файл", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) {} message: { Text(exportError ?? "") }
    }

    private var filename: String {
        let cleaned = draft.title.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? "Стенограмма" : cleaned) + (markdown ? ".md" : ".txt")
    }
}

private struct TranscriptFile: FileDocument {
    static let markdown = UTType(filenameExtension: "md") ?? .plainText
    static var readableContentTypes: [UTType] { [.plainText, markdown] }
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        text = String(decoding: data, as: UTF8.self)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
