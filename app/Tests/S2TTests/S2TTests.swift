import XCTest
import Carbon
import AVFAudio
import CoreMedia
import Foundation
import zlib
@testable import S2TCore

final class S2TTests: XCTestCase {
    func testCleanPhrases() {
        XCTAssertEqual(PhraseFormatter.clean("  ПрИвет, GitHub! 42...\nДА"), "привет github 42 да")
        XCTAssertEqual(PhraseFormatter.clean("., — !"), "")
        XCTAssertEqual(PhraseFormatter.clean("закоммить"), "закоммить")
    }

    @MainActor
    func testPausePreferences() throws {
        let name = "S2TTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.byPause)
        XCTAssertTrue(settings.cleanPhrases)
        XCTAssertEqual(settings.pauseMS, 500)
        settings.byPause = true
        settings.pauseMS = 900
        settings.cleanPhrases = false
        defaults.set("old", forKey: "s2t.vocabulary")
        defaults.set(true, forKey: "s2t.usePhraseContext")
        let saved = AppSettings(defaults: defaults)
        XCTAssertTrue(saved.byPause)
        XCTAssertEqual(saved.pauseMS, 900)
        XCTAssertFalse(saved.cleanPhrases)
        XCTAssertNil(defaults.object(forKey: "s2t.vocabulary"))
        XCTAssertNil(defaults.object(forKey: "s2t.usePhraseContext"))
    }

