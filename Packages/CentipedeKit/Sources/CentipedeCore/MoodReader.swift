import Foundation

/// Reads mood prompt files: `<directory>/<name>.md` (Centipede's is
/// `CentipedePaths.moodsDir`).
public struct MoodReader: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// Returns the content of the named mood file, or nil if it doesn't exist.
    public func read(name: String) -> String? {
        let file = directory.appendingPathComponent("\(name).md")
        return try? String(contentsOf: file, encoding: .utf8)
    }

    /// Lists available mood names (file stems in the moods directory).
    public func availableNames() -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items
            .filter { $0.pathExtension == "md" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }
}
