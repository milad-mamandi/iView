import AppKit
import SwiftUI
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
    private(set) var windows: WindowManager!
    private var overlay: OverlayPanel!
    private var statusItem: NSStatusItem!
    private var clickThroughMenuItem: NSMenuItem!
    private var focusModeMenuItem: NSMenuItem!
    private var lastAppliedOverlayHidden: Bool?

    func applicationDidFinishLaunching(_ notification: Notification) {
        windows = WindowManager(state: state)
        state.windows = windows

        overlay = OverlayPanel(rootView: OverlayView().environment(state))
        overlay.onAdjustFontSize = { [weak self] delta in self?.state.adjustScriptFontSize(delta: delta) }
        overlay.orderFrontRegardless()
        lastAppliedOverlayHidden = state.overlayHidden
        windows.overlay = overlay

        setUpStatusItem()
        setUpMainMenu()
        observeWindowStealth()
        state.registerHotkeys()
        observeOverlayState()
        state.didLaunch()

        if Snapshot.directory != nil {
            Snapshot.run(state: state, windows: windows, overlay: overlay, statusMenu: statusItem.menu!)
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
            _ = state.focusMode
            _ = state.stealthChecking
            _ = state.isRunning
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
        clickThroughMenuItem?.state = state.clickThrough ? .on : .off
        focusModeMenuItem?.state = state.focusMode ? .on : .off
        if !state.stealthChecking {
            let shouldShow = !state.overlayHidden
            if state.overlayHidden != lastAppliedOverlayHidden || overlay.isVisible != shouldShow {
                lastAppliedOverlayHidden = state.overlayHidden
                if state.overlayHidden { overlay.orderOut(nil) } else { overlay.orderFrontRegardless() }
            }
        }
        windows.refreshDockPresence()
    }

    private func observeWindowStealth() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { applyStealth(window) }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.windows.forEach(applyStealth) }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.windows.forEach(applyStealth) }
        }
    }

    /// A menu-bar app shows no menu bar of its own, but text fields still find Cut, Copy, Paste,
    /// Undo and Select All through the main menu's key equivalents; without it ⌘V does nothing.
    /// It also gives the open windows a real menu bar while iView is in the Dock.
    private func setUpMainMenu() {
        let main = NSMenu()

        let appMenu = NSMenu(title: "iView")
        appMenu.addItem(item("About iView", #selector(openAbout), ""))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(openSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit iView", #selector(quit), "q"))
        main.addItem(submenu(appMenu))

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "v")
            .keyEquivalentModifierMask = [.command, .option, .shift]
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit))

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(.separator())
        window.addItem(item("Profiles & Prep", #selector(openProfiles), ""))
        window.addItem(item("Session History", #selector(openHistory), ""))
        main.addItem(submenu(window))
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "iView")
        let menu = NSMenu()
        menu.addItem(item("Show / Hide Overlay", #selector(toggleOverlay), "h"))
        clickThroughMenuItem = item("Click-Through Overlay", #selector(toggleClickThrough), "")
        clickThroughMenuItem.state = state.clickThrough ? .on : .off
        menu.addItem(clickThroughMenuItem)
        focusModeMenuItem = item("Focus Mode", #selector(toggleFocusMode), "")
        focusModeMenuItem.state = state.focusMode ? .on : .off
        menu.addItem(focusModeMenuItem)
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

    @objc private func openAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
        NSApp.windows.forEach(applyStealth)
    }
    @objc private func toggleOverlay() { state.overlayHidden.toggle() }
    @objc private func toggleClickThrough() {
        state.clickThrough.toggle()
        state.show(.info, state.clickThrough ? "Click-through on: the overlay ignores the mouse" : "Click-through off")
    }
    @objc private func toggleFocusMode() { state.focusMode.toggle() }
    @objc private func toggleSession() { state.toggleSession() }
    @objc private func openProfiles() { windows.showProfiles() }
    @objc private func openHistory() { windows.showHistory() }
    @objc private func openMock() { windows.showMock() }
    @objc private func openSettings() { windows.showSettings() }
    @objc private func quit() {
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NotificationCenter.default.post(name: .iViewFlushPendingSaves, object: nil)
        if state.isRunning || state.stopping {
            state.stopSession()
            Task { @MainActor in
                let deadline = ContinuousClock.now + .seconds(3)
                while state.stopping && ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                UsageLog.shared?.flush()
                Log.flush()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        UsageLog.shared?.flush()
        Log.flush()
        return .terminateNow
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

    /// While a regular window is open, iView shows in the Dock and ⌘-Tab like any app, so a window
    /// left behind another app (a half-filled new profile, say) is easy to get back to. With none
    /// open it's a menu-bar app again. During an interview it stays out of both, so a shared screen
    /// never shows it.
    func refreshDockPresence(closing: NSWindow? = nil, opening: NSWindow? = nil) {
        let open = opening != nil || [settingsWindow, profilesWindow, historyWindow, mockWindow]
            .contains { $0 != nil && $0 !== closing && $0!.isVisible }
        let policy: NSApplication.ActivationPolicy = open && !state.isRunning ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }

    /// Creates a window once and keeps the Dock presence in step with it closing.
    private func make(_ title: String, _ size: NSSize, minSize: NSSize? = nil, _ root: some View) -> AppWindow {
        let window = AppWindow(title: title, size: size, rootView: root)
        if let minSize { window.minSize = minSize }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
            [weak self, weak window] _ in
            MainActor.assumeIsolated { self?.refreshDockPresence(closing: window) }
        }
        return window
    }

    /// Opens Settings, optionally at a given section.
    func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { state.settingsPane = pane }
        if settingsWindow == nil {
            settingsWindow = make("iView Settings", NSSize(width: 820, height: 600), minSize: NSSize(width: 760, height: 520), SettingsView().environment(state))
        }
        present(settingsWindow!)
    }

    func showProfiles(_ section: ProfileSection? = nil) {
        if let section { state.requestedProfileSection = section }
        if profilesWindow == nil {
            profilesWindow = make("Profiles & Prep", NSSize(width: 980, height: 700), minSize: NSSize(width: 780, height: 540), ProfilesRootView().environment(state))
        }
        present(profilesWindow!)
    }

    func showProjects() {
        state.requestedProjectsTab = true
        showProfiles()
    }

    func showHistory() {
        if historyWindow == nil {
            historyWindow = make("Session History", NSSize(width: 980, height: 680), minSize: NSSize(width: 820, height: 540), HistoryRootView().environment(state))
        }
        present(historyWindow!)
    }

    func showMock() {
        if mockWindow == nil {
            mockWindow = make("Mock Interview", NSSize(width: 460, height: 420), minSize: NSSize(width: 420, height: 380), MockSetupView().environment(state))
        }
        present(mockWindow!)
    }

    func closeMock() { mockWindow?.close() }

    private func present(_ window: NSWindow) {
        refreshDockPresence(opening: window)
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Status menus relinquish focus when tracking ends. Activate and key the window
        // on the next main-loop turn, after the Dock policy transition and menu dismissal.
        DispatchQueue.main.async {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }
}
