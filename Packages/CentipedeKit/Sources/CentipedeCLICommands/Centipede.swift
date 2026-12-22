import ArgumentParser
import CentipedeCore
import Foundation

// MARK: - Root command

public struct Centipede: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "centipede",
        abstract: "Control Roon from the command line.",
        discussion: """
            Every subcommand talks to the running Centipede app (its embedded
            hub), which holds the Roon connection. If the app isn't running
            the command prints a message and exits 69. `--version`,
            `completions` and `skill` work without it.

            By default each subcommand prints JSON to stdout and exits 0
            silently for write commands; pass --pretty on the few read
            commands that support it for human-friendly tabular output.
            `ask` prints text; pass --json for JSON.
            """,
        version: CLIVersion.current(),
        subcommands: [
            // Now playing (most-used, kept flat).
            NowPlayingCmd.self,

            // Transport.
            PauseCmd.self,
            ResumeCmd.self,
            NextCmd.self,
            PreviousCmd.self,
            Seek.self,

            // Volume.
            Volume.self,
            Mute.self,

            // Playback mode.
            RepeatCmd.self,
            ShuffleCmd.self,
            AutoRadio.self,

            // Search / browse / play.
            PlayCmd.self,
            AskCmd.self,
            Search.self,
            Mood.self,
            Listens.self,
            Image.self,
            Playlists.self,
            Browse.self,

            // Grouped subcommands.
            ZoneCmd.self,
            Queue.self,
            History.self,
            Library.self,
            HQPlayer.self,

            // Shell integration.
            Completions.self,
            SkillCmd.self,
        ]
    )

    public init() {}
}
