//
//  Injector.swift
//  truefs
//
//  Runs truefs.js inside the target app using frida-inject.
//
//  This is the article's approach: attach to the app that is already running
//  and toggle its window from the inside. Nothing on disk is ever modified, so
//  no app can be broken and there is nothing to undo.
//
//  It needs two things:
//    * SIP disabled — task_for_pid is refused for Hardened Runtime apps
//      otherwise, which is every app worth using.
//    * root — task_for_pid needs it even with SIP off.
//

import AppKit

@MainActor
enum Injector {

    enum Result {
        case success
        case needsSIPDisabled
        case needsPassword
        case failed(String)
    }

    // MARK: - Environment

    /// frida-inject and the script both ship inside the app bundle.
    static var fridaURL: URL? { Bundle.main.url(forResource: "frida-inject", withExtension: nil) }
    static var scriptURL: URL? { Bundle.main.url(forResource: "truefs", withExtension: "js") }

    /// True when SIP is off. Cached: it cannot change without a reboot.
    static let isSIPDisabled: Bool = {
        let output = (try? run("/usr/bin/csrutil", ["status"])) ?? ""
        return output.lowercased().contains("disabled")
    }()

    /// True when we can sudo without a password prompt. A GUI app cannot type
    /// one, so this has to be arranged once up front.
    static var canSudoSilently: Bool {
        guard let frida = fridaURL else { return false }
        let output = (try? run("/usr/bin/sudo", ["-n", frida.path, "--version"])) ?? ""
        return !output.lowercased().contains("password")
    }

    // MARK: - Toggle

    static func toggle(pid: pid_t) -> Result {
        guard let frida = fridaURL, let script = scriptURL else {
            return .failed("truefs is missing frida-inject. Reinstall it.")
        }
        guard isSIPDisabled else { return .needsSIPDisabled }

        let output = (try? run("/usr/bin/sudo",
                               ["-n", frida.path, "-p", String(pid), "-s", script.path, "-e"])) ?? ""

        if output.lowercased().contains("password") { return .needsPassword }

        // frida prints its failures; anything mentioning the process is fatal.
        let lower = output.lowercased()
        if lower.contains("unable to") || lower.contains("failed to attach") {
            Log.window.error("frida: \(output, privacy: .public)")
            return .failed(firstMeaningfulLine(output))
        }

        Log.window.info("Toggled [pid \(pid)]")
        return .success
    }

    // MARK: - Passwordless setup

    /// Writes a sudoers rule so the hotkey does not need a password every time.
    /// Scoped to this one binary, not a blanket NOPASSWD.
    static func installSudoersRule() -> Result {
        guard let frida = fridaURL else { return .failed("frida-inject is missing.") }

        let user = NSUserName()
        let rule = "\(user) ALL=(root) NOPASSWD: \(frida.path)\n"
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("truefs-sudoers")
        guard (try? rule.write(to: temporary, atomically: true, encoding: .utf8)) != nil else {
            return .failed("Could not stage the rule.")
        }

        // One admin prompt, via the standard macOS authorisation dialog.
        let command = "install -m 0440 -o root -g wheel '\(temporary.path)' /etc/sudoers.d/truefs"
        let script = "do shell script \"\(command)\" with administrator privileges"

        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        try? FileManager.default.removeItem(at: temporary)

        if let error {
            let message = error[NSAppleScript.errorMessage] as? String ?? "cancelled"
            return .failed(message)
        }
        return .success
    }

    static func removeSudoersRule() {
        let script = "do shell script \"rm -f /etc/sudoers.d/truefs\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
    }

    static var hasSudoersRule: Bool {
        FileManager.default.fileExists(atPath: "/etc/sudoers.d/truefs")
    }

    // MARK: - Plumbing

    private static func firstMeaningfulLine(_ output: String) -> String {
        output
            .split(separator: "\n")
            .map(String.init)
            .first { !$0.contains("tcgetattr") && !$0.isEmpty }
            ?? "Injection failed."
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
