//
//  AppSetup.swift
//  truefs
//
//  Sets an app up for true fullscreen, permanently, from inside truefs.
//
//  The payload has to be loaded when the target app starts. Two ways to
//  arrange that were possible; only one is persistent:
//
//    * DYLD_INSERT_LIBRARIES at launch — works, but only for that one launch,
//      so the app must always be started through a wrapper. macOS also blocks
//      `launchctl setenv DYLD_INSERT_LIBRARIES` session-wide, so there is no
//      global version of this.
//
//    * LSEnvironment in the app's own Info.plist — LaunchServices applies it
//      every time the app starts, however it is started: Dock, Spotlight,
//      Finder, login item. Set once, works forever.
//
//  This uses LSEnvironment. Setup is a one-off, and afterwards the app is a
//  normal app the user launches normally.
//

import AppKit

@MainActor
enum AppSetup {

    enum Result {
        case success
        case failed(String)
    }

    // MARK: - Locations

    /// Where the payload lives once installed.
    ///
    /// Deliberately NOT inside truefs.app: the path is baked into every
    /// prepared app's Info.plist, so it has to stay valid even if truefs.app
    /// is moved, renamed or replaced by a new version.
    static var payloadURL: URL {
        supportDirectory.appendingPathComponent("truefs-inject.dylib")
    }

    static var backupDirectory: URL {
        supportDirectory.appendingPathComponent("backups", isDirectory: true)
    }

