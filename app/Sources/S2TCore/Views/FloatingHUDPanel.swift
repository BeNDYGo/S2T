import AppKit
import SwiftUI

private final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class FloatingHUDPanelController {
    private var panel: NonActivatingHUDPanel?
    private let coordinator: DictationCoordinator

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public func show() {
        let screen = resolveTargetScreen()
        let placement = coordinator.settings.indicatorPlacement
        let notchMetrics = Self.notchMetrics(for: screen)
        let attachedToNotch = (placement == .notch && notchMetrics != nil)

        if panel == nil {
            createPanel(attachedToNotch: attachedToNotch, metrics: notchMetrics)
        } else if let hosting = panel?.contentView as? NSHostingView<FloatingHUDView> {
            hosting.rootView = FloatingHUDView(
                coordinator: coordinator,
                attachedToNotch: attachedToNotch,
                notchTopInset: notchMetrics?.height ?? 0,
                minNotchWidth: notchMetrics?.width ?? 186
            )
        }

        guard let panel else { return }
        resizeAndPosition(panel, screen: screen, placement: placement, notchMetrics: notchMetrics)

        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    public func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
                panel?.alphaValue = 1
            }
        })
    }

    private func createPanel(attachedToNotch: Bool, metrics: NotchMetrics?) {
        let contentView = FloatingHUDView(
            coordinator: coordinator,
            attachedToNotch: attachedToNotch,
            notchTopInset: metrics?.height ?? 0,
            minNotchWidth: metrics?.width ?? 186
        )
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.sizingOptions = [.intrinsicContentSize]

        let hudPanel = NonActivatingHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 204, height: 38),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.level = .screenSaver
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = true
        hudPanel.isMovableByWindowBackground = !attachedToNotch
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hudPanel.contentView = hostingView
        self.panel = hudPanel
    }

    private func resizeAndPosition(
        _ panel: NSPanel,
        screen: NSScreen?,
        placement: IndicatorPlacement,
        notchMetrics: NotchMetrics?
    ) {
        panel.layoutIfNeeded()
        if let contentView = panel.contentView {
            let fitting = contentView.fittingSize
            let width = max(fitting.width, placement == .notch ? (notchMetrics?.width ?? 0) + 24 : 164)
            let height = max(fitting.height, 36)
            panel.setContentSize(NSSize(width: width, height: height))
        }

        let size = panel.frame.size
        guard let screen else { return }
        let frame = screen.frame
        let visible = screen.visibleFrame

        switch placement {
        case .notch:
            panel.isMovableByWindowBackground = (notchMetrics == nil)
            if notchMetrics != nil {
                // Flush against the top of the screen, extending seamlessly from the MacBook notch
                let x = frame.midX - size.width / 2
                let y = frame.maxY - size.height
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            } else {
                // External display without notch: sleek pill centered right below menu bar
                let x = visible.midX - size.width / 2
                let y = visible.maxY - size.height - 8
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            }

        case .bottom:
            panel.isMovableByWindowBackground = true
            let x = visible.midX - size.width / 2
            let y = visible.minY + 24
            panel.setFrameOrigin(NSPoint(x: x, y: y))

        case .caret:
            panel.isMovableByWindowBackground = true
            if let caretRect = TextInsertionService.focusedTextCaretRect(),
               let caretScreen = screenContaining(point: caretRect.origin) {
                let vis = caretScreen.visibleFrame
                var x = caretRect.midX - size.width / 2
                var y = caretRect.maxY + 10
                if y + size.height > vis.maxY - 8 {
                    y = caretRect.minY - size.height - 10
                }
                x = min(max(x, vis.minX + 12), vis.maxX - size.width - 12)
                y = min(max(y, vis.minY + 12), vis.maxY - size.height - 12)
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            } else {
                let x = visible.midX - size.width / 2
                let y = visible.minY + 24
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
    }

    private func resolveTargetScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func screenContaining(point: CGPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private struct NotchMetrics {
        let width: CGFloat
        let height: CGFloat
    }

    private static func notchMetrics(for screen: NSScreen?) -> NotchMetrics? {
        guard let screen else { return nil }
        let topInset = screen.safeAreaInsets.top
        guard topInset > 0 else { return nil }

        let notchWidth: CGFloat
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let computed = screen.frame.width - left.width - right.width
            notchWidth = computed > 60 ? computed : 186
        } else {
            notchWidth = 186
        }
        return NotchMetrics(width: notchWidth, height: topInset)
    }
}