    @MainActor
    func testSileroPauseAndFinalFlush() async throws {
        let url = URL(fileURLWithPath: "/tmp/s2t_test_ru_tinyasr.pcm")
        guard PauseDetector.installed, FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Local Silero runtime and speech sample required")
        }
        let speech = try Data(contentsOf: url).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let detector = try PauseDetector(milliseconds: 500)
        defer { detector.cancel() }
        let silence = [Float](repeating: 0, count: 48000)
        detector.input.yield(silence)
        detector.input.yield(speech)
        detector.input.yield(silence)
        var iterator = detector.phrases.makeAsyncIterator()
        let first = try await iterator.next()
        detector.input.yield(speech)
        detector.input.finish()
        let last = try await iterator.next()
        let extra = try await iterator.next()
        XCTAssertNil(extra)
        let models = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/S2T/models")
        let asr = models.appendingPathComponent("en-ru-uk.tzf")
        guard FileManager.default.fileExists(atPath: asr.path) else { throw XCTSkip("RU + EN required") }
        let engine = TinyASREngine(logs: AppLogStore())
        try await engine.loadModel(asrURL: asr, vadURL: models.appendingPathComponent("silero_vad.onnx"),
                                   paraURL: models.appendingPathComponent("tinypar.tpar"), modelID: "en-ru-uk")
        for phrase in try [XCTUnwrap(first), XCTUnwrap(last)] {
            let result = try await engine.transcribe(phrase, languages: ["ru", "en"])
            XCTAssertFalse(PhraseFormatter.clean(result.text).isEmpty)
            XCTAssertEqual(result.language, "ru")
            XCTAssertEqual(phrase.duration, Double(speech.count) / 16000, accuracy: 0.8)
        }
    }

    @MainActor
    func testToggleShortcutAndReset() throws {
        let name = "S2TTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.toggleKeyCode, UInt32(kVK_ANSI_D))
        XCTAssertEqual(settings.toggleModifiers, UInt32(optionKey | shiftKey))
        XCTAssertEqual(settings.formattedToggleShortcut, "⌥⇧D")
        XCTAssertFalse(settings.useF5DictationKey)

        settings.toggleKeyCode = UInt32(kVK_F5)
        settings.toggleModifiers = 0
        settings.useF5DictationKey = true
        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.formattedToggleShortcut, "F5")
        XCTAssertTrue(restored.useF5DictationKey)
        restored.resetToggleShortcut()
        XCTAssertEqual(AppSettings(defaults: defaults).formattedToggleShortcut, "⌥⇧D")
        XCTAssertFalse(restored.useF5DictationKey)
    }

    @MainActor
    func testStopOnEnterSettingAndKeyFilter() throws {
        let name = "S2TTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.stopOnEnter)
        settings.stopOnEnter = false
        XCTAssertFalse(AppSettings(defaults: defaults).stopOnEnter)

        // Plain Return and KeypadEnter stop active dictation
        XCTAssertTrue(HotkeyService.shouldStopOnEnter(
            keyCode: UInt32(kVK_Return), flags: [], isAutoRepeat: false, isDictationActive: true, stopOnEnterEnabled: true
        ))
        XCTAssertTrue(HotkeyService.shouldStopOnEnter(
            keyCode: UInt32(kVK_ANSI_KeypadEnter), flags: [], isAutoRepeat: false, isDictationActive: true, stopOnEnterEnabled: true
        ))

        // Any modifier (Shift+Enter, Cmd+Enter, Option+Enter, Ctrl+Enter) must NOT stop dictation
        for mod: CGEventFlags in [.maskShift, .maskCommand, .maskAlternate, .maskControl] {
            XCTAssertFalse(HotkeyService.shouldStopOnEnter(
                keyCode: UInt32(kVK_Return), flags: mod, isAutoRepeat: false, isDictationActive: true, stopOnEnterEnabled: true
            ))
        }

        // Auto-repeat, inactive dictation, disabled setting, or other keys must NOT stop dictation
        XCTAssertFalse(HotkeyService.shouldStopOnEnter(
            keyCode: UInt32(kVK_Return), flags: [], isAutoRepeat: true, isDictationActive: true, stopOnEnterEnabled: true
        ))
        XCTAssertFalse(HotkeyService.shouldStopOnEnter(
            keyCode: UInt32(kVK_Return), flags: [], isAutoRepeat: false, isDictationActive: false, stopOnEnterEnabled: true
        ))
        XCTAssertFalse(HotkeyService.shouldStopOnEnter(
            keyCode: UInt32(kVK_Return), flags: [], isAutoRepeat: false, isDictationActive: true, stopOnEnterEnabled: false
        ))
        XCTAssertFalse(HotkeyService.shouldStopOnEnter(
            keyCode: UInt32(kVK_Space), flags: [], isAutoRepeat: false, isDictationActive: true, stopOnEnterEnabled: true
        ))
    }

    @MainActor
    func testShortcutMigrationPreservesCustomKeysAndHoldMode() throws {
        for key in [UInt32(kVK_F5), AppSettings.dictationKeyCode, UInt32(kVK_ANSI_L)] {
            let name = "S2TTests.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let custom = key == UInt32(kVK_ANSI_L)
            defaults.set(Int(key), forKey: "s2t.toggleKeyCode")
            defaults.set(custom ? Int(cmdKey) : 0, forKey: "s2t.toggleModifiers")
            defaults.set(!custom, forKey: "s2t.useF5DictationKey")
            defaults.set("pushToTalk", forKey: "s2t.triggerMode")
            defaults.set("rightOption", forKey: "s2t.pushToTalkKey")

            let settings = AppSettings(defaults: defaults)
            XCTAssertEqual(settings.formattedToggleShortcut, custom ? "⌘L" : "⌥⇧D")
            XCTAssertFalse(settings.useF5DictationKey)
            XCTAssertEqual(settings.triggerMode, .pushToTalk)
            XCTAssertEqual(settings.pushToTalkKey, .rightOption)
        }
    }

    func testAudioTapConversion() throws {
        let input = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let target = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let converter = try XCTUnwrap(AVAudioConverter(from: input, to: target))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4800))
        buffer.frameLength = 4800
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<4800 { channel[i] = sin(2 * .pi * 440 * Float(i) / 48000) }
        // The resampler buffers part of the first chunk. Check a full second of streaming audio.
        var converted: [Float] = []
        for _ in 0..<10 {
            let pcm: AVAudioPCMBuffer
            if #available(macOS 27, *) {
                pcm = AVAudioPCMBuffer(copying: AVReadOnlyAudioPCMBuffer(copying: buffer))
            } else {
                pcm = buffer
            }
            converted += try XCTUnwrap(AudioCaptureService.convert(pcm, using: converter))
        }
        XCTAssertEqual(converted.count, 16000, accuracy: 256)
        XCTAssertGreaterThan(converted.max() ?? 0, 0.9)
        let crossings = zip(converted, converted.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
        XCTAssertEqual(Double(crossings) * 16000 / Double(converted.count), 440, accuracy: 2)
    }

    func testSampleBufferExtractionFastAndFallbackPaths() throws {
        let target = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))

        func makeSampleBuffer(sampleRate: Double, samples: [Float]) throws -> CMSampleBuffer {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4,
                mChannelsPerFrame: 1,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            var formatDesc: CMAudioFormatDescription?
            XCTAssertEqual(
                CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: &asbd,
                    layoutSize: 0,
                    layout: nil,
                    magicCookieSize: 0,
                    magicCookie: nil,
                    extensions: nil,
                    formatDescriptionOut: &formatDesc
                ),
                noErr
            )
            let desc = try XCTUnwrap(formatDesc)

            let byteCount = samples.count * MemoryLayout<Float>.size
            var blockBuffer: CMBlockBuffer?
            XCTAssertEqual(
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault,
                    memoryBlock: nil,
                    blockLength: byteCount,
                    blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil,
                    offsetToData: 0,
                    dataLength: byteCount,
                    flags: 0,
                    blockBufferOut: &blockBuffer
                ),
                noErr
            )
            let block = try XCTUnwrap(blockBuffer)
            samples.withUnsafeBytes { raw in
                XCTAssertEqual(
                    CMBlockBufferReplaceDataBytes(
                        with: raw.baseAddress!,
                        blockBuffer: block,
                        offsetIntoDestination: 0,
                        dataLength: byteCount
                    ),
                    noErr
                )
            }

            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                presentationTimeStamp: .zero,
                decodeTimeStamp: .invalid
            )
            var sampleBuffer: CMSampleBuffer?
            XCTAssertEqual(
                CMSampleBufferCreate(
                    allocator: kCFAllocatorDefault,
                    dataBuffer: block,
                    dataReady: true,
                    makeDataReadyCallback: nil,
                    refcon: nil,
                    formatDescription: desc,
                    sampleCount: samples.count,
                    sampleTimingEntryCount: 1,
                    sampleTimingArray: &timing,
                    sampleSizeEntryCount: 0,
                    sampleSizeArray: nil,
                    sampleBufferOut: &sampleBuffer
                ),
                noErr
            )
            return try XCTUnwrap(sampleBuffer)
        }

        // 1. Fast path: already 16 kHz mono Float32 -> no converter created
        let directInput: [Float] = (0..<1600).map { sin(2 * .pi * 440 * Float($0) / 16000) }
        let directBuffer = try makeSampleBuffer(sampleRate: 16000, samples: directInput)
        var converter: AVAudioConverter?
        let directOut = try XCTUnwrap(
            AudioCaptureService.extractSamples(from: directBuffer, targetFormat: target, converter: &converter)
        )
        XCTAssertNil(converter)
        XCTAssertEqual(directOut.count, directInput.count)
        XCTAssertEqual(directOut[100], directInput[100], accuracy: 1e-6)

        // 2. Fallback path: 48 kHz mono Float32 -> resampled to 16 kHz via converter
        let chunk48k: [Float] = (0..<4800).map { sin(2 * .pi * 440 * Float($0) / 48000) }
        var resampled: [Float] = []
        for _ in 0..<10 {
            let sb = try makeSampleBuffer(sampleRate: 48000, samples: chunk48k)
            resampled += try XCTUnwrap(
                AudioCaptureService.extractSamples(from: sb, targetFormat: target, converter: &converter)
            )
        }
        XCTAssertNotNil(converter)
        XCTAssertEqual(resampled.count, 16000, accuracy: 256)
        XCTAssertGreaterThan(resampled.max() ?? 0, 0.9)
    }

    func testSpokenPunctuation() {
        let recognized = "Привет, запятая, как дела, вопросительный знак, всё хорошо. Точка."
        XCTAssertEqual(PhraseFormatter.format(recognized, cleanText: true), "привет, как дела? всё хорошо.")
        XCTAssertEqual(PhraseFormatter.format(recognized, cleanText: false), "Привет, как дела? всё хорошо.")
        let phrase = "  Привет, запятая. Как дела? Вопросительный знак."
        XCTAssertEqual(PhraseFormatter.format(phrase, cleanText: true), "привет, как дела?")
        XCTAssertEqual(PhraseFormatter.format(phrase, cleanText: false), "Привет, Как дела?")
        XCTAssertEqual(PhraseFormatter.format("Точка с запятой.", cleanText: true), ";")
        XCTAssertEqual(PhraseFormatter.format("Моя точка зрения.", cleanText: true), "моя точка зрения")
        XCTAssertEqual(PhraseFormatter.format("Да знак вопроса", cleanText: true), "да?")
        XCTAssertEqual(PhraseFormatter.format("  Слово. ", cleanText: false), "Слово.")
    }

    func testPhraseSpacing() {
        XCTAssertEqual(PhraseFormatter.separator(after: "", before: "начало"), "")
        XCTAssertEqual(PhraseFormatter.separator(after: "привет", before: ","), "")
        XCTAssertEqual(PhraseFormatter.separator(after: "привет,", before: "мир"), " ")
    }

    func testHistoryStoreCRUDAndExport() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("s2t-tests-\(UUID().uuidString)", isDirectory: true)
        let dbURL = tempDir.appendingPathComponent("test.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try HistoryStore(databaseURL: dbURL)

        let record1 = TranscriptRecord(
            createdAt: Date(timeIntervalSince1970: 1000),
            updatedAt: Date(timeIntervalSince1970: 1000),
            title: "Первая запись",
            text: "Проверка распознавания речи на маке.",
            language: "ru",
            durationSeconds: 4.2,
            insertionMode: "streaming"
        )
        let record2 = TranscriptRecord(
            createdAt: Date(timeIntervalSince1970: 2000),
            updatedAt: Date(timeIntervalSince1970: 2000),
            title: "English note",
            text: "Testing fast tinyasr transcription.",
            language: "en",
            durationSeconds: 3.1,
            insertionMode: "onStop"
        )

        try store.insert(record1)
        try store.insert(record2)

        let all = try store.fetchAll()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first?.id, record2.id)

        let searchRU = try store.fetchAll(query: "маке")
        XCTAssertEqual(searchRU.count, 1)
        XCTAssertEqual(searchRU.first?.id, record1.id)

        var updated = record1
        updated.text = "Обновлённый текст"
        try store.update(updated)
        let fetched = try store.fetchAll(query: "Обновлённый")
        XCTAssertEqual(fetched.count, 1)
        XCTAssertEqual(fetched.first?.text, "Обновлённый текст")

        let txt = HistoryStore.formatTXT(updated)
        XCTAssertTrue(txt.contains("Первая запись"))
        XCTAssertTrue(txt.contains("Обновлённый текст"))

        let md = HistoryStore.formatMarkdown(updated)
        XCTAssertTrue(md.contains("# Первая запись"))

        try store.delete(id: record1.id)
        XCTAssertEqual(try store.fetchAll().count, 1)
    }

    func testRecordingKeepsChunksInOrderAndExcludesLeadInFromDuration() {
        var recording = DictationRecording()
        recording.append([])
        XCTAssertTrue(recording.samples.isEmpty)
        recording.append([0.1, 0.2])
        recording.append([0.3])
        XCTAssertEqual(recording.samples.count, 3203)
        XCTAssertTrue(recording.samples.prefix(3200).allSatisfy { $0 == 0 })
        XCTAssertEqual(Array(recording.samples.suffix(3)), [0.1, 0.2, 0.3])
        XCTAssertEqual(recording.duration, 3.0 / 16000)
    }

    func testTinyASRFileWords() throws {
        let json = #"[{"text":"Привет,","start":0.1,"end":0.4},{"text":"мир!"}]"#
        let words = try JSONDecoder().decode([TinyASRWord].self, from: Data(json.utf8))
        XCTAssertEqual(TinyASRTextFormatter.joinWords(words), "Привет, мир!")

        let withJoin = TinyASRTextFormatter.joinWords([
            TinyASRWord(text: "Строка 1.", join: false),
            TinyASRWord(text: "\n\n", join: true),
            TinyASRWord(text: "Строка 2.", join: false)
        ])
        XCTAssertEqual(withJoin, "Строка 1.\n\nСтрока 2.")
    }

    @MainActor
    func testModelCatalogAndGzipImportDelete() throws {
        XCTAssertGreaterThanOrEqual(ModelCatalog.allPacks.count, 19)
        let defaultPack = ModelCatalog.pack(for: "en-ru-uk")
        XCTAssertNotNil(defaultPack)
        XCTAssertEqual(defaultPack?.shortCode, "RU · EN")
        XCTAssertTrue(defaultPack?.excludedLanguages.contains("uk") == true)
        XCTAssertEqual(AppSettings.sanitizeLanguages(["ru", "uk", "en", "UK"]), ["ru", "en"])
        XCTAssertEqual(AppSettings.keyName(for: UInt32(96)), "F5")
        XCTAssertEqual(AppSettings.keyName(for: AppSettings.dictationKeyCode), "F5")
        XCTAssertTrue(AppSettings.isFunctionKey(UInt32(96)))
        XCTAssertTrue(AppSettings.isFunctionKey(AppSettings.dictationKeyCode))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("s2t-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Create a valid gzipped dummy .tzf.gz file
        let gzFile = tempDir.appendingPathComponent("custom.tzf.gz")
        let payload = Array("TINYASR_TEST_PAYLOAD".utf8)
        let gz = gzopen(gzFile.path, "wb")
        XCTAssertNotNil(gz)
        payload.withUnsafeBytes { raw in
            _ = gzwrite(gz, raw.baseAddress, UInt32(payload.count))
        }
        gzclose(gz)

        let manager = ModelManager(modelsDirectory: tempDir, logs: AppLogStore())
        let importedID = try manager.importCustomFile(url: gzFile)
        XCTAssertEqual(importedID, "custom")
        XCTAssertTrue(manager.isInstalled("custom"))

        let unpacked = try Data(contentsOf: tempDir.appendingPathComponent("custom.tzf"))
        XCTAssertEqual(String(data: unpacked, encoding: .utf8), "TINYASR_TEST_PAYLOAD")

        try manager.deleteModel(id: "custom")
        XCTAssertFalse(manager.isInstalled("custom"))
    }

    @MainActor
    func testFileTinyASRRussianSpeechIfAvailable() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let modelsDir = home.appendingPathComponent("Library/Application Support/S2T/models", isDirectory: true)
        let asrURL = modelsDir.appendingPathComponent("en-ru-uk.tzf")
        let vadURL = modelsDir.appendingPathComponent("silero_vad.onnx")
        let paraURL = modelsDir.appendingPathComponent("tinypar.tpar")
        let pcmURL = URL(fileURLWithPath: "/tmp/s2t_test_ru_tinyasr.pcm")

        guard FileManager.default.fileExists(atPath: asrURL.path),
              FileManager.default.fileExists(atPath: vadURL.path),
              FileManager.default.fileExists(atPath: pcmURL.path) else {
            throw XCTSkip("File TinyASR test files not staged")
        }

        let engine = TinyASREngine(logs: AppLogStore())
        try await engine.loadModel(
            asrURL: asrURL,
            vadURL: vadURL,
            paraURL: FileManager.default.fileExists(atPath: paraURL.path) ? paraURL : nil,
            modelID: "en-ru-uk"
        )
        XCTAssertEqual(engine.status, .ready)
        XCTAssertTrue(engine.availableSubLanguages.contains("ru"))
        XCTAssertFalse(engine.availableSubLanguages.contains("uk"))

        let pcmData = try Data(contentsOf: pcmURL)
        let floatCount = pcmData.count / MemoryLayout<Float>.size
        let samples: [Float] = pcmData.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self).prefix(floatCount))
        }

        var quiet = DictationRecording()
        quiet.append(Array(repeating: 0, count: 32000))
        let silence = try await engine.transcribe(quiet, languages: ["ru"])
        XCTAssertTrue(silence.text.isEmpty)
        var recording = DictationRecording()
        recording.append(samples)
        let final = try await engine.transcribe(recording, languages: ["ru", "en"])
        let text = final.text.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(final.language, "ru")
        XCTAssertFalse(text.isEmpty, "Expected non-empty Russian transcription from TinyASR")
        print("TINYASR_FILE_RU_OUTPUT:", text)

        await engine.unloadModel()
        XCTAssertEqual(engine.status, .unloaded)
    }
}
