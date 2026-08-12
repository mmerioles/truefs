//
//  HUD.swift
//  truefs
//
//  A small auto-dismissing message.
//
//  Needed because the hotkey can legitimately do nothing: if the frontmost app
//  has not been prepared, and fallback mode is off, there is nothing to toggle.
//  Silently ignoring the keypress is indistinguishable from the app being
//  broken, so say what happened and what to do about it.
//

import AppKit

@MainActor
final class HUD {

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(_ title: String, detail: String? = nil, duration: TimeInterval = 3.0) {
        dismissTask?.cancel()
        panel?.close()

        let panel = makePanel(title: title, detail: detail)
        self.panel = panel

        if let screen = NSScreen.main {
            let frame = panel.frame
            // Slightly above centre reads better than dead centre.
            let origin = NSPoint(
                x: screen.frame.midX - frame.width / 2,
                y: screen.frame.midY - frame.height / 2 + screen.frame.height * 0.18
            )
            panel.setFrameOrigin(origin)
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }

        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func dismiss() {
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        } completionHandler: {
            panel.close()
        }
    }

    private func makePanel(title: String, detail: String?) -> NSPanel {
        let width: CGFloat = 460
        let height: CGFloat = detail == nil ? 74 : 104

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        // Must follow the user to whatever Space they are on, or it is simply
        // invisible — which would defeat the entire point of a HUD.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let blur = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 14
        blur.layer?.masksToBounds = true
        blur.autoresizingMask = [.width, .height]

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.textColor = .labelColor
        titleLabel.frame = NSRect(
            x: 16,
            y: detail == nil ? 26 : 60,
            width: width - 32,
            height: 20
        )
        blur.addSubview(titleLabel)

        if let detail {
            let detailLabel = NSTextField(wrappingLabelWithString: detail)
            detailLabel.font = .systemFont(ofSize: 12)
            detailLabel.alignment = .center
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.isEditable = false
            detailLabel.isSelectable = false
            detailLabel.drawsBackground = false
            detailLabel.frame = NSRect(x: 16, y: 14, width: width - 32, height: 40)
            blur.addSubview(detailLabel)
        }

        panel.contentView = blur
        return panel
    }
}
