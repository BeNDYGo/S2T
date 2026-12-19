import Foundation
import AppKit
import ApplicationServices
import Carbon

// MARK: - Text Insertion Service

@MainActor
public final class TextInsertionService {
    private var savedPasteboardItems: [[(NSPasteboard.PasteboardType, Data)]]?
    private var restoreTask: Task<Void, Never>?
    private var expectedChangeCount: Int = 0

    public init() {}

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    /// Inserts text directly at the currently focused caret via Cmd+V,
    /// preserving the user's clipboard across burst insertions.
    /// Returns `true` if posted via Accessibility, or `false` if Accessibility is missing (text stays on clipboard).
    @discardableResult
    public func insertText(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }

        let pasteboard = NSPasteboard.general

        guard Self.isAccessibilityTrusted(prompt: false) else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return false
        }

        if savedPasteboardItems == nil {
            savedPasteboardItems = snapshotPasteboard(pasteboard)
        }
        restoreTask?.cancel()

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        expectedChangeCount = pasteboard.changeCount

        postPasteCommand()

        let expected = expectedChangeCount
        restoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            if pasteboard.changeCount == expected, let saved = self.savedPasteboardItems {
                self.restorePasteboard(pasteboard, items: saved)
            }
            self.savedPasteboardItems = nil
            self.restoreTask = nil
        }

        return true
    }

    /// Reads up to `maxChars` UTF-16 code units immediately before the focused text caret via Accessibility.
    /// Purely read-only; returns `nil` if the target app does not expose AX text range/value.
    public static func focusedTextPrefixBeforeCaret(maxChars: Int = 32) -> String? {
        guard isAccessibilityTrusted(prompt: false), maxChars > 0 else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedObj
        ) == .success, let focusedObj else {
            return nil
        }
        let focusedElement = focusedObj as! AXUIElement

        var rangeObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeObj
        ) == .success, let rangeObj else {
            return nil
        }

        var selectedRange = CFRange(location: 0, length: 0)
        guard AXValueGetType(rangeObj as! AXValue) == .cfRange,
              AXValueGetValue(rangeObj as! AXValue, .cfRange, &selectedRange),
              selectedRange.location >= 0 else {
            return nil
        }

        if selectedRange.location == 0 {
            return ""
        }

        let start = max(0, selectedRange.location - maxChars)
        let length = selectedRange.location - start
        var queryRange = CFRange(location: start, length: length)

        // 1. Fast path: ask AX directly for the small slice before the caret (avoids copying large documents).
        if let axRange = AXValueCreate(.cfRange, &queryRange) {
            var sliceObj: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                focusedElement,
                kAXStringForRangeParameterizedAttribute as CFString,
                axRange,
                &sliceObj
            ) == .success, let slice = sliceObj as? String {
                return slice
            }
        }

        // 2. Fallback: read AXValue and slice by UTF-16 range for apps that don't implement StringForRange.
        var valueObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            focusedElement,
            kAXValueAttribute as CFString,
            &valueObj
        ) == .success, let fullText = valueObj as? String {
            let nsText = fullText as NSString
            if selectedRange.location <= nsText.length {
                return nsText.substring(with: NSRange(location: start, length: length))
            }
        }

        return nil
    }

    /// Queries the focused text caret bounding rect in AppKit global screen coordinates (bottom-left origin),
    /// purely read-only for positioning the floating HUD indicator.
    public static func focusedTextCaretRect() -> CGRect? {
        guard isAccessibilityTrusted(prompt: false) else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedObj
        ) == .success, let focusedObj else {
            return nil
        }
        let focusedElement = focusedObj as! AXUIElement

        var rangeObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeObj
        ) == .success, let rangeObj else {
            return nil
        }

        var boundsObj: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            focusedElement,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeObj,
            &boundsObj
        ) == .success, let boundsObj else {
            return nil
        }

        var quartzRect = CGRect.zero
        guard AXValueGetType(boundsObj as! AXValue) == .cgRect,
              AXValueGetValue(boundsObj as! AXValue, .cgRect, &quartzRect),
              quartzRect.width.isFinite,
              quartzRect.height.isFinite,
              !(quartzRect.origin == .zero && quartzRect.size == .zero) else {
            return nil
        }

        guard let primaryScreen = NSScreen.screens.first else { return nil }
        let primaryHeight = primaryScreen.frame.height
        let appKitY = primaryHeight - quartzRect.origin.y - quartzRect.height
        return CGRect(x: quartzRect.origin.x, y: appKitY, width: max(quartzRect.width, 2), height: max(quartzRect.height, 14))
    }

    private func postPasteCommand() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        keyDown?.flags = .maskCommand
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
    }

    private func restorePasteboard(
        _ pasteboard: NSPasteboard,
        items: [[(NSPasteboard.PasteboardType, Data)]]
    ) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
