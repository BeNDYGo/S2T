import Foundation
import Carbon

public enum TriggerMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case toggle
    case pushToTalk

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .toggle: return "Нажатие (старт / стоп)"
        case .pushToTalk: return "Удержание (Push-to-Talk)"
        }
    }
}

public enum PushToTalkKey: String, CaseIterable, Codable, Identifiable, Sendable {
    case dictationF5
    case rightOption
    case rightCommand
    case fn

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dictationF5: return "F5 / Диктовка"
        case .rightOption: return "Right Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        case .fn: return "Fn / Globe (🌐)"
        }
    }

    public var keyCode: UInt16 {
        switch self {
        case .dictationF5: return UInt16(kVK_F5)
        case .rightOption: return 61
        case .rightCommand: return 54
        case .fn: return 63
        }
    }
}

public enum IndicatorPlacement: String, CaseIterable, Codable, Identifiable, Sendable {
    case notch
    case bottom
    case caret

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .notch: return "Из выреза"
        case .bottom: return "Снизу"
        case .caret: return "Возле курсора"
        }
    }
}

@MainActor
@Observable
public final class AppSettings {
    public static let dictationKeyCode: UInt32 = 176 // Apple Silicon / macOS F5 Dictation key

    public static let defaultKeyCode = UInt32(kVK_ANSI_D)
    public static let defaultModifiers = UInt32(optionKey | shiftKey)
    public static var defaultShortcut: String {
        formatShortcut(keyCode: defaultKeyCode, carbonModifiers: defaultModifiers)
    }

    private enum Keys {
        static let shortcutMigrated = "s2t.migratedOptionShiftD"
        static let toggleKeyCode = "s2t.toggleKeyCode"
        static let toggleModifiers = "s2t.toggleModifiers"
        static let useF5DictationKey = "s2t.useF5DictationKey"
        static let triggerMode = "s2t.triggerMode"
        static let pushToTalkKey = "s2t.pushToTalkKey"
        static let selectedModelID = "s2t.selectedModelID"
        static let enabledLanguages = "s2t.enabledLanguages"
        static let inputDeviceUID = "s2t.inputDeviceUID"
        static let indicatorPlacement = "s2t.indicatorPlacement"
        static let playSounds = "s2t.playSounds"
        static let stopOnEnter = "s2t.stopOnEnter"
    }

    private let defaults: UserDefaults

