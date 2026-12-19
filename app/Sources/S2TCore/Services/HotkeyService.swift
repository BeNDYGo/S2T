import Foundation
import AppKit
import Carbon

@MainActor
@Observable
public final class HotkeyService {
    public private(set) var isEventTapActive: Bool = false

    public private(set) var shortcutUnavailable = false

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private var onToggleHandler: (@MainActor () -> Void)?
    private var onPushStartHandler: (@MainActor () -> Void)?
    private var onPushStopHandler: (@MainActor () -> Void)?
    private var onCancelHandler: (@MainActor () -> Void)?
    private var onEnterStopHandler: (@MainActor () -> Void)?
    private var isDictationActiveProvider: (@MainActor () -> Bool)?

    private var useF5DictationKey = false
    private var stopOnEnter = true
    private var triggerMode: TriggerMode = .toggle
    private var pushToTalkKey: PushToTalkKey = .dictationF5
    private var isPushToTalkPressed = false

    private static weak var sharedInstance: HotkeyService?

    public init() {
        HotkeyService.sharedInstance = self
    }

    public func configure(
        toggleKeyCode: UInt32,
        toggleModifiers: UInt32,
        useF5DictationKey: Bool,
        stopOnEnter: Bool = true,
        triggerMode: TriggerMode,
        pushToTalkKey: PushToTalkKey,
        isDictationActive: @escaping @MainActor () -> Bool,
        onToggle: @escaping @MainActor () -> Void,
        onPushStart: @escaping @MainActor () -> Void,
        onPushStop: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void,
        onEnterStop: @escaping @MainActor () -> Void = {}
    ) {
        self.useF5DictationKey = useF5DictationKey
        self.stopOnEnter = stopOnEnter
        self.triggerMode = triggerMode
        self.pushToTalkKey = pushToTalkKey
        self.isDictationActiveProvider = isDictationActive
        self.onToggleHandler = onToggle
        self.onPushStartHandler = onPushStart
        self.onPushStopHandler = onPushStop
        self.onCancelHandler = onCancel
        self.onEnterStopHandler = onEnterStop
        self.isPushToTalkPressed = false

        installEventTap()

        // Avoid double-firing if F5 is already intercepted by the active CGEventTap
        let f5HandledByTap = isEventTapActive
            && useF5DictationKey
            && toggleModifiers == 0
            && (toggleKeyCode == UInt32(kVK_F5) || toggleKeyCode == AppSettings.dictationKeyCode)

        shortcutUnavailable = false
        if f5HandledByTap {
            unregisterToggleHotKey()
        } else {
            registerToggleHotKey(keyCode: toggleKeyCode, modifiers: toggleModifiers)
            shortcutUnavailable = hotKeyRef == nil || eventHandlerRef == nil
        }

        let needModifierMonitors = triggerMode == .pushToTalk && pushToTalkKey != .dictationF5
        installPushToTalkMonitors(enabled: needModifierMonitors)
    }

    public func teardown() {
        removeEventTap()
        unregisterToggleHotKey()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        installPushToTalkMonitors(enabled: false)
    }

    // MARK: - CGEventTap (F5 / Apple Dictation Key + Escape Cancel)

    private func installEventTap() {
        removeEventTap()

        guard AXIsProcessTrusted() else {
            isEventTapActive = false
            return
        }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated {
                    if let tap = HotkeyService.sharedInstance?.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                }
                return Unmanaged.passUnretained(event)
            }

            guard type == .keyDown || type == .keyUp else {
                return Unmanaged.passUnretained(event)
            }

