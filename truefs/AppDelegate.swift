//
//  AppDelegate.swift
//  truefs
//
//  Menu bar, hotkey, and the toggle. That is the whole app.
//

import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem?
    private let hotKeyManager = HotKeyManager()
    private let injection = InjectionBridge()
    private let hud = HUD()

    /// The last app that was frontmost and wasn't us. Clicking our menu-bar
    /// item can steal focus, so we cannot just ask at the moment of the toggle.
    private var lastFrontmostApp: NSRunningApplication?

    private var undoSetupItem: NSMenuItem?

    /// Coarse debounce so a held hotkey cannot stack toggles.
    private var lastToggle: CFAbsoluteTime = 0

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        guard checkInstalledLocation() else { return }

        // Set-up apps reference the payload at a fixed path outside our bundle,
        // so refresh it on every launch: that is how an upgraded truefs updates
        // the payload for apps set up by an older version.
        AppSetup.installPayload()

        observeFrontmostApp()
        setUpStatusItem()

        hotKeyManager.register { [weak self] in
            self?.toggle()
        }

        showWelcomeOnFirstLaunch()
        Log.app.info("truefs ready — press ⌥⌘F")
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKeyManager.unregister()
    }

    private func observeFrontmostApp() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let key = NSWorkspace.applicationUserInfoKey
            guard let app = notification.userInfo?[key] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.lastFrontmostApp = app }
        }
    }

    /// Running from the mounted .dmg is an easy mistake: it is read-only and
    /// everything stops the moment the image is ejected.
    private func checkInstalledLocation() -> Bool {
        guard Bundle.main.bundlePath.hasPrefix("/Volumes/") else { return true }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move truefs to Applications first"
        alert.informativeText = """
            truefs is running from the disk image, where it can't work properly.

            Drag truefs into the Applications folder, then open it from there.
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
        return false
    }

    // MARK: - Menu

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = item.button {
            button.image = NSImage(systemSymbolName: "rectangle.inset.filled",
                                   accessibilityDescription: "truefs")
                ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: "truefs")
            button.image?.isTemplate = true
            button.toolTip = "truefs — ⌥⌘F for true fullscreen"
        }

        let menu = NSMenu()
        menu.delegate = self

        let toggle = NSMenuItem(title: "Toggle Fullscreen", action: #selector(toggleFromMenu), keyEquivalent: "f")
        toggle.keyEquivalentModifierMask = [.command, .option]
        toggle.target = self
        menu.addItem(toggle)

        menu.addItem(.separator())

        let setUp = NSMenuItem(title: "Set Up an App…", action: #selector(setUpApp), keyEquivalent: "")
        setUp.target = self
        setUp.toolTip = "One-off. Afterwards ⌥⌘F works in that app every time you launch it."
        menu.addItem(setUp)

        let undo = NSMenuItem(title: "Undo App Setup…", action: #selector(undoAppSetup), keyEquivalent: "")
        undo.target = self
        menu.addItem(undo)
        undoSetupItem = undo

        menu.addItem(.separator())

        let launch = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launch.target = self
        menu.addItem(launch)

        let about = NSMenuItem(title: "About truefs", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit truefs", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
        refreshMenuState()
    }

    func menuWillOpen(_ menu: NSMenu) { refreshMenuState() }

    private func refreshMenuState() {
        let count = AppSetup.preparedApps().count
        undoSetupItem?.isEnabled = count > 0
        undoSetupItem?.title = count > 0 ? "Undo App Setup (\(count))…" : "Undo App Setup…"
    }

    // MARK: - Toggle

    private func toggle() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastToggle > 0.25 else { return }
        lastToggle = now

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let target = [lastFrontmostApp, NSWorkspace.shared.frontmostApplication]
            .compactMap { $0 }
            .first { $0.processIdentifier != selfPID && !$0.isTerminated }

        guard let target else { return }
        let name = target.localizedName ?? "That app"

        Task {
            // A set-up app answers and does the work itself. Silence means it
            // has not been set up.
            if await injection.toggle(pid: target.processIdentifier) { return }

            let canSetUp = target.bundleURL.map { !AppSetup.isSystemApp($0) } ?? false
            hud.show(
                canSetUp ? "\(name) isn't set up yet" : "\(name) can't be set up",
                detail: canSetUp
                    ? "Open the truefs menu → Set Up an App… and choose \(name). You only do this once."
                    : "macOS system apps can't be modified, so \(name) can't do true fullscreen."
            )
        }
    }

    @objc private func toggleFromMenu() { toggle() }

    // MARK: - App setup

    @objc private func setUpApp() {
        NSApp.activate(ignoringOtherApps: true)

        let panel = NSOpenPanel()
        panel.title = "Set Up an App for truefs"
        panel.message = "Choose an app. ⌥⌘F will then work in it every time you launch it."
        panel.prompt = "Set Up"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.deletingPathExtension().lastPathComponent

        if AppSetup.isPrepared(url) {
            showAlert("\(name) is already set up", "Just press ⌥⌘F in it.", style: .informational)
            return
        }

        // This rewrites a real application. Say so before doing it, not after.
        let confirm = NSAlert()
        confirm.messageText = "Set up \(name)?"
        confirm.informativeText = """
            truefs will re-sign \(name) so it can load a small add-on at launch. \
            A full backup is taken first, and if the app doesn't survive it is \
            put back automatically.

            You can undo this any time from the truefs menu.
            """
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Set Up \(name)")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        Task {
            // Verifies by actually launching it, and rolls back if it fails.
            let result = await AppSetup.prepareAndVerifyLaunch(url)
            switch result {
            case .success:
                showAlert("\(name) is ready",
                          "Press ⌥⌘F in it — and every time you launch it from now on.",
                          style: .informational)
            case .failed(let reason):
                showAlert("Could not set up \(name)", reason, style: .warning)
            }
            refreshMenuState()
        }
    }

    @objc private func undoAppSetup() {
        NSApp.activate(ignoringOtherApps: true)

        let prepared = AppSetup.preparedApps()
        guard !prepared.isEmpty else {
            showAlert("No apps are set up", "Nothing to undo.", style: .informational)
            return
        }

        let names = prepared.map { $0.deletingPathExtension().lastPathComponent }
        let alert = NSAlert()
        alert.messageText = "Undo setup for all apps?"
        alert.informativeText = "This restores the original versions of:\n\n"
            + names.map { "  • \($0)" }.joined(separator: "\n")
        alert.addButton(withTitle: "Undo All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        AppSetup.restoreAll()
        showAlert("Restored", "Those apps are back to their original versions.", style: .informational)
        refreshMenuState()
    }

    // MARK: - Misc

    private func showWelcomeOnFirstLaunch() {
        let key = "HasShownWelcome"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "truefs is running in your menu bar"
        alert.informativeText = """
            Set up an app once, and ⌥⌘F will make its windows fill the whole \
            screen — including behind the notch — every time you launch it.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Set Up an App…")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { setUpApp() }
        NSApp.setActivationPolicy(.accessory)
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "truefs",
            .credits: NSAttributedString(
                string: "⌥⌘F fills the entire physical display, including behind the notch.",
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]),
        ])
    }

    private func showAlert(_ message: String, _ detail: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = style
        alert.runModal()
    }

    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.app.error("Launch at login failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
