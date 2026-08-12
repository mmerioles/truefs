//
//  AppDelegate.swift
//  truefs
//
//  Menu-bar presence, lifecycle, and wiring.
//

import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem?
    private let hotKeyManager = HotKeyManager()
    private let windowManager = WindowManager()
    private let onboarding = PermissionOnboarding()
    private let hud = HUD()

    /// The last app that was frontmost and wasn't us. Clicking our menu-bar
    /// item can steal focus, so we cannot rely on asking NSWorkspace at the
    /// moment the user picks "Toggle truefs".
    private var lastFrontmostApp: NSRunningApplication?

    private var toggleItem: NSMenuItem?
    private var restoreAllItem: NSMenuItem?
    private var permissionItem: NSMenuItem?
    private var launchAtLoginItem: NSMenuItem?
    private var fallbackItem: NSMenuItem?
    private var undoSetupItem: NSMenuItem?

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Belt and braces: Info.plist carries LSUIElement, but setting the
        // policy here means the app is still Dock-less if it is launched from
        // a bundle that somehow lost the key.
        NSApp.setActivationPolicy(.accessory)

        // Prepared apps reference the payload at a fixed path outside our
        // bundle, so refresh it on every launch: that is how an upgraded
        // truefs updates the payload for apps prepared by an older version.
        AppSetup.installPayload()

        observeFrontmostApp()
        setUpStatusItem()

        windowManager.onStateChange = { [weak self] in
            self?.refreshMenuState()
        }

        windowManager.onPermissionNeeded = { [weak self] in
            self?.onboarding.present()
        }

        windowManager.onMessage = { [weak self] title, detail in
            self?.hud.show(title, detail: detail)
        }

        windowManager.onNotPrepared = { [weak self] appName, canBePrepared in
            if canBePrepared {
                self?.hud.show(
                    "\(appName) isn't set up for truefs",
                    detail: "Open the truefs menu → Set Up an App… and choose \(appName). "
                          + "You only do this once."
                )
            } else {
                self?.hud.show(
                    "\(appName) can't be set up for truefs",
                    detail: "macOS system apps can't be modified. Turn on Fallback Mode in the "
                          + "truefs menu to resize it anyway (it won't reach the notch)."
                )
            }
        }

        hotKeyManager.register { [weak self] in
            self?.toggle()
        }

        onboarding.onGranted = { [weak self] in
            self?.refreshMenuState()
        }

        // Deliberately no permission request here. truefs needs none for what
        // it is actually for: true fullscreen is a notification to a prepared
        // app. Accessibility is requested only if the user turns on Fallback
        // Mode from the menu.
        if windowManager.fallbackEnabled && !AccessibilityManager.isTrusted {
            Log.app.notice("Fallback mode is on but Accessibility is not granted; showing setup")
            onboarding.presentIfNeeded()
        }

        guard checkInstalledLocation() else { return }

        showWelcomeOnFirstLaunch()

        Log.app.info("truefs ready — press ⌥⌘F")
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Never leave a user's windows resized after we exit.
        windowManager.restoreAllForTermination()
        hotKeyManager.unregister()
        Log.app.info("truefs terminating; windows restored")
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

    // MARK: - Status item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = item.button {
            button.image = Self.statusImage()
            button.image?.isTemplate = true
            button.toolTip = "truefs — ⌥⌘F to toggle true fullscreen"
        }

        let menu = NSMenu()
        menu.delegate = self

        let permission = NSMenuItem(
            title: "Grant Accessibility Permission…",
            action: #selector(grantPermission),
            keyEquivalent: ""
        )
        permission.target = self
        menu.addItem(permission)
        permissionItem = permission

        let fallback = NSMenuItem(
            title: "Fallback Mode (needs Accessibility)",
            action: #selector(toggleFallbackMode),
            keyEquivalent: ""
        )
        fallback.target = self
        fallback.toolTip = """
            Off by default. truefs needs no permissions for true fullscreen. \
            Turning this on lets it resize unprepared apps too, which requires \
            Accessibility access.
            """
        menu.addItem(fallback)
        fallbackItem = fallback

        let toggle = NSMenuItem(title: "Toggle truefs", action: #selector(toggleFromMenu), keyEquivalent: "f")
        toggle.keyEquivalentModifierMask = [.command, .option]
        toggle.target = self
        menu.addItem(toggle)
        toggleItem = toggle

        let restoreAll = NSMenuItem(title: "Restore All Windows", action: #selector(restoreAll), keyEquivalent: "")
        restoreAll.target = self
        menu.addItem(restoreAll)
        restoreAllItem = restoreAll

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
        launchAtLoginItem = launch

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

    /// SF Symbols vary by OS version, so fall back rather than ship a blank
    /// menu-bar item on any machine.
    private static func statusImage() -> NSImage? {
        let candidates = ["rectangle.inset.filled", "macwindow", "rectangle"]
        for name in candidates {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: "truefs") {
                return image
            }
        }
        return nil
    }

    // MARK: - Menu state

    func menuWillOpen(_ menu: NSMenu) {
        windowManager.pruneDeadWindows()
        refreshMenuState()
    }

    private func refreshMenuState() {
        let trusted = AccessibilityManager.isTrusted
        let fallback = windowManager.fallbackEnabled

        fallbackItem?.state = fallback ? .on : .off

        // Only relevant when the user has opted into the fallback: that is the
        // only feature that needs the permission.
        permissionItem?.isHidden = trusted || !fallback

        // Always available — true fullscreen needs no permission.
        toggleItem?.isEnabled = true

        let count = windowManager.managedCount
        restoreAllItem?.isEnabled = count > 0
        restoreAllItem?.title = count > 0
            ? "Restore All Windows (\(count))"
            : "Restore All Windows"

        launchAtLoginItem?.state = isLaunchAtLoginEnabled ? .on : .off

        let prepared = AppSetup.preparedApps().count
        undoSetupItem?.isEnabled = prepared > 0
        undoSetupItem?.title = prepared > 0 ? "Undo App Setup (\(prepared))…" : "Undo App Setup…"
    }

    // MARK: - Actions

    private func toggle() {
        // No permission gate here: prepared apps are driven by notification and
        // need no Accessibility grant. WindowManager asks for permission only
        // if it has to fall back to the Accessibility path.
        windowManager.toggleFrontmostWindow(preferredApp: lastFrontmostApp)
    }

    @objc private func toggleFromMenu() {
        toggle()
    }

    @objc private func restoreAll() {
        windowManager.restoreAll()
    }

    @objc private func grantPermission() {
        onboarding.present()
    }

    /// Running straight from the mounted .dmg is an easy mistake and a bad
    /// one: the volume is read-only, permissions granted there do not carry to
    /// the copy in /Applications, and everything stops working the moment the
    /// image is ejected. Catch it instead of letting the user debug it.
    private func checkInstalledLocation() -> Bool {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") else { return true }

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

    /// A menu-bar app with no window gives no sign it started. Say hello once
    /// and point at the only thing the user has to do.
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
        if alert.runModal() == .alertFirstButtonReturn {
            setUpApp()
        }
        NSApp.setActivationPolicy(.accessory)
    }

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

            Some apps don't survive this — Electron apps such as Discord and \
            Slack in particular. You can always undo it from the truefs menu.
            """
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Set Up \(name)")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        // Setup re-signs the whole bundle, which takes a moment on large apps.
        let progress = NSAlert()
        progress.messageText = "Setting up \(name)…"
        progress.informativeText = "Re-signing the app. This can take a few seconds."
        progress.addButton(withTitle: "Cancel")
        let progressWindow = progress.window
        progressWindow.makeKeyAndOrderFront(nil)

        Task {
            // Verifies by actually launching it, and rolls back if it fails.
            let result = await AppSetup.prepareAndVerifyLaunch(url)
            progressWindow.close()

            switch result {
            case .success:
                self.showAlert(
                    "\(name) is ready",
                    "It has been restarted and checked. Press ⌥⌘F in it — and every time you launch it from now on.",
                    style: .informational)
            case .failed(let reason):
                self.showAlert("Could not set up \(name)", reason, style: .warning)
            }
            self.refreshMenuState()
        }
    }

    /// The payload only loads at launch, so a running app has to restart once.
    private func offerRelaunch(_ url: URL, name: String) {
        let running = NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.standardizedFileURL == url.standardizedFileURL
        }

        guard let running else {
            showAlert("\(name) is ready",
                      "Launch it as you normally would, then press ⌥⌘F.",
                      style: .informational)
            return
        }

        let alert = NSAlert()
        alert.messageText = "\(name) is ready"
        alert.informativeText = "It needs to restart once for this to take effect. From then on, launch it however you like."
        alert.addButton(withTitle: "Restart \(name)")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        running.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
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
        alert.informativeText = "This restores the original, unmodified versions of:\n\n"
            + names.map { "  • \($0)" }.joined(separator: "\n")
        alert.addButton(withTitle: "Undo All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        AppSetup.restoreAll()
        showAlert("Restored", "Those apps are back to their original versions.", style: .informational)
        refreshMenuState()
    }

    private func showAlert(_ message: String, _ detail: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.alertStyle = style
        alert.runModal()
    }

    @objc private func toggleFallbackMode() {
        let enabling = !windowManager.fallbackEnabled
        windowManager.fallbackEnabled = enabling

        if enabling {
            Log.app.info("Fallback mode enabled")
            // Only now is Accessibility actually needed.
            if !AccessibilityManager.isTrusted { onboarding.present() }
        } else {
            Log.app.info("Fallback mode disabled")
            // Windows resized through the fallback are ours to put back.
            windowManager.restoreAll()
        }
        refreshMenuState()
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "truefs",
            .credits: NSAttributedString(
                string: """
                    Toggle the focused window to fill the entire physical \
                    display with ⌥⌘F — full width, under the Dock, and into \
                    the notch for apps that permit it.
                    """,
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
            ),
        ])
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Launch at login

    private var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if isLaunchAtLoginEnabled {
                try SMAppService.mainApp.unregister()
                Log.app.info("Disabled launch at login")
            } else {
                try SMAppService.mainApp.register()
                Log.app.info("Enabled launch at login")
            }
        } catch {
            // Commonly fails for unsigned builds or apps outside /Applications.
            Log.app.error("Launch at login change failed: \(error.localizedDescription, privacy: .public)")
        }
        refreshMenuState()
    }
}
