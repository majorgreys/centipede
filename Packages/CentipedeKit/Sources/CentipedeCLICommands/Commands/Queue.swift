import ArgumentParser
import Foundation
import CentipedeHub

struct Queue: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "queue",
        abstract: "Inspect and play from the playback queue.",
        subcommands: [
            QueueShow.self,
            QueuePlay.self,
            QueuePlayBrowse.self,
        ]
    )
}

struct QueueShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "show",
        abstract: "Return the upcoming tracks in a zone's playback queue."
    )

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    @Option(name: .customLong("limit"), help: "Max queue items to return (default 100).")
    var limit: Int = 100

    func run() async throws {
        printJSON(try await hubClient().queue(zone: zoneId, limit: limit))
    }
}

struct QueuePlay: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "play",
        abstract: "Jump to a specific item already in the queue."
    )

    @Argument(help: "Queue item id returned by `queue show`.")
    var queueItemId: Int

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    func run() async throws {
        try await hubClient().playFromQueue(id: queueItemId, zone: zoneId)
    }
}

struct QueuePlayBrowse: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "play-browse",
        abstract: "Trigger playback for an item from `browse` / `playlists`."
    )

    @Argument(help: "Item key from a previous `browse` / `playlists` response.")
    var itemKey: String

    @Argument(help: "Session key from the same prior response.")
    var sessionKey: String

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    @Option(name: .customLong("action"), help: "Action: play_now | queue_next | add_to_queue | start_radio. Default play_now.")
    var action: String = "play_now"

    @Option(name: .customLong("hierarchy"), help: "Roon hierarchy used in the original browse. Default 'browse'.")
    var hierarchy: String = "browse"

    func run() async throws {
        let act = try parsePlayAction(action)
        let result = try await hubClient().play(PlayRequest(
            itemKey: itemKey,
            sessionKey: sessionKey,
            hierarchy: hierarchy,
            action: act,
            zone: zoneId
        ))
        printJSON(result)
    }
}
