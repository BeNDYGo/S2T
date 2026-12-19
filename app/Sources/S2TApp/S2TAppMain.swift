import SwiftUI
import AppKit
import Darwin
import S2TCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = DictationCoordinator()
    private var hudController: FloatingHUDPanelController?
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let hud = FloatingHUDPanelController(coordinator: coordinator)
        self.hudController = hud
        coordinator.setHUDController(hud)
        coordinator.startAppServices()
        installSignalHandlers()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSource.setEventHandler { [weak self] in
            self?.coordinator.shutdown()
            NSApp.terminate(nil)
        }
        termSource.resume()
        self.sigTermSource = termSource

        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intSource.setEventHandler { [weak self] in
            self?.coordinator.shutdown()
            NSApp.terminate(nil)
        }
        intSource.resume()
        self.sigIntSource = intSource
    }
}

@main
struct S2TApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(coordinator: appDelegate.coordinator)
        } label: {
            Image(systemName: appDelegate.coordinator.state.isActive ? "waveform.circle.fill" : "waveform")
        }
        .menuBarExtraStyle(.window)

        Window("Стенограммы", id: "transcripts") {
            TranscriptWindowView(coordinator: appDelegate.coordinator)
        }
        .defaultSize(width: 900, height: 600)
        .keyboardShortcut("1", modifiers: .command)

        Settings {
            SettingsView(coordinator: appDelegate.coordinator)
        }
        .windowResizability(.contentSize)
    }
}
