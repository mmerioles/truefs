//
//  WindowStateStore.swift
//  truefs
//
//  In-memory record of every window truefs currently owns.
//
//  WINDOW IDENTITY
//  ---------------
//  A PID is not an identity: one app can own many windows. We key on the
//  AXUIElement itself, which CoreFoundation compares correctly with CFEqual
//  for two references to the same underlying window (the AX API hands back a
//  fresh reference each call, so pointer equality would be wrong).
//
//  Hashing uses only the PID. That is intentional: CFHash's consistency with
//  CFEqual for AXUIElement is not contractually guaranteed, and an unstable
//  hash would silently corrupt the dictionary. Hashing on PID alone keeps the
//  Hashable contract provably correct, and the only cost is a handful of
//  collisions per app — resolved by CFEqual. Correctness over micro-speed.
//
//  State is memory-only. v1 does not persist across launches, by design: a
//  stale frame restored days later would be worse than not restoring at all.
//

import ApplicationServices
import CoreGraphics

/// Identity for a single managed window.
struct WindowKey: Hashable {
    let pid: pid_t
    let element: AXUIElement

    static func == (lhs: WindowKey, rhs: WindowKey) -> Bool {
        lhs.pid == rhs.pid && CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
    }
}

/// Everything needed to put a window back exactly where it was.
struct SavedWindowState {
    let pid: pid_t
    let appName: String
    /// Title at capture time — for logging and debugging only, never identity.
    let title: String
    let originalPosition: CGPoint
    let originalSize: CGSize
    let displayID: CGDirectDisplayID
    /// Frame we asked for, so we can report what the app actually honoured.
    let requestedFrame: CGRect

    var originalFrame: CGRect {
        CGRect(origin: originalPosition, size: originalSize)
    }
}

final class WindowStateStore {
    private var states: [WindowKey: SavedWindowState] = [:]

    var isEmpty: Bool { states.isEmpty }
    var count: Int { states.count }

    func state(for key: WindowKey) -> SavedWindowState? {
        states[key]
    }

    func isManaged(_ key: WindowKey) -> Bool {
        states[key] != nil
    }

    func save(_ state: SavedWindowState, for key: WindowKey) {
        states[key] = state
    }

    @discardableResult
    func remove(_ key: WindowKey) -> SavedWindowState? {
        states.removeValue(forKey: key)
    }

    /// Snapshot for bulk restore. Returned as an array so callers can mutate
    /// the store while iterating.
    func allStates() -> [(key: WindowKey, state: SavedWindowState)] {
        states.map { (key: $0.key, state: $0.value) }
    }

    func removeAll() {
        states.removeAll()
    }

    /// Drops windows whose owning process has exited, so a quit app cannot
    /// leave a permanent phantom entry in the menu's counter.
    func pruneDeadProcesses(isAlive: (pid_t) -> Bool) {
        let dead = states.filter { !isAlive($0.key.pid) }
        for (key, state) in dead {
            Log.window.info("Pruning state for exited process \(state.appName, privacy: .public) (\(key.pid))")
            states.removeValue(forKey: key)
        }
    }
}
