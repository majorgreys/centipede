import Foundation

/// Version string for `centipede --version`. A CLI embedded in an app bundle
/// (`X.app/Contents/Helpers/centipede`, reached directly or through a symlink)
/// reports the app's `CFBundleShortVersionString`; any other build is "dev".
public enum CLIVersion {
    public static let dev = "dev"

    /// The app bundle root when `path` lies in `X.app/Contents/Helpers/`.
    public static func appBundle(containingHelperAt path: String) -> URL? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let parts = url.pathComponents
        guard parts.count >= 5 else { return nil }
        // .../X.app/Contents/Helpers/<exe>
        let i = parts.count - 4
        guard parts[i].hasSuffix(".app"), parts[i + 1] == "Contents", parts[i + 2] == "Helpers" else {
            return nil
        }
        return url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Pure: resolved executable path -> version, reading the app's Info.plist.
    public static func version(forExecutableAt resolvedPath: String) -> String {
        guard let app = appBundle(containingHelperAt: resolvedPath) else { return dev }
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = obj as? [String: Any],
              let v = dict["CFBundleShortVersionString"] as? String, !v.isEmpty
        else { return dev }
        return v
    }

    /// This process's version: resolve its own path through symlinks first.
    public static func current() -> String {
        let raw = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        let resolved = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
        return version(forExecutableAt: resolved)
    }
}
