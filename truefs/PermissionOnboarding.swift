//
//  PermissionOnboarding.swift
//  truefs
//
//  First-run Accessibility setup.
//
//  macOS shows its own Accessibility prompt at most ONCE per app signature.
//  If the user dismisses it, denies it, or simply never sees it, the system
//  will never ask again — and a menu-bar app with no window then looks
//  completely broken. So truefs does not rely on that dialog: it shows its
//  own window, opens the right Settings pane, and watches for the permission
//  to be granted so the user never has to relaunch.
//

import AppKit

@MainActor
final class PermissionOnboarding: NSObject, NSWindowDelegate {

    private var window: NSWindow?
    private var pollTimer: Timer?
    private var statusLabel: NSTextField?
    private var activationObserver: NSObjectProtocol?

    /// Called once permission appears, so the menu can refresh itself.
    var onGranted: (() -> Void)?

    // MARK: - Presenting

    /// Shows the setup window if we do not have permission yet.
    func presentIfNeeded() {
        guard !AccessibilityManager.isTrusted else { return }

        // Still worth asking: on a genuinely fresh install this shows the
        // familiar system dialog. If macOS suppresses it, our window covers us.
        AccessibilityManager.requestPermission()

        present()

        // Open the Settings pane straight away so the only thing left to do is
        // flip the switch. Fewest possible steps was the whole point.
        AccessibilityManager.openAccessibilitySettings()
    }

    /// Always shows the window (used by the menu item).
    func present() {
        if AccessibilityManager.isTrusted {
            Log.app.debug("present(): already trusted, showing confirmation")
            showAlreadyGranted()
            return
        }

        if window == nil { window = makeWindow() }
        Log.app.debug("present(): showing setup window")

        // An .accessory app cannot reliably bring a window to the front or
        // give it keyboard focus. Become a regular app for as long as the
        // setup window is up, then drop back (see windowWillClose).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        startPolling()
    }

    private func showAlreadyGranted() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "truefs is ready"
        alert.informativeText = "Accessibility access is already granted. Focus any window and press ⌥⌘F."
        alert.alertStyle = .informational
        alert.runModal()
    }

    // MARK: - Window

    private func makeWindow() -> NSWindow {
        let width: CGFloat = 460
        let height: CGFloat = 292

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "truefs Setup"
        window.isReleasedWhenClosed = false   // we keep and reuse it
        window.delegate = self
        window.level = .floating

        // Without this the window opens on whichever Space it was created for
        // and is simply invisible if the user is on another one — which looks
        // exactly like the app doing nothing.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let icon = NSImageView(frame: NSRect(x: 24, y: height - 76, width: 40, height: 40))
        icon.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 32, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        content.addSubview(icon)

        let title = label(
            "truefs needs Accessibility access",
            frame: NSRect(x: 76, y: height - 72, width: width - 100, height: 24),
            font: .systemFont(ofSize: 15, weight: .semibold)
        )
        content.addSubview(title)

        let body = label(
            """
            macOS requires this before any app can move or resize another \
            app's windows.

            1.  Click Open System Settings below
            2.  Find truefs in the list
            3.  Turn its switch on
            """,
            frame: NSRect(x: 76, y: height - 196, width: width - 100, height: 116),
            font: .systemFont(ofSize: 13),
            color: .secondaryLabelColor
        )
        content.addSubview(body)

        let status = label(
            "Waiting for permission…",
            frame: NSRect(x: 24, y: 24, width: 240, height: 32),
            font: .systemFont(ofSize: 12),
            color: .tertiaryLabelColor
        )
        content.addSubview(status)
        statusLabel = status

        let openButton = NSButton(
            title: "Open System Settings",
            target: self,
            action: #selector(openSettings)
        )
        openButton.bezelStyle = .rounded
        openButton.keyEquivalent = "\r"
        openButton.frame = NSRect(x: width - 196, y: 20, width: 172, height: 32)
        content.addSubview(openButton)

        window.contentView = content
        return window
    }

    private func label(
        _ text: String,
        frame: NSRect,
        font: NSFont,
        color: NSColor = .labelColor
    ) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.frame = frame
        field.font = font
        field.textColor = color
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.isBezeled = false
        return field
    }

    @objc private func openSettings() {
        AccessibilityManager.openAccessibilitySettings()
    }

    // MARK: - Watching for the grant

    /// Polls until permission appears. This is the one place a timer is
    /// justified: there is no notification for a TCC grant, and without it the
    /// user would have to quit and relaunch to get a working app.
    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard AccessibilityManager.isTrusted else { return }
                self.handleGranted()
            }
        }
        // .common so it keeps firing while menus/panels are tracking.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        // Coming back from System Settings is the moment the answer changes,
        // so check straight away instead of waiting for the next tick.
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, AccessibilityManager.isTrusted else { return }
                    self.handleGranted()
                }
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    private var didGrant = false

    private func handleGranted() {
        // Timer and activation observer can both fire; only act once.
        guard !didGrant else { return }
        didGrant = true

        stopPolling()
        Log.app.info("Accessibility permission granted")

        statusLabel?.stringValue = "✓ Permission granted — press ⌥⌘F"
        statusLabel?.textColor = .systemGreen
        onGranted?()

        // Let the confirmation register before dismissing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            MainActor.assumeIsolated {
                self?.window?.close()
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        stopPolling()
        // Drop back out of the way; we are an accessory app again.
        NSApp.setActivationPolicy(.accessory)
    }
}
