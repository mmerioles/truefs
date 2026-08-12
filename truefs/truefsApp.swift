//
//  truefsApp.swift
//  truefs
//
//  Entry point. Deliberately minimal: no SwiftUI, no nib, no main window.
//
//  Note: this file must NOT be named main.swift — @main and top-level code
//  cannot coexist in a file with that name.
//

import AppKit

@main
enum truefsApp {
    /// Held for the lifetime of the process: NSApplication's `delegate`
    /// property is weak, so a local would be deallocated immediately.
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let appDelegate = AppDelegate()
        delegate = appDelegate
        app.delegate = appDelegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
