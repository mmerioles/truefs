//
//  AccessibilityManager.swift
//  truefs
//
//  Thin, non-crashing wrapper over AXUIElement.
//
//  Every helper returns an optional or an AXError. Nothing here force-casts
//  and nothing here traps, because a foreign app can disappear or refuse an
//  attribute at any moment.
//

import AppKit
import ApplicationServices

/// "AXFullScreen" has no SDK constant but is the de-facto attribute used by
/// AppKit windows to report / drive native fullscreen.
let kAXFullScreenAttribute = "AXFullScreen"

/// Chrome, VS Code and other Electron / Chromium apps expose this. When it is
/// enabled they animate AX-driven resizes, which makes the frame we read back
/// wrong. Toggling it off around a resize is the standard, long-established
/// workaround (Rectangle and friends all do this).
let kAXEnhancedUserInterfaceAttribute = "AXEnhancedUserInterface"

enum AccessibilityManager {

    // MARK: - Permission

    /// Non-prompting check. Safe to call as often as we like.
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Prompting check. macOS shows its own system dialog with a direct link
    /// to Settings; we deliberately do not add an alert of our own on top.
    @discardableResult
    static func requestPermission() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// Opens the exact Settings pane the user needs.
    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    // MARK: - Generic attribute access

    static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value
    }

    @discardableResult
    static func setAttribute(_ element: AXUIElement, _ attribute: String, value: CFTypeRef) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, value)
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        return error == .success && settable.boolValue
    }

    // MARK: - Safe CF casts
    //
    // CFTypeRef -> concrete CF type. We check the type ID first so a
    // misbehaving app can never make us crash on a bad cast.

    static func asElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    static func asAXValue(_ value: CFTypeRef?) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXValue.self)
    }

    // MARK: - Window geometry

    static func position(of window: AXUIElement) -> CGPoint? {
        guard let value = asAXValue(copyAttribute(window, kAXPositionAttribute as String)) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    static func size(of window: AXUIElement) -> CGSize? {
        guard let value = asAXValue(copyAttribute(window, kAXSizeAttribute as String)) else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    /// Window frame in CoreGraphics global space (top-left origin).
    static func frame(of window: AXUIElement) -> CGRect? {
        guard let position = position(of: window), let size = size(of: window) else { return nil }
        return CGRect(origin: position, size: size)
    }

    @discardableResult
    static func setPosition(_ window: AXUIElement, _ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .failure }
        return setAttribute(window, kAXPositionAttribute as String, value: value)
    }

    @discardableResult
    static func setSize(_ window: AXUIElement, _ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .failure }
        return setAttribute(window, kAXSizeAttribute as String, value: value)
    }

    /// True only when we can move *and* resize. Checked before we touch
    /// anything so we never half-apply a frame we cannot undo.
    static func canReframe(_ window: AXUIElement) -> Bool {
        isSettable(window, kAXPositionAttribute as String)
            && isSettable(window, kAXSizeAttribute as String)
    }

    // MARK: - Native fullscreen

    static func isNativeFullScreen(_ window: AXUIElement) -> Bool {
        copyAttribute(window, kAXFullScreenAttribute) as? Bool ?? false
    }

    /// Conservative: only acts when the attribute exists, reports true, and is
    /// settable. Returns true if we asked macOS to leave fullscreen, so the
    /// caller knows it must wait out the Spaces animation.
    @discardableResult
    static func exitNativeFullScreenIfNeeded(_ window: AXUIElement) -> Bool {
        guard isNativeFullScreen(window),
              isSettable(window, kAXFullScreenAttribute) else { return false }
        let error = setAttribute(window, kAXFullScreenAttribute, value: false as CFTypeRef)
        if error != .success {
            Log.ax.error("Could not exit native fullscreen (AXError \(error.rawValue))")
            return false
        }
        Log.ax.info("Exited native fullscreen before applying truefs")
        return true
    }

    // MARK: - Enhanced UI (Electron / Chromium resize fix)

    static func isEnhancedUIEnabled(_ appElement: AXUIElement) -> Bool {
        copyAttribute(appElement, kAXEnhancedUserInterfaceAttribute) as? Bool ?? false
    }

    static func setEnhancedUI(_ appElement: AXUIElement, _ enabled: Bool) {
        setAttribute(appElement, kAXEnhancedUserInterfaceAttribute, value: enabled as CFTypeRef)
    }

    // MARK: - Finding the target window

    /// Focused window, falling back to the main window, falling back to the
    /// first standard window. Only real windows are returned: sheets, popovers
    /// and other transient AX elements are filtered out by role / subrole.
    static func targetWindow(for pid: pid_t) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)

        if let focused = asElement(copyAttribute(appElement, kAXFocusedWindowAttribute as String)),
           isUsableWindow(focused) {
            return focused
        }
        if let main = asElement(copyAttribute(appElement, kAXMainWindowAttribute as String)),
           isUsableWindow(main) {
            return main
        }
        if let windows = copyAttribute(appElement, kAXWindowsAttribute as String) as? [AXUIElement],
           let first = windows.first(where: isUsableWindow) {
            return first
        }
        return nil
    }

    /// A window we are willing to manage: role AXWindow, and a subrole that
    /// represents a real, user-movable window rather than a sheet or palette.
    static func isUsableWindow(_ element: AXUIElement) -> Bool {
        guard let role = copyAttribute(element, kAXRoleAttribute as String) as? String,
              role == kAXWindowRole as String else { return false }

        // Some apps report no subrole at all; accept those rather than lose
        // legitimate windows, but reject the transient subroles we know about.
        guard let subrole = copyAttribute(element, kAXSubroleAttribute as String) as? String else {
            return true
        }
        // Sheets and drawers already fail the role check above, so we only
        // need to reject the transient *subroles* here.
        let rejected: Set<String> = [
            kAXSystemDialogSubrole as String,
            kAXSystemFloatingWindowSubrole as String,
            kAXFloatingWindowSubrole as String,
        ]
        return !rejected.contains(subrole)
    }

    static func title(of window: AXUIElement) -> String {
        copyAttribute(window, kAXTitleAttribute as String) as? String ?? "(untitled)"
    }
}
