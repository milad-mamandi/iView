import AppKit
import SwiftUI
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    private(set) var windows: WindowManager!
    private var overlay: OverlayPanel!
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        windows = WindowManager(state: state)
        state.windows = windows

        overlay = OverlayPanel(rootView: OverlayView().environment(state))
        overlay.alphaValue = state.settings.overlayOpacity
        overlay.orderFrontRegardless()
        windows.overlay = overlay

        setUpStatusItem()
        state.registerHotkeys()
        observeOverlayState()
        state.didLaunch()

        if Snapshot.directory != nil {
            Snapshot.run(state: state, windows: windows, overlay: overlay)
            return
        }
        if !UserDefaults.standard.bool(forKey: "didOnboard") {
            UserDefaults.standard.set(true, forKey: "didOnboard")
            windows.showSettings(.providers) // keys come first
        }
    }

    /// Keeps the panel in sync with hide / click-through / opacity changes from hotkeys or settings.
    private func observeOverlayState() {
        withObservationTracking {
            _ = state.overlayHidden
            _ = state.clickThrough
            _ = state.settings.overlayOpacity
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.applyOverlayState()
                self.observeOverlayState()
            }
        }
    }

    private func applyOverlayState() {
        overlay.clickThrough = state.clickThrough
        overlay.alphaValue = state.settings.overlayOpacity
        if state.overlayHidden { overlay.orderOut(nil) } else { overlay.orderFrontRegardless() }
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "iView")
        let menu = NSMenu()
        menu.addItem(item("Show / Hide Overlay", #selector(toggleOverlay), "h"))
        menu.addItem(item("Start / Stop Session", #selector(toggleSession), ""))
        menu.addItem(.separator())
        menu.addItem(item("Profiles & Prep…", #selector(openProfiles), "p"))
        menu.addItem(item("Mock Interview…", #selector(openMock), "m"))
        menu.addItem(item("Session History…", #selector(openHistory), "y"))
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit iView", #selector(quit), "q"))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func toggleOverlay() { state.overlayHidden.toggle() }
    @objc private func toggleSession() { state.toggleSession() }
    @objc private func openProfiles() { windows.showProfiles() }
    @objc private func openHistory() { windows.showHistory() }
    @objc private func openMock() { windows.showMock() }
    @objc private func openSettings() { windows.showSettings() }
    @objc private func quit() {
        state.stopSession()
        NSApp.terminate(nil)
    }
}

/// Creates and reuses the app's regular windows.
@MainActor
final class WindowManager {
    let state: AppState
    weak var overlay: OverlayPanel?
    private(set) var settingsWindow: AppWindow?
    private(set) var profilesWindow: AppWindow?
    private(set) var historyWindow: AppWindow?
    private(set) var mockWindow: AppWindow?

    init(state: AppState) { self.state = state }

    /// Opens Settings, optionally at a given section.
    func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { state.settingsPane = pane }
        if settingsWindow == nil {
            settingsWindow = AppWindow(title: "iView Settings", size: NSSize(width: 820, height: 600),
                                       rootView: SettingsView().environment(state))
        }
        present(settingsWindow!)
    }

    func showProfiles() {
        if profilesWindow == nil {
            profilesWindow = AppWindow(title: "Profiles & Prep", size: NSSize(width: 980, height: 700),
                                       rootView: ProfilesRootView().environment(state))
        }
        present(profilesWindow!)
    }

    func showHistory() {
        if historyWindow == nil {
            historyWindow = AppWindow(title: "Session History", size: NSSize(width: 980, height: 680),
                                      rootView: HistoryRootView().environment(state))
        }
        present(historyWindow!)
    }

    func showMock() {
        if mockWindow == nil {
            mockWindow = AppWindow(title: "Mock Interview", size: NSSize(width: 460, height: 420),
                                   rootView: MockSetupView().environment(state))
        }
        present(mockWindow!)
    }

    func closeMock() { mockWindow?.close() }

    private func present(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}
