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
    private let hud = HUD()

    /// The last app that was frontmost and wasn't us. Clicking our menu-bar
    /// item can steal focus, so we cannot just ask at the moment of the toggle.
    private var lastFrontmostApp: NSRunningApplication?

    private var sudoItem: NSMenuItem?

    /// Coarse debounce so a held or repeated hotkey cannot stack injections.
    private var lastToggle: CFAbsoluteTime = 0

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        guard checkInstalledLocation() else { return }

        observeFrontmostApp()
        setUpStatusItem()

        hotKeyManager.register { [weak self] in
            self?.toggle()
        }

        if !Injector.isSIPDisabled {
            Log.app.notice("SIP is enabled; injection will not work")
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

    // MARK: - Status item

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

        let toggleItem = NSMenuItem(title: "Toggle Fullscreen", action: #selector(toggleFromMenu), keyEquivalent: "f")
        toggleItem.keyEquivalentModifierMask = [.command, .option]
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let sudo = NSMenuItem(title: "Enable Passwordless Toggle…", action: #selector(toggleSudoRule), keyEquivalent: "")
        sudo.target = self
        sudo.toolTip = "Injection needs root. This grants it for truefs's helper only, once."
        menu.addItem(sudo)
        sudoItem = sudo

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

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuState()
    }

    private func refreshMenuState() {
        let installed = Injector.hasSudoersRule
        sudoItem?.state = installed ? .on : .off
        sudoItem?.title = installed ? "Passwordless Toggle Enabled" : "Enable Passwordless Toggle…"
    }

    // MARK: - Toggle

    private func toggle() {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastToggle > 0.35 else { return }
        lastToggle = now

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let target = [lastFrontmostApp, NSWorkspace.shared.frontmostApplication]
            .compactMap { $0 }
            .first { $0.processIdentifier != selfPID && !$0.isTerminated }

        guard let target else { return }
        let name = target.localizedName ?? "that app"

        // Injection blocks for a moment; keep the UI responsive.
        Task {
            switch Injector.toggle(pid: target.processIdentifier) {
            case .success:
                break

            case .needsSIPDisabled:
                hud.show("truefs needs SIP disabled",
                         detail: "macOS blocks injecting into apps while System Integrity "
                               + "Protection is on. See the README for how to turn it off.",
                         duration: 5)

            case .needsPassword:
                hud.show("truefs needs permission once",
                         detail: "Open the truefs menu → Enable Passwordless Toggle.",
                         duration: 5)

            case .failed(let reason):
                hud.show("Couldn't toggle \(name)", detail: reason, duration: 5)
            }
        }
    }

    @objc private func toggleFromMenu() { toggle() }

    // MARK: - Menu actions

    @objc private func toggleSudoRule() {
        NSApp.activate(ignoringOtherApps: true)

        if Injector.hasSudoersRule {
            Injector.removeSudoersRule()
        } else {
            let alert = NSAlert()
            alert.messageText = "Enable passwordless toggle?"
            alert.informativeText = """
                Injecting into another app requires root, and a menu-bar app can't \
                ask for a password each time.

                truefs will add a rule allowing only its own frida-inject helper to \
                run as root without a password. You'll be asked to authorise once.
                """
            alert.alertStyle = .informational
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }

            if case .failed(let reason) = Injector.installSudoersRule() {
                showAlert("Could not enable it", reason, style: .warning)
            }
        }
        refreshMenuState()
        NSApp.setActivationPolicy(.accessory)
    }

    private func showWelcomeOnFirstLaunch() {
        let key = "HasShownWelcome"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()

        if !Injector.isSIPDisabled {
            alert.messageText = "truefs needs System Integrity Protection off"
            alert.informativeText = """
                macOS won't let any app resize another app's window into the notch \
                area unless SIP is disabled. That's a real reduction in system \
                security — the README explains what it involves.

                Until then, ⌥⌘F won't do anything.
                """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            alert.runModal()
        } else {
            alert.messageText = "truefs is running in your menu bar"
            alert.informativeText = "Press ⌥⌘F in any app to fill the whole screen, notch included."
            alert.addButton(withTitle: "Enable Passwordless Toggle…")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { toggleSudoRule() }
        }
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

    // MARK: - Launch at login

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