    private static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("truefs", isDirectory: true)
    }

    /// Copies the payload out of our bundle into its stable home. Called at
    /// launch so an upgraded truefs refreshes it for already-prepared apps.
    static func installPayload() {
        guard let bundled = Bundle.main.url(forResource: "truefs-inject", withExtension: "dylib") else {
            Log.app.error("Payload missing from the app bundle")
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: supportDirectory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: payloadURL.path) {
                try FileManager.default.removeItem(at: payloadURL)
            }
            try FileManager.default.copyItem(at: bundled, to: payloadURL)
        } catch {
            Log.app.error("Could not install payload: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Queries

    static func isPrepared(_ appURL: URL) -> Bool {
        guard let info = NSDictionary(contentsOf: infoPlistURL(appURL)),
              let env = info["LSEnvironment"] as? [String: Any],
              let inserted = env["DYLD_INSERT_LIBRARIES"] as? String else { return false }
        return inserted.contains("truefs-inject.dylib")
    }

    /// Apps on the sealed system volume can never be re-signed.
    static func isSystemApp(_ appURL: URL) -> Bool {
        appURL.path.hasPrefix("/System/")
    }

    static func preparedApps() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: backupDirectory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "app" } ?? []
    }

    // MARK: - Setup

    static func prepare(_ appURL: URL) -> Result {
        let name = appURL.deletingPathExtension().lastPathComponent

        guard !isSystemApp(appURL) else {
            return .failed("\(name) is a macOS system app. Those live on a sealed volume and cannot be modified.")
        }
        guard FileManager.default.isWritableFile(atPath: appURL.path) else {
            return .failed("\(name) is not writable. Copy it to /Applications and try again.")
        }
        guard FileManager.default.fileExists(atPath: payloadURL.path) else {
            return .failed("truefs payload is missing. Reinstall truefs.")
        }

        // Back up before touching anything, so a failure is always undoable.
        do {
            try FileManager.default.createDirectory(
                at: backupDirectory, withIntermediateDirectories: true)
            let backup = backupDirectory.appendingPathComponent(appURL.lastPathComponent)
            if !FileManager.default.fileExists(atPath: backup.path) {
                try runTool("/usr/bin/ditto", [appURL.path, backup.path])
            }
        } catch {
            return .failed("Could not back up \(name): \(error.localizedDescription)")
        }

        // 1. Tell LaunchServices to load the payload on every future launch.
        guard addLaunchEnvironment(to: appURL) else {
            restore(appURL, silent: true)
            return .failed("Could not update \(name)'s Info.plist.")
        }

        // 2. Re-sign. Editing Info.plist invalidates the signature, and the
        //    Hardened Runtime + library validation would block the payload
        //    anyway, so both have to go.
        signNestedCode(in: appURL)
        _ = try? runTool("/usr/bin/codesign", ["--force", "--sign", "-", appURL.path])

        // 3. Verify rather than assume. Some apps (Chrome and friends) refuse
        //    to be re-signed, and a half-prepared app that silently does
        //    nothing later is much worse than an honest failure now.
        let flags = signingFlags(appURL)
        if flags.contains("runtime") || flags.contains("library-validation") {
            restore(appURL, silent: true)
            return .failed("""
                \(name) refuses to be modified — macOS keeps it locked down \
                (\(flags)). It has been left exactly as it was. Some apps, \
                including Chrome, cannot be set up.
                """)
        }
        if !isPrepared(appURL) {
            restore(appURL, silent: true)
            return .failed("\(name) could not be set up. It has been left exactly as it was.")
        }

        // 4. Make LaunchServices notice the new Info.plist immediately.
        _ = try? runTool(lsregisterPath, ["-f", appURL.path])

        Log.app.info("Prepared \(name, privacy: .public)")
        return .success
    }

    @discardableResult
    static func restore(_ appURL: URL, silent: Bool = false) -> Result {
        let name = appURL.deletingPathExtension().lastPathComponent
        let backup = backupDirectory.appendingPathComponent(appURL.lastPathComponent)

        guard FileManager.default.fileExists(atPath: backup.path) else {
            return .failed("No backup of \(name) to restore.")
        }
        do {
            try? FileManager.default.removeItem(at: appURL)
            try runTool("/usr/bin/ditto", [backup.path, appURL.path])
            try? FileManager.default.removeItem(at: backup)
            _ = try? runTool(lsregisterPath, ["-f", appURL.path])
            if !silent { Log.app.info("Restored \(name, privacy: .public)") }
            return .success
        } catch {
            return .failed("Could not restore \(name): \(error.localizedDescription)")
        }
    }

    /// Restores every app we have a backup for. Used on uninstall.
    static func restoreAll() {
        for backup in preparedApps() {
            let target = URL(fileURLWithPath: "/Applications")
                .appendingPathComponent(backup.lastPathComponent)
            if FileManager.default.fileExists(atPath: target.path) {
                restore(target, silent: true)
            }
        }
    }

    // MARK: - Plumbing

    private static func infoPlistURL(_ appURL: URL) -> URL {
        appURL.appendingPathComponent("Contents/Info.plist")
    }

    private static func addLaunchEnvironment(to appURL: URL) -> Bool {
        let url = infoPlistURL(appURL)
        guard let data = try? Data(contentsOf: url),
              var plist = try? PropertyListSerialization.propertyList(
                from: data, format: nil) as? [String: Any] else { return false }

        var environment = plist["LSEnvironment"] as? [String: Any] ?? [:]
        environment["DYLD_INSERT_LIBRARIES"] = payloadURL.path
        plist["LSEnvironment"] = environment

        guard let out = try? PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0) else { return false }
        return (try? out.write(to: url)) != nil
    }

    /// Nested code must be signed before the bundle containing it.
    private static func signNestedCode(in appURL: URL) {
        let extensions: Set<String> = ["app", "framework", "xpc", "appex", "dylib"]
        let contents = appURL.appendingPathComponent("Contents")
        guard let walker = FileManager.default.enumerator(
            at: contents, includingPropertiesForKeys: nil) else { return }

        var nested: [URL] = []
        for case let url as URL in walker where extensions.contains(url.pathExtension) {
            nested.append(url)
        }
        // Deepest first.
        for url in nested.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            _ = try? runTool("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
        }
    }

    private static func signingFlags(_ appURL: URL) -> String {
        let output = (try? runTool("/usr/bin/codesign", ["-dv", appURL.path])) ?? ""
        guard let range = output.range(of: "flags=[^ \n]*", options: .regularExpression) else {
            return "unknown"
        }
        return String(output[range])
    }

    private static let lsregisterPath =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    @discardableResult
    private static func runTool(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
