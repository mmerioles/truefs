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

    /// Entitlements scoped to the vendor's Apple team. An app carrying these
    /// can only be signed by that team: re-signed by anyone else, launchd
    /// rejects it outright (POSIX 163, "Launchd job spawn failed") and the app
    /// simply will not open. Discord and Slack are in this category.
    ///
    /// Detecting this up front matters — the alternative is finding out by
    /// breaking someone's app.
    private static let teamScopedEntitlements = [
        "com.apple.application-identifier",
        "keychain-access-groups",
        "com.apple.developer.team-identifier",
    ]

    static func hasTeamScopedEntitlements(_ appURL: URL) -> Bool {
        let dumped = (try? runTool(
            "/usr/bin/codesign", ["-d", "--entitlements", ":-", "--xml", appURL.path])) ?? ""
        return teamScopedEntitlements.contains { dumped.contains($0) }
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
        guard !hasTeamScopedEntitlements(appURL) else {
            return .failed("""
                \(name) is signed with entitlements tied to its developer's Apple \
                team, so only they can sign it. Re-signed by anyone else, macOS \
                refuses to launch it at all.

                \(name) has not been touched. Apps like Discord, Slack and Chrome \
                work this way. Use Fallback Mode for those.
                """)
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
        signPreservingEntitlements(appURL, allowInjection: true)

        // 3. Verify rather than assume. Some apps refuse to be re-signed, and
        //    a half-prepared app is much worse than an honest failure now.
        //
        //    The bar is "can this app load our payload", not "is the runtime
        //    off": a Hardened Runtime app with the two injection exceptions is
        //    exactly what we want, and is safer than one with no runtime.
        let flags = signingFlags(appURL)
        let injectable = hasInjectionEntitlements(appURL) || !flags.contains("runtime")
        if !injectable || flags.contains("library-validation") {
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

        // 4. The flags check alone is NOT enough. An app can come out of
        //    re-signing with the right flags and still be unlaunchable, because
        //    its nested helpers ended up signed inconsistently with the outer
        //    bundle. That is exactly how Discord got bricked: flags looked
        //    correct, the app would not start. A strict deep verify catches it.
        let verification = (try? runTool(
            "/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path])) ?? ""
        if !verification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            restore(appURL, silent: true)
            Log.app.error("Deep verify failed for \(name, privacy: .public): \(verification, privacy: .public)")
            return .failed("""
                \(name) did not survive re-signing and would not have launched, \
                so it has been put back exactly as it was. Apps built on Electron \
                (Discord, Slack, Notion) often refuse this.
                """)
        }

        // 5. Make LaunchServices notice the new Info.plist immediately.
        _ = try? runTool(lsregisterPath, ["-f", appURL.path])

        Log.app.info("Prepared \(name, privacy: .public)")
        return .success
    }

    /// Prepares an app and then proves it still starts.
    ///
    /// Signature checks are not enough: a re-signed app can pass
    /// `codesign --verify --deep --strict` and still be refused by launchd.
    /// The only trustworthy check is launching it, so do that, and put the
    /// original back if it does not come up.
    static func prepareAndVerifyLaunch(_ appURL: URL) async -> Result {
        let name = appURL.deletingPathExtension().lastPathComponent

        let result = prepare(appURL)
        guard case .success = result else { return result }

        // The add-on is only loaded at launch, so an app that is already
        // running has to be restarted. Without this, openApplication just
        // activates the existing process, the add-on never loads, and the
        // test below passes on a process that cannot actually do anything.
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleURL?.standardizedFileURL == appURL.standardizedFileURL && !$0.isTerminated
        }) {
            Log.app.info("Restarting \(name, privacy: .public) so the add-on loads")
            running.terminate()
            for _ in 0..<20 {
                if running.isTerminated { break }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if !running.isTerminated { running.forceTerminate() }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        // Launch without stealing focus.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false

        do {
            try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        } catch {
            restore(appURL, silent: true)
            Log.app.error("Test launch of \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return .failed("""
                \(name) would not start after being set up, so it has been put \
                back exactly as it was and is safe to use.
                """)
        }

        // Launching can "succeed" and the process still die immediately, so
        // confirm it is genuinely alive a moment later.
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        let running = NSWorkspace.shared.runningApplications.first {
            $0.bundleURL?.standardizedFileURL == appURL.standardizedFileURL && !$0.isTerminated
        }
        guard let running else {
            restore(appURL, silent: true)
            return .failed("""
                \(name) started and then quit immediately after being set up, so \
                it has been put back exactly as it was and is safe to use.
                """)
        }

        // Being alive is not the same as being set up. Ask the add-on to
        // answer: if it is not loaded, the hotkey would silently do nothing
        // and the user would be told everything was fine.
        guard await addOnResponds(pid: running.processIdentifier) else {
            restore(appURL, silent: true)
            return .failed("""
                \(name) starts, but the truefs add-on didn't load into it, so \
                ⌥⌘F would do nothing. It has been put back exactly as it was.
                """)
        }

        return .success
    }

    /// Pings the add-on inside a running app and waits briefly for its reply.
    /// Uses the restore message, which is harmless when nothing is fullscreen.
    private static func addOnResponds(pid: pid_t) async -> Bool {
        let center = DistributedNotificationCenter.default()
        var replied = false

        let observer = center.addObserver(
            forName: Notification.Name("com.truefs.ack"), object: nil, queue: .main
        ) { note in
            if (note.userInfo?["pid"] as? String).flatMap(pid_t.init) == pid { replied = true }
        }
        defer { center.removeObserver(observer) }

        center.postNotificationName(
            Notification.Name("com.truefs.restore"), object: nil,
            userInfo: ["pid": String(pid)], deliverImmediately: true)

        for _ in 0..<10 {
            if replied { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return replied
    }

    /// Puts the original app back.
    ///
    /// Order is critical and was got wrong once, destroying an app: the copy
    /// is staged alongside the target and only swapped in once it exists, and
    /// the backup is only deleted after the restored app is verified in place.
    /// Never delete the only good copy before a replacement is confirmed.
    @discardableResult
    static func restore(_ appURL: URL, silent: Bool = false) -> Result {
        let name = appURL.deletingPathExtension().lastPathComponent
        let backup = backupDirectory.appendingPathComponent(appURL.lastPathComponent)

        guard FileManager.default.fileExists(atPath: backup.path) else {
            return .failed("No backup of \(name) to restore, so nothing was changed.")
        }

        // Stage first, next to the target so the move is on one volume.
        let staged = appURL.deletingLastPathComponent()
            .appendingPathComponent(".truefs-restoring-\(appURL.lastPathComponent)")
        try? FileManager.default.removeItem(at: staged)

        do {
            try runTool("/usr/bin/ditto", [backup.path, staged.path])
        } catch {
            return .failed("Could not stage the restore of \(name); it was left as it is.")
        }
        guard FileManager.default.fileExists(atPath: staged.path) else {
            return .failed("Could not stage the restore of \(name); it was left as it is.")
        }

        // Only now is it safe to remove the modified app.
        try? FileManager.default.removeItem(at: appURL)
        do {
            try FileManager.default.moveItem(at: staged, to: appURL)
        } catch {
            // Last-ditch: put the staged copy back by name so the app is not lost.
            _ = try? runTool("/usr/bin/ditto", [staged.path, appURL.path])
            try? FileManager.default.removeItem(at: staged)
        }

        guard FileManager.default.fileExists(atPath: appURL.path) else {
            return .failed("Restore of \(name) failed. The backup is still at \(backup.path).")
        }

        // Verified in place — only now discard the backup.
        try? FileManager.default.removeItem(at: backup)
        _ = try? runTool(lsregisterPath, ["-f", appURL.path])
        if !silent { Log.app.info("Restored \(name, privacy: .public)") }
        return .success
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
    ///
    /// Each item keeps its own entitlements. Dropping them is not cosmetic:
    /// Electron/Chromium helpers carry `allow-jit` and
    /// `allow-unsigned-executable-memory`, and a renderer re-signed without
    /// those cannot allocate executable memory, so the app dies at launch with
    /// no useful error. That is precisely how Discord got bricked.
    private static func signNestedCode(in appURL: URL) {
        let extensions: Set<String> = ["app", "framework", "xpc", "appex", "dylib"]
        let contents = appURL.appendingPathComponent("Contents")
        guard let walker = FileManager.default.enumerator(
            at: contents, includingPropertiesForKeys: nil) else { return }

        var nested: [URL] = []
        for case let url as URL in walker where extensions.contains(url.pathExtension) {
            nested.append(url)
        }
        // Deepest first, so inner code is signed before its container.
        for url in nested.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            signPreservingEntitlements(url)
        }
    }

    /// Entitlements that let a Hardened Runtime app load our payload.
    ///
    /// The naive approach — strip the Hardened Runtime — is wrong. Apps that
    /// need `allow-jit` and friends must keep the runtime, and codesign
    /// re-enables it anyway when those entitlements are present. Rather than
    /// fight that, keep the app's protection exactly as the vendor shipped it
    /// and add only the two exceptions that permit injection.
    private static let injectionEntitlements = [
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.allow-dyld-environment-variables",
    ]

    /// Re-signs one item, carrying its existing entitlements across.
    /// - Parameter allowInjection: add the two exceptions above. Only the main
    ///   bundle needs them; helpers keep exactly what they shipped with.
    private static func signPreservingEntitlements(_ url: URL, allowInjection: Bool = false) {
        var arguments = ["--force", "--sign", "-"]

        let dumped = (try? runTool(
            "/usr/bin/codesign", ["-d", "--entitlements", ":-", "--xml", url.path])) ?? ""

        var entitlements: [String: Any] = [:]
        if let start = dumped.range(of: "<?xml"),
           let data = String(dumped[start.lowerBound...]).data(using: .utf8),
           let parsed = try? PropertyListSerialization.propertyList(
            from: data, format: nil) as? [String: Any] {
            entitlements = parsed
        }

        if allowInjection {
            for key in injectionEntitlements { entitlements[key] = true }
        }

        var temporaryFile: URL?
        if !entitlements.isEmpty,
           let data = try? PropertyListSerialization.data(
            fromPropertyList: entitlements, format: .xml, options: 0) {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("truefs-ent-\(UUID().uuidString).plist")
            if (try? data.write(to: file)) != nil {
                arguments += ["--entitlements", file.path]
                temporaryFile = file
            }
        }

        // Keep the Hardened Runtime if the app shipped with it: the exceptions
        // above are what make injection possible, not the absence of runtime.
        if signingFlags(url).contains("runtime") {
            arguments += ["--options", "runtime"]
        }

        arguments.append(url.path)
        _ = try? runTool("/usr/bin/codesign", arguments)
        if let temporaryFile { try? FileManager.default.removeItem(at: temporaryFile) }
    }

    private static func hasInjectionEntitlements(_ url: URL) -> Bool {
        let dumped = (try? runTool(
            "/usr/bin/codesign", ["-d", "--entitlements", ":-", "--xml", url.path])) ?? ""
        return injectionEntitlements.allSatisfy { dumped.contains($0) }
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