            let consumed = MainActor.assumeIsolated {
                HotkeyService.sharedInstance?.handleTapKeyEvent(type: type, event: event) ?? false
            }
            return consumed ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: nil
        ) else {
            isEventTapActive = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isEventTapActive = true
    }

    private func removeEventTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isEventTapActive = false
    }

    private func handleTapKeyEvent(type: CGEventType, event: CGEvent) -> Bool {
        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let flags = event.flags
        let disallowedMods: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let hasDisallowedMods = !flags.intersection(disallowedMods).isEmpty

        // Escape cancels active dictation cleanly
        if keyCode == UInt32(kVK_Escape), !hasDisallowedMods, isDictationActiveProvider?() == true {
            if type == .keyDown && !isAutoRepeat {
                onCancelHandler?()
            }
            return true
        }

        // Consume Enter so the target cannot submit before transcription finishes.
        if type == .keyDown,
           Self.shouldStopOnEnter(
               keyCode: keyCode,
               flags: flags,
               isAutoRepeat: isAutoRepeat,
               isDictationActive: isDictationActiveProvider?() == true,
               stopOnEnterEnabled: stopOnEnter
           ) {
            onEnterStopHandler?()
            return true
        }

        let isF5OrDictationKey = (keyCode == UInt32(kVK_F5) || keyCode == AppSettings.dictationKeyCode)
        guard isF5OrDictationKey, !hasDisallowedMods else {
            return false
        }

        // Push-to-talk on F5 / Dictation key
        if triggerMode == .pushToTalk && pushToTalkKey == .dictationF5 {
            if type == .keyDown {
                if !isAutoRepeat && !isPushToTalkPressed {
                    isPushToTalkPressed = true
                    onPushStartHandler?()
                }
                return true
            } else if type == .keyUp {
                if isPushToTalkPressed {
                    isPushToTalkPressed = false
                    onPushStopHandler?()
                }
                return true
            }
        }

        // Toggle on F5 / Dictation key
        if useF5DictationKey {
            if type == .keyDown {
                if !isAutoRepeat {
                    onToggleHandler?()
                }
                return true
            } else if type == .keyUp {
                return true
            }
        }

        return false
    }

    // MARK: - Carbon Global HotKey (Fallback & Custom Shortcuts)

    private func registerToggleHotKey(keyCode: UInt32, modifiers: UInt32) {
        unregisterToggleHotKey()

        if eventHandlerRef == nil {
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            var handlerRef: EventHandlerRef?
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, _ -> OSStatus in
                    var hotKeyID = EventHotKeyID()
                    let err = GetEventParameter(
                        event,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hotKeyID
                    )
                    if err == noErr && hotKeyID.id == 1 {
                        Task { @MainActor in
                            HotkeyService.sharedInstance?.handleTogglePressed()
                        }
                    }
                    return noErr
                },
                1,
                &eventType,
                nil,
                &handlerRef
            )
            if status == noErr {
                self.eventHandlerRef = handlerRef
            }
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x53325431), id: 1) // 'S2T1'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            self.hotKeyRef = ref
        }
    }

    private func unregisterToggleHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    // MARK: - Modifier Push-to-Talk Monitors

    private func installPushToTalkMonitors(enabled: Bool) {
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }

        guard enabled else { return }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(keyCode: keyCode, modifierFlags: flags)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(keyCode: keyCode, modifierFlags: flags)
            }
            return event
        }
    }

    private func handleTogglePressed() {
        onToggleHandler?()
    }

    private func handleFlagsChanged(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        guard triggerMode == .pushToTalk else { return }
        guard keyCode == pushToTalkKey.keyCode else { return }

        let isDown: Bool
        switch pushToTalkKey {
        case .dictationF5:
            return
        case .rightOption:
            isDown = modifierFlags.contains(.option)
        case .rightCommand:
            isDown = modifierFlags.contains(.command)
        case .fn:
            isDown = modifierFlags.contains(.function)
        }

        if isDown && !isPushToTalkPressed {
            isPushToTalkPressed = true
            onPushStartHandler?()
        } else if !isDown && isPushToTalkPressed {
            isPushToTalkPressed = false
            onPushStopHandler?()
        }
    }

    public nonisolated static func shouldStopOnEnter(
        keyCode: UInt32,
        flags: CGEventFlags,
        isAutoRepeat: Bool,
        isDictationActive: Bool,
        stopOnEnterEnabled: Bool
    ) -> Bool {
        guard stopOnEnterEnabled, isDictationActive, !isAutoRepeat else { return false }
        guard keyCode == UInt32(kVK_Return) || keyCode == UInt32(kVK_ANSI_KeypadEnter) else { return false }
        let disallowedMods: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        return flags.intersection(disallowedMods).isEmpty
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}
