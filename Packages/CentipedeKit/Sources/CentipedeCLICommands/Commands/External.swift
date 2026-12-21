import ArgumentParser
import Foundation
import CentipedeHub

struct Mood: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mood",
        abstract: "Print the prompt from a named mood file (~/.config/centipede/moods/<name>.md)."
    )

    @Argument(help: "Name of the mood (filename without .md extension).")
    var name: String

    func run() async throws {
        // The MCP tool returns {"prompt": "..."}; CLI prints raw text so
        // shell pipelines (`centipede mood late-night | claude`)
        // work without further parsing.
        emit(try await hubClient().mood(name: name).prompt)
    }
}
