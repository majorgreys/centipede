import Foundation
import CentipedeCore

extension Hub {
    public func mood(name: String) async throws -> MoodText {
        let reader = MoodReader(directory: configDir.appendingPathComponent("moods", isDirectory: true))
        // A mood is a file stem; never let a name walk out of the moods dir.
        if !name.contains("/"), name != "..", let content = reader.read(name: name) {
            return MoodText(prompt: content)
        }
        let available = reader.availableNames()
        let list = available.isEmpty ? "(none)" : available.joined(separator: ", ")
        throw HubError(.notFound, "Mood '\(name)' not found. Available moods: \(list)")
    }
}
