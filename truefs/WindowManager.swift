//
//  WindowManager.swift
//  truefs
//
//  The toggle itself.
//
//  Entering:  read frame -> pick display -> save state -> leave native
//             fullscreen if needed -> apply full display bounds -> reapply
//             once after a short delay -> report what the app actually did.
//
//  Exiting:   look up saved state -> restore exact size and position -> forget.
//
//  Whether a window is "in truefs mode" is decided ONLY by the state store,
//  never by comparing the current frame to the display. A user who manually
//  maximises a window must not have it hijacked by our restore path.
//

import AppKit
import ApplicationServices

@MainActor
final class WindowManager {

    private let store = WindowStateStore()
    private let injection = InjectionBridge()

    /// Per-window guard so a rapid double-press cannot interleave an enter and
    /// an exit on the same window.
    private var inFlight: Set<WindowKey> = []

    /// Coarse debounce for the hotkey repeating or being hammered.
    private var lastToggle: CFAbsoluteTime = 0
    private let debounceInterval: CFTimeInterval = 0.25

    /// Called whenever the managed-window count changes, so the menu can
    /// enable / disable "Restore All Windows".
    var onStateChange: (() -> Void)?

    /// Called when an action needed Accessibility permission we do not have.
    /// The launch-time check can miss it (TCC settles asynchronously), so this
    /// is the reliable moment to surface setup: the user just pressed the
    /// hotkey and nothing happened.
    var onPermissionNeeded: (() -> Void)?

    /// Called when the hotkey could not do anything because that app has not
    /// been prepared and fallback mode is off. `canBePrepared` is false for
    /// system apps, which live on a sealed volume and can never be prepared —
    /// telling the user to run prepare on those would just waste their time.
    var onNotPrepared: ((_ appName: String, _ canBePrepared: Bool) -> Void)?

    /// Anything else the user needs told on screen: title and detail.
    var onMessage: ((_ title: String, _ detail: String) -> Void)?

