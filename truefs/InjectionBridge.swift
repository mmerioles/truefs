//
//  InjectionBridge.swift
//  truefs
//
//  Talks to truefs-inject.dylib inside prepared apps.
//
//  True fullscreen — content level with the notch — is only reachable from
//  inside the target process (see Inject/truefs-inject.m for why). This is
//  the truefs side of that conversation: post a toggle, wait briefly for an
//  ack, and report whether an injected app handled it.
//
//  If no ack arrives the app is not prepared, and WindowManager falls back to
//  the Accessibility path, which still gives full width and full height under
//  the Dock, just clamped below the notch.
//

import AppKit

@MainActor
final class InjectionBridge {

    private enum Names {
        static let toggle = Notification.Name("com.truefs.toggle")
        static let restore = Notification.Name("com.truefs.restore")
        static let ack = Notification.Name("com.truefs.ack")
    }

    /// How long to wait for a prepared app to answer. Injected apps reply
    /// before doing any work, so this only needs to cover IPC latency.
    private let ackTimeout: TimeInterval = 0.12

    private var pendingAcks: Set<pid_t> = []
    private var observing = false

    init() {
        startObservingAcks()
    }

    private func startObservingAcks() {
        guard !observing else { return }
        observing = true
        DistributedNotificationCenter.default().addObserver(
            forName: Names.ack,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?["pid"] as? String, let pid = pid_t(raw) else { return }
            MainActor.assumeIsolated { _ = self?.pendingAcks.insert(pid) }
        }
    }

    /// Asks a prepared app to toggle its own window into true fullscreen.
    /// - Returns: true if an injected app acknowledged, false if we should
    ///   fall back to the Accessibility path.
    func toggle(pid: pid_t) async -> Bool {
        pendingAcks.remove(pid)

        DistributedNotificationCenter.default().postNotificationName(
            Names.toggle,
            object: nil,
            userInfo: ["pid": String(pid)],
            deliverImmediately: true
        )

        try? await Task.sleep(nanoseconds: UInt64(ackTimeout * 1_000_000_000))

        let handled = pendingAcks.contains(pid)
        pendingAcks.remove(pid)

        if handled {
            Log.window.info("Injected app [pid \(pid)] handled true fullscreen")
        } else {
            Log.window.debug("No injected payload in [pid \(pid)]; using Accessibility fallback")
        }
        return handled
    }

    /// Broadcast: every injected app restores its own windows. Used by
    /// "Restore All Windows" and on quit.
    func restoreAll() {
        DistributedNotificationCenter.default().postNotificationName(
            Names.restore,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
