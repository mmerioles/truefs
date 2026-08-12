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

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Belt and braces: Info.plist carries LSUIElement, but setting the
        // policy here means the app is still Dock-less if it is launched from
        // a bundle that somehow lost the key.
        NSApp.setActivationPolicy(.accessory)

        observeFrontmostApp()
        setUpStatusItem()

        windowManager.onStateChange = { [weak self] in
            self?.refreshMenuState()
        }

        windowManager.onPermissionNeeded = { [weak self] in
            self?.onboarding.present()
        }

        windowManager.onNotPrepared = { [weak self] appName, canBePrepared in
            if canBePrepared {
                self?.hud.show(
                    "\(appName) isn't set up for truefs",
                    detail: "Run  ./truefs-prepare.sh \"\(appName)\"  then start it with "
                          + "./truefs-launch.sh"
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
