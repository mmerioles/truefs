//
//  Logging.swift
//  truefs
//
//  Shared logger. Kept deliberately tiny: `log` for normal flow,
//  `logError` for failures we handle gracefully. No alerts, ever.
//

import CoreGraphics
import Foundation
import os

enum Log {
    static let subsystem = "com.truefs.app"

    static let window = Logger(subsystem: subsystem, category: "window")
    static let screen = Logger(subsystem: subsystem, category: "screen")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let ax = Logger(subsystem: subsystem, category: "accessibility")
    static let app = Logger(subsystem: subsystem, category: "app")
}

/// Compact rect formatting so log lines stay readable.
extension CGRect {
    var short: String {
        String(format: "(%.0f, %.0f, %.0f×%.0f)", origin.x, origin.y, width, height)
    }
}