    public var toggleKeyCode: UInt32 {
        didSet { defaults.set(Int(toggleKeyCode), forKey: Keys.toggleKeyCode) }
    }
    public var toggleModifiers: UInt32 {
        didSet { defaults.set(Int(toggleModifiers), forKey: Keys.toggleModifiers) }
    }
    /// Intercepts physical F5 and Apple Dictation key (🎤) globally as toggle or push-to-talk.
    public var useF5DictationKey: Bool {
        didSet { defaults.set(useF5DictationKey, forKey: Keys.useF5DictationKey) }
    }
    public var triggerMode: TriggerMode {
        didSet { defaults.set(triggerMode.rawValue, forKey: Keys.triggerMode) }
    }
    public var pushToTalkKey: PushToTalkKey {
        didSet { defaults.set(pushToTalkKey.rawValue, forKey: Keys.pushToTalkKey) }
    }
    var byPause: Bool {
        didSet { defaults.set(byPause, forKey: "s2t.byPause") }
    }
    var pauseMS: Int {
        didSet { defaults.set(pauseMS, forKey: "s2t.pauseMS") }
    }
    var cleanPhrases: Bool {
        didSet { defaults.set(cleanPhrases, forKey: "s2t.cleanPhrases") }
    }
    public var selectedModelID: String {
        didSet { defaults.set(selectedModelID, forKey: Keys.selectedModelID) }
    }
    /// Ordered list of active recognition language codes (never includes excluded languages like "uk").
    public var enabledLanguages: [String] {
        didSet {
            let cleaned = Self.sanitizeLanguages(enabledLanguages)
            if cleaned != enabledLanguages {
                enabledLanguages = cleaned
                return
            }
            defaults.set(cleaned, forKey: Keys.enabledLanguages)
        }
    }
    public var inputDeviceUID: String? {
        didSet { defaults.set(inputDeviceUID, forKey: Keys.inputDeviceUID) }
    }
    public var indicatorPlacement: IndicatorPlacement {
        didSet { defaults.set(indicatorPlacement.rawValue, forKey: Keys.indicatorPlacement) }
    }
    public var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: Keys.playSounds) }
    }
    /// Stops active dictation when plain Return/Enter (without modifiers) is pressed.
    public var stopOnEnter: Bool {
        didSet { defaults.set(stopOnEnter, forKey: Keys.stopOnEnter) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.removeObject(forKey: "s2t.vocabulary")
        defaults.removeObject(forKey: "s2t.usePhraseContext")
        byPause = defaults.bool(forKey: "s2t.byPause")
        let pause = defaults.integer(forKey: "s2t.pauseMS")
        pauseMS = (300...1500).contains(pause) ? pause : 500
        cleanPhrases = defaults.object(forKey: "s2t.cleanPhrases") as? Bool ?? true
        defaults.removeObject(forKey: "s2t.recognitionModel")

        // Migrate the previous F5 default only once, so choosing F5 again sticks.
        let key = (defaults.object(forKey: Keys.toggleKeyCode) as? Int).flatMap(UInt32.init(exactly:))
        let mods = (defaults.object(forKey: Keys.toggleModifiers) as? Int).flatMap(UInt32.init(exactly:))
        let legacyF5 = (key == UInt32(kVK_F5) || key == Self.dictationKeyCode) && (mods ?? 0) == 0
        if let key, let mods, !legacyF5 || defaults.bool(forKey: Keys.shortcutMigrated) {
            self.toggleKeyCode = key
            self.toggleModifiers = mods
            self.useF5DictationKey = defaults.bool(forKey: Keys.useF5DictationKey)
        } else {
            self.toggleKeyCode = Self.defaultKeyCode
            self.toggleModifiers = Self.defaultModifiers
            self.useF5DictationKey = false
            defaults.set(Int(Self.defaultKeyCode), forKey: Keys.toggleKeyCode)
            defaults.set(Int(Self.defaultModifiers), forKey: Keys.toggleModifiers)
            defaults.set(false, forKey: Keys.useF5DictationKey)
        }
        defaults.set(true, forKey: Keys.shortcutMigrated)

        self.triggerMode = defaults.string(forKey: Keys.triggerMode)
            .flatMap(TriggerMode.init(rawValue:)) ?? .toggle

        self.pushToTalkKey = defaults.string(forKey: Keys.pushToTalkKey)
            .flatMap(PushToTalkKey.init(rawValue:)) ?? .dictationF5

        self.selectedModelID = defaults.string(forKey: Keys.selectedModelID)
            ?? ModelCatalog.defaultModelID

        let storedLangs = defaults.stringArray(forKey: Keys.enabledLanguages) ?? ["ru", "en"]
        let cleaned = Self.sanitizeLanguages(storedLangs)
        self.enabledLanguages = cleaned.isEmpty ? ["ru", "en"] : cleaned

        self.inputDeviceUID = defaults.string(forKey: Keys.inputDeviceUID)

        self.indicatorPlacement = defaults.string(forKey: Keys.indicatorPlacement)
            .flatMap(IndicatorPlacement.init(rawValue:)) ?? .notch

        if defaults.object(forKey: Keys.playSounds) != nil {
            self.playSounds = defaults.bool(forKey: Keys.playSounds)
        } else {
            self.playSounds = true
        }

        if defaults.object(forKey: Keys.stopOnEnter) != nil {
            self.stopOnEnter = defaults.bool(forKey: Keys.stopOnEnter)
        } else {
            self.stopOnEnter = true
        }
    }

    public func resetToggleShortcut() {
        useF5DictationKey = false
        toggleKeyCode = Self.defaultKeyCode
        toggleModifiers = Self.defaultModifiers
    }

    public var formattedToggleShortcut: String {
        Self.formatShortcut(keyCode: toggleKeyCode, carbonModifiers: toggleModifiers)
    }

    public var activeModelShortCode: String {
        ModelCatalog.pack(for: selectedModelID)?.shortCode ?? selectedModelID.uppercased()
    }

    public var formattedActiveLanguages: String {
        enabledLanguages.map { $0.uppercased() }.joined(separator: " + ")
    }

    public static func sanitizeLanguages(_ languages: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in languages {
            let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !code.isEmpty,
                  !ModelCatalog.globallyExcludedLanguages.contains(code),
                  !seen.contains(code) else {
                continue
            }
            seen.insert(code)
            out.append(code)
        }
        return out
    }

    public static func formatShortcut(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        var result = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        result += keyName(for: keyCode)
        return result
    }

    public static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",",
            44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
            50: "`", 51: "⌫", 53: "⎋",
            UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
            UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
            UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
            dictationKeyCode: "F5"
        ]
        return map[keyCode] ?? "#\(keyCode)"
    }

    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        let fKeys: Set<UInt32> = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
            UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
            UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
            dictationKeyCode
        ]
        return fKeys.contains(keyCode)
    }
}
