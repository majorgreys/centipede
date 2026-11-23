import Foundation

/// Keeps `~/.local/bin/centipede` and `~/.local/bin/centipede-mcp` pointing at the
/// helpers embedded in this app (`Contents/Helpers/<name>`). Only ever creates
/// a missing link or retargets a link that points into some app's
/// `Contents/Helpers/`; a regular file (from `make install`) or an unrelated
/// symlink is left alone. Linking is all the app does with `centipede-mcp`: it
/// never launches it (Claude clients or the user do).
enum CLILinker {
    /// Executables in `Contents/Helpers/` that get a `~/.local/bin` link.
    static let helperNames = ["centipede", "centipede-mcp"]

    enum Action: Equatable { case create, replace, leave }

    static func action(at link: URL, target: URL, fileManager: FileManager = .default) -> Action {
        guard let dest = try? fileManager.destinationOfSymbolicLink(atPath: link.path) else {
            // Not a symlink: absent -> create; a regular file (or dir) -> leave.
            return fileManager.fileExists(atPath: link.path) ? .leave : .create
        }
        let resolved = URL(
            fileURLWithPath: dest,
            relativeTo: link.deletingLastPathComponent()
        ).standardizedFileURL
        if resolved.path == target.standardizedFileURL.path { return .leave }
        return isInsideAppHelpers(resolved) ? .replace : .leave
    }

    /// True when the path has `<something>.app/Contents/Helpers/` as a prefix segment run.
    static func isInsideAppHelpers(_ url: URL) -> Bool {
        let parts = url.pathComponents
        guard parts.count >= 4 else { return false }
        for i in 0..<(parts.count - 3) where parts[i].hasSuffix(".app")
            && parts[i + 1] == "Contents" && parts[i + 2] == "Helpers" {
            return true
        }
        return false
    }

    /// Creates or retargets the link when `action` says so; otherwise does nothing.
    /// The decision is re-made here (never trusted from a caller), a retarget is
    /// an atomic rename(2) of a temp symlink over the old link, and the state is
    /// re-checked right before the rename so a regular file that appeared in the
    /// meantime is never clobbered.
    @discardableResult
    static func apply(target: URL, at link: URL, fileManager: FileManager = .default) throws -> Action {
        let action = action(at: link, target: target, fileManager: fileManager)
        switch action {
        case .leave:
            return action
        case .create:
            try fileManager.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
            } catch let error as NSError where isFileExists(error) {
                return .leave  // a concurrent instance won the race
            }
            return action
        case .replace:
            let tmp = link.deletingLastPathComponent()
                .appendingPathComponent(".\(link.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
            try? fileManager.removeItem(at: tmp)
            try fileManager.createSymbolicLink(at: tmp, withDestinationURL: target)
            guard Self.action(at: link, target: target, fileManager: fileManager) == .replace else {
                try? fileManager.removeItem(at: tmp)
                return .leave
            }
            if rename(tmp.path, link.path) != 0 {
                let err = errno
                try? fileManager.removeItem(at: tmp)
                if err == EEXIST { return .leave }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
            }
            return action
        }
    }

    private static func isFileExists(_ error: NSError) -> Bool {
        (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST))
    }

    /// Only an installed app may own the link: running from /Applications or
    /// ~/Applications (directly), and not from a Gatekeeper translocation or a
    /// build directory, whose paths would dangle or churn.
    static func isEligibleInstallLocation(
        _ bundleURL: URL,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let url = bundleURL.standardizedFileURL
        guard !url.path.contains("/AppTranslocation/") else { return false }
        let parent = url.deletingLastPathComponent().path
        return parent == "/Applications"
            || parent == home.appendingPathComponent("Applications").standardizedFileURL.path
    }

    /// Launch hook: link `~/.local/bin/<name>` to this bundle's helper, for
    /// each of `helperNames`.
    static func linkOnLaunch(bundle: Bundle = .main) {
        guard isEligibleInstallLocation(bundle.bundleURL) else {
            appLog.info("CLI link skipped: not running from /Applications (\(bundle.bundleURL.path, privacy: .public))")
            return
        }
        let binDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin")
        linkHelpers(appURL: bundle.bundleURL, binDir: binDir)
    }

    /// Links `binDir/<name>` to `appURL/Contents/Helpers/<name>` for each of
    /// `helperNames`, each decided independently by `apply`. Returns what was
    /// done per name; a missing helper or a failed link is absent from the result.
    @discardableResult
    static func linkHelpers(
        appURL: URL, binDir: URL, fileManager: FileManager = .default
    ) -> [String: Action] {
        var done: [String: Action] = [:]
        for name in helperNames {
            let target = appURL.appendingPathComponent("Contents/Helpers/\(name)")
            guard fileManager.isExecutableFile(atPath: target.path) else {
                appLog.info("CLI link skipped: no helper at \(target.path, privacy: .public)")
                continue
            }
            let link = binDir.appendingPathComponent(name)
            do {
                let action = try apply(target: target, at: link, fileManager: fileManager)
                done[name] = action
                if action == .leave {
                    appLog.info("CLI link left as is: \(link.path, privacy: .public)")
                } else {
                    appLog.notice("CLI link \(String(describing: action), privacy: .public): \(link.path, privacy: .public)")
                }
            } catch {
                appLog.error("CLI link failed for \(link.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return done
    }
}
