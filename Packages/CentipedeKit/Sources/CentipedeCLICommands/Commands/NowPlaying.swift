import ArgumentParser
import CentipedeHub
import Foundation

struct NowPlayingCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "now-playing",
        abstract: "Print the currently playing track in a zone."
    )

    @Option(name: .customLong("zone-id"), help: "Zone id. Defaults to selected zone.")
    var zoneId: String?

    @Flag(name: .customLong("pretty"), help: "Print a human-friendly summary instead of JSON.")
    var pretty: Bool = false

    func run() async throws {
        let np = try await hubClient().nowPlaying(zone: zoneId)
        guard pretty else {
            printJSON(np)
            return
        }
        emit("Zone: \(np.zone) [\(np.state)]")
        if np.track.isEmpty {
            emit("(nothing playing)")
        } else {
            emit("Track:  \(np.track)")
            if !np.artist.isEmpty { emit("Artist: \(np.artist)") }
            if !np.album.isEmpty { emit("Album:  \(np.album)") }
            if np.lengthSec > 0 {
                emit("Time:   \(format(seconds: np.positionSec)) / \(format(seconds: np.lengthSec))")
            }
        }
    }

    private func format(seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct Image: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "image",
        abstract: "Fetch album art for an image key. Defaults to base64-encoded JSON; use --out to write raw bytes to a file."
    )

    @Argument(help: "Image key (from now-playing's image_key).")
    var imageKey: String

    @Option(name: .customLong("scale"), help: "Image size: small | medium | large.")
    var scale: String

    @Option(name: .customLong("out"), help: "Write raw JPEG bytes to this file path instead of base64 JSON.")
    var out: String?

    private struct Output: Encodable {
        let dataBase64: String
        let contentType: String
        enum CodingKeys: String, CodingKey { case dataBase64 = "data_base64", contentType = "content_type" }
    }

    func run() async throws {
        // The hub sizes images by pixels: small/medium map to a width, large
        // is the Core's own full-size image.
        let width: Int?
        switch scale {
        case "small": width = 120
        case "medium": width = 240
        case "large": width = nil
        default: throw CLIError.message("Invalid scale '\(scale)'. Allowed: small, medium, large.")
        }
        let data = try await hubClient().image(key: imageKey, width: width, height: nil, format: .jpeg)
        if let out {
            let url = URL(fileURLWithPath: out)
            try data.write(to: url, options: .atomic)
            warn("Wrote \(data.count) bytes to \(url.path)")
            return
        }
        printJSON(Output(dataBase64: data.base64EncodedString(), contentType: "image/jpeg"))
    }
}
