//
//  ScreenManager.swift
//  truefs
//
//  Display lookup and geometry.
//
//  COORDINATE SYSTEMS
//  ------------------
//  There are two conventions on macOS and mixing them is the classic bug:
//
//    * CoreGraphics / Accessibility "global display space"
//        - origin is the TOP-LEFT of the main display
//        - +y grows DOWNWARD
//        - this is what CGDisplayBounds() returns and what
//          kAXPositionAttribute reads and writes
//
//    * AppKit / NSScreen space
//        - origin is the BOTTOM-LEFT of the main display
//        - +y grows UPWARD
//        - this is what NSScreen.frame / .visibleFrame return
//
//  truefs does all of its window math in CoreGraphics space, because that
//  is already the space the Accessibility API speaks. That means we never
//  convert anything, which removes an entire category of multi-monitor bugs.
//  NSScreen is used only to look up notch metadata for logging.
//
//  Displays above the built-in one legitimately have NEGATIVE y origins, and
//  displays to the left have negative x. Nothing here assumes the built-in
//  display sits at (0, 0), and nothing here uses visibleFrame.
//

import AppKit
import CoreGraphics

struct DisplayInfo {
    let id: CGDirectDisplayID
    /// Full physical bounds in CoreGraphics global space. Includes the
    /// menu-bar / notch strip. This is the truefs target frame.
    let bounds: CGRect
    let isBuiltin: Bool
    let isMain: Bool
    /// Height of the notch / menu-bar safe area, if this display has one.
    let safeAreaTop: CGFloat

    var hasNotch: Bool { safeAreaTop > 0 }
}

enum ScreenManager {

    /// All currently active (awake, non-mirrored-secondary) displays.
    static func activeDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            Log.screen.error("CGGetActiveDisplayList failed to report a count")
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            Log.screen.error("CGGetActiveDisplayList failed to fill the list")
            return []
        }
        return ids.map(info(for:))
    }

    static func info(for id: CGDirectDisplayID) -> DisplayInfo {
        DisplayInfo(
            id: id,
            bounds: CGDisplayBounds(id),
            isBuiltin: CGDisplayIsBuiltin(id) != 0,
            isMain: CGDisplayIsMain(id) != 0,
            safeAreaTop: safeAreaTop(for: id)
        )
    }

    /// NSScreen is the only place that exposes notch metrics, so we match it
    /// back to a CGDirectDisplayID via NSScreenNumber.
    private static func safeAreaTop(for id: CGDirectDisplayID) -> CGFloat {
        let match = NSScreen.screens.first { screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            return (screen.deviceDescription[key] as? NSNumber)?.uint32Value == id
        }
        return match?.safeAreaInsets.top ?? 0
    }

    /// Picks the display a window belongs to.
    ///
    /// 1. greatest intersection area  (handles windows spanning two displays)
    /// 2. display containing the window centre  (handles zero-size windows)
    /// 3. main display  (last resort)
    static func display(containing rect: CGRect) -> DisplayInfo {
        let displays = activeDisplays()
        guard !displays.isEmpty else { return info(for: CGMainDisplayID()) }

        var best: DisplayInfo?
        var bestArea: CGFloat = 0
        for display in displays {
            let overlap = display.bounds.intersection(rect)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = display
            }
        }
        if let best, bestArea > 0 { return best }

        let centre = CGPoint(x: rect.midX, y: rect.midY)
        if let byCentre = displays.first(where: { $0.bounds.contains(centre) }) {
            return byCentre
        }

        Log.screen.notice("Window \(rect.short, privacy: .public) matched no display; using main")
        return displays.first(where: { $0.isMain }) ?? info(for: CGMainDisplayID())
    }
}
