import Foundation

/// The app's version from its Info.plist, which `make publish` sets
/// (`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`). Never type a version
/// into the code: it goes stale at the next release.
enum AppVersion {
    /// `CFBundleShortVersionString`, like "0.1.1"; "dev" when missing.
    static var short: String { string("CFBundleShortVersionString") ?? "dev" }

    /// "0.1.1 (17)": the version and, when there is one, the build number.
    static var display: String {
        guard let build = string("CFBundleVersion") else { return short }
        return "\(short) (\(build))"
    }

    private static func string(_ key: String, in bundle: Bundle = .main) -> String? {
        guard let v = bundle.infoDictionary?[key] as? String, !v.isEmpty else { return nil }
        return v
    }
}