    /// Opt-in, off by default.
    ///
    /// The fallback is the ONLY reason truefs would ever ask for Accessibility,
    /// which on macOS reads as "control your computer" — the broadest permission
    /// there is. True fullscreen does not need it: that path is a notification
    /// to code already running inside a prepared app. So truefs ships needing no
    /// permissions at all, and only asks if the user explicitly turns this on.
    var fallbackEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.fallbackKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.fallbackKey) }
    }

    private static let fallbackKey = "FallbackModeEnabled"

    var managedCount: Int { store.count }

    // MARK: - Entry point

    /// - Parameter preferredApp: the app the caller believes is frontmost.
    ///   Passed explicitly because clicking our own menu-bar item can make
    ///   truefs frontmost, and we must never target ourselves.
    func toggleFrontmostWindow(preferredApp: NSRunningApplication?) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastToggle > debounceInterval else {
            Log.window.debug("Toggle ignored (debounce)")
            return
        }
        lastToggle = now

        guard let app = resolveTargetApp(preferredApp) else {
            Log.window.notice("No frontmost application to target")
            return
        }
        let pid = app.processIdentifier
        let appName = app.localizedName ?? "pid \(pid)"

        Task {
            // Prepared apps do this properly from the inside: borderless, menu
            // bar auto-hidden, frame set to the full physical display so content
            // sits level with the notch. Only that app can do it, so give it
            // first refusal before we touch anything ourselves.
            //
            // Deliberately ahead of the permission check: talking to an injected
            // app needs no Accessibility grant at all. Only the fallback does.
            if await injection.toggle(pid: pid) { return }

            guard fallbackEnabled else {
                Log.window.notice("""
                    \(appName, privacy: .public) is not prepared and fallback mode is off. \
                    Use the truefs menu -> Set Up an App, or enable Fallback Mode.
                    """)
                // Say so on screen. A hotkey that does nothing silently is
                // indistinguishable from a broken app.
                onNotPrepared?(appName, Self.canBePrepared(app))
                return
            }

            guard AccessibilityManager.isTrusted else {
                Log.window.notice("Accessibility permission missing; showing setup")
                onPermissionNeeded?()
                return
            }

            guard let window = AccessibilityManager.targetWindow(for: pid) else {
                Log.window.notice("\(appName, privacy: .public) has no accessible window")
                // Chrome in particular can refuse the Accessibility API
                // outright (kAXErrorAPIDisabled) even when truefs is trusted,
                // and then nothing we do has any effect. Say so.
                onMessage?(
                    "Can't control \(appName)",
                    "\(appName) isn't responding to macOS accessibility, so its window can't be "
                    + "resized. Quitting and reopening \(appName) usually fixes this."
                )
                return
            }

            let key = WindowKey(pid: pid, element: window)
            guard !inFlight.contains(key) else {
                Log.window.debug("Toggle ignored (operation already in flight)")
                return
            }

            if let saved = store.state(for: key) {
                await restore(key: key, state: saved, window: window)
            } else {
                await enterTruefs(window: window, key: key, appName: appName)
            }
        }
    }

    /// Apps on the sealed system volume (Safari, Finder, Mail, TextEdit…)
    /// cannot be re-signed, so they can never be prepared.
    private static func canBePrepared(_ app: NSRunningApplication) -> Bool {
        guard let path = app.bundleURL?.path else { return false }
        return !path.hasPrefix("/System/")
    }

    /// Never target truefs itself. If our own menu click stole focus, fall
    /// back to whatever the caller remembered as previously frontmost.
    private func resolveTargetApp(_ preferred: NSRunningApplication?) -> NSRunningApplication? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let preferred, preferred.processIdentifier != selfPID, !preferred.isTerminated {
            return preferred
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        if let frontmost, frontmost.processIdentifier != selfPID {
            return frontmost
        }
        return nil
    }

    // MARK: - Enter

    private func enterTruefs(window: AXUIElement, key: WindowKey, appName: String) async {
        inFlight.insert(key)
        defer { inFlight.remove(key); onStateChange?() }

        let title = AccessibilityManager.title(of: window)

        // Leave native fullscreen BEFORE anything else. A natively-fullscreen
        // window reports AXPosition/AXSize as not settable, so checking those
        // first would make us bail out on exactly the windows we most want to
        // convert. Exiting also returns the window to its pre-fullscreen
        // frame, which is the frame the user actually wants restored later.
        if AccessibilityManager.exitNativeFullScreenIfNeeded(window) {
            // Spaces animation; nothing we set before it settles will stick.
            try? await Task.sleep(nanoseconds: 700_000_000)
        }

        guard AccessibilityManager.canReframe(window) else {
            Log.window.error("""
                \(appName, privacy: .public) window "\(title, privacy: .public)" \
                refuses AXPosition/AXSize (not settable); doing nothing
                """)
            return
        }
        guard let originalFrame = AccessibilityManager.frame(of: window) else {
            Log.window.error("Could not read frame of \(appName, privacy: .public)")
            return
        }

        let display = ScreenManager.display(containing: originalFrame)
        let target = display.bounds

        Log.window.info("""
            truefs ON: \(appName, privacy: .public) [pid \(key.pid)] \
            window "\(title, privacy: .public)" \
            original \(originalFrame.short, privacy: .public) \
            display \(display.id) \(display.bounds.short, privacy: .public) \
            notch=\(display.hasNotch ? "yes" : "no", privacy: .public) \
            target \(target.short, privacy: .public)
            """)

        // Save BEFORE mutating, so a failure part-way still leaves us able to
        // put the window back.
        store.save(
            SavedWindowState(
                pid: key.pid,
                appName: appName,
                title: title,
                originalPosition: originalFrame.origin,
                originalSize: originalFrame.size,
                displayID: display.id,
                requestedFrame: target
            ),
            for: key
        )

        await applyFrame(target, to: window, pid: key.pid)

        let actual = AccessibilityManager.frame(of: window) ?? .null
        report(actual: actual, requested: target, display: display, appName: appName, title: title)

        // If the window did not move at all, the user pressed the hotkey and
        // saw nothing happen. That is almost always an app already sitting at
        // the largest frame the fallback can reach, so explain rather than
        // leave them thinking truefs is broken.
        if !actual.isNull, actual.equalTo(originalFrame) {
            let blocked = display.hasNotch && actual.minY > display.bounds.minY + 1
            onMessage?(
                "\(appName) is already as big as it can get",
                blocked
                    ? "macOS won't let \(appName)'s window cross the notch. Only apps set up with "
                      + "truefs can do that, and \(appName) can't be set up."
                    : "Its window already fills the display."
            )
        }
    }

    // MARK: - Restore

    private func restore(key: WindowKey, state: SavedWindowState, window: AXUIElement) async {
        inFlight.insert(key)
        defer { inFlight.remove(key); onStateChange?() }

        Log.window.info("""
            truefs OFF: \(state.appName, privacy: .public) [pid \(key.pid)] \
            restoring \(state.originalFrame.short, privacy: .public)
            """)

        await applyFrame(state.originalFrame, to: window, pid: key.pid)
        store.remove(key)

        if let actual = AccessibilityManager.frame(of: window),
           !actual.equalTo(state.originalFrame) {
            Log.window.notice("""
                \(state.appName, privacy: .public) settled at \(actual.short, privacy: .public) \
                instead of \(state.originalFrame.short, privacy: .public) (app enforces its own constraints)
                """)
        }
    }

    /// Restores every window we own. Used by the menu item and by quit.
    func restoreAll() {
        // Injected apps own their own restore; this is a broadcast.
        injection.restoreAll()

        let entries = store.allStates()
        guard !entries.isEmpty else { return }
        Log.window.info("Restoring all \(entries.count) truefs window(s)")

        for (key, state) in entries {
            // Re-resolve the window: the stored element is still valid as long
            // as the window exists, but the app may have closed it.
            guard AccessibilityManager.frame(of: key.element) != nil else {
                Log.window.notice("Window for \(state.appName, privacy: .public) is gone; dropping state")
                store.remove(key)
                continue
            }
            AccessibilityManager.setSize(key.element, state.originalSize)
            AccessibilityManager.setPosition(key.element, state.originalPosition)
            store.remove(key)
        }
        onStateChange?()
    }

    /// Synchronous best-effort restore for app termination, where we cannot
    /// await anything and must not leave user windows altered.
    func restoreAllForTermination() {
        injection.restoreAll()
        for (key, state) in store.allStates() {
            AccessibilityManager.setSize(key.element, state.originalSize)
            AccessibilityManager.setPosition(key.element, state.originalPosition)
        }
        store.removeAll()
    }

    func pruneDeadWindows() {
        store.pruneDeadProcesses { pid in
            NSRunningApplication(processIdentifier: pid) != nil
        }
        onStateChange?()
    }

    // MARK: - Applying a frame

    /// Size then position, brief pause, then both again.
    ///
    /// The double application is not superstition: many apps clamp or animate
    /// the first write (they resize against their *old* screen position, or
    /// snap to a minimum size), and the second pass lands correctly once the
    /// window is already near the target.
    private func applyFrame(_ frame: CGRect, to window: AXUIElement, pid: pid_t) async {
        let appElement = AXUIElementCreateApplication(pid)

        // Chromium / Electron animate AX resizes when this is on, which makes
        // the result unpredictable. Turn it off for the duration.
        let hadEnhancedUI = AccessibilityManager.isEnhancedUIEnabled(appElement)
        if hadEnhancedUI { AccessibilityManager.setEnhancedUI(appElement, false) }
        defer { if hadEnhancedUI { AccessibilityManager.setEnhancedUI(appElement, true) } }

        let size1 = AccessibilityManager.setSize(window, frame.size)
        let pos1 = AccessibilityManager.setPosition(window, frame.origin)

        try? await Task.sleep(nanoseconds: 60_000_000)

        let size2 = AccessibilityManager.setSize(window, frame.size)
        let pos2 = AccessibilityManager.setPosition(window, frame.origin)

        Log.window.debug("""
            AXSize result: \(size1.rawValue)/\(size2.rawValue) \
            AXPosition result: \(pos1.rawValue)/\(pos2.rawValue)
            """)
    }

    // MARK: - Reporting

    /// Says plainly whether the app honoured the full physical frame. This is
    /// where the notch question is actually answered, per app.
    private func report(actual: CGRect, requested: CGRect, display: DisplayInfo, appName: String, title: String) {
        guard !actual.isNull else {
            Log.window.error("Could not read back frame for \(appName, privacy: .public)")
            return
        }

        let tolerance: CGFloat = 1.0
        let reachedTop = actual.minY <= requested.minY + tolerance
        let filledFully = abs(actual.height - requested.height) <= tolerance
            && abs(actual.width - requested.width) <= tolerance

        if filledFully && reachedTop {
            Log.window.info("""
                \(appName, privacy: .public) filled the whole display \(actual.short, privacy: .public)\
                \(display.hasNotch ? " — content now extends behind the notch" : "")
                """)
        } else if display.hasNotch, !reachedTop {
            let lost = actual.minY - requested.minY
            Log.window.notice("""
                \(appName, privacy: .public) window "\(title, privacy: .public)" clamped to \
                \(actual.short, privacy: .public); the app's own NSWindow constraint kept it \
                \(String(format: "%.0f", lost), privacy: .public)pt below the top of the display. \
                truefs applied the largest frame this app accepts.
                """)
        } else {
            Log.window.notice("""
                \(appName, privacy: .public) settled at \(actual.short, privacy: .public) \
                instead of \(requested.short, privacy: .public) (app-imposed size limits)
                """)
        }
    }
}
