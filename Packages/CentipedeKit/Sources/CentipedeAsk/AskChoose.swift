import Foundation
import CentipedeCore
import CentipedeHub

/// What a pick names, so Centipede knows how to find it in Roon.
public enum AskPickKind: String, Sendable, CaseIterable {
    case album, track, artist, playlist
}

/// One thing the model chose to play, and how.
public struct AskPick: Sendable, Equatable {
    public var kind: AskPickKind
    /// Exact title; the artist's name for an `artist` pick.
    public var title: String
    /// Nil for an artist or playlist pick.
    public var artist: String?
    public var action: PlayAction

    public init(kind: AskPickKind, title: String, artist: String?, action: PlayAction) {
        self.kind = kind; self.title = title; self.artist = artist; self.action = action
    }
}

/// The model's answer: what to play, in order, and one sentence for the user.
public struct AskPicks: Sendable, Equatable {
    public var picks: [AskPick]
    public var reply: String

    public init(picks: [AskPick], reply: String) {
        self.picks = picks; self.reply = reply
    }
}

/// A `choose` call that breaks a rule. The message goes back to the model.
public struct AskChooseError: Error, Equatable {
    public let message: String
}

/// The tool that ends an ask. Only the ask offers it; it is not in the catalog.
public enum AskChoose {
    public static let name = "choose"
    public static let maxPicks = 25
    /// Of the picks, those whose kind isn't `track`.
    public static let maxOtherPicks = 5
    public static let maxTitle = 200
    public static let maxReply = 300

    public static let spec = ToolSpec(
        name: name,
        description: "Finish: say what to play and how. Call it once.",
        parameters: .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array([.string("picks"), .string("reply")]),
            "properties": .object([
                "picks": .object([
                    "type": .string("array"),
                    "description": .string("0 to 25 picks in play order: up to 25 tracks, at most 5 of any other kind. Empty when nothing fits."),
                    "items": .object([
                        "type": .string("object"), "additionalProperties": .bool(false),
                        "required": .array(["kind", "title", "artist", "action"].map { .string($0) }),
                        "properties": .object([
                            "kind": .object([
                                "type": .string("string"),
                                "enum": .array(AskPickKind.allCases.map { .string($0.rawValue) }),
                            ]),
                            "title": .object([
                                "type": .string("string"),
                                "description": .string("Exact album, track or playlist title, or the artist's name when kind is artist. No artist name or extra words in an album or track title."),
                            ]),
                            "artist": .object([
                                "type": .array([.string("string"), .string("null")]),
                                "description": .string("Artist of the album or track. Null for an artist or playlist pick."),
                            ]),
                            "action": .object([
                                "type": .string("string"),
                                "enum": .array(PlayAction.allCases.map { .string($0.rawValue) }),
                                "description": .string("play_now and start_radio only on the first pick. An artist pick only plays now or starts radio: to queue an artist, queue one of their albums."),
                            ]),
                        ]),
                    ]),
                ]),
                "reply": .object([
                    "type": .string("string"),
                    "description": .string("At most 300 characters: what ties the picks together, never their titles. Empty or a few words for one pick the user named."),
                ]),
            ]),
        ]),
        strict: true)

    /// The `choose` arguments as a checked choice. Titles and the reply are
    /// trimmed first.
    public static func parse(_ arguments: String) -> Result<AskPicks, AskChooseError> {
        let malformed = AskChooseError(message: "choose needs picks and a reply.")
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8)),
              let rawPicks = value["picks"]?.arrayValue,
              let rawReply = value["reply"]?.stringValue else { return .failure(malformed) }

        var picks: [AskPick] = []
        for raw in rawPicks {
            guard let kindText = raw["kind"]?.stringValue, let actionText = raw["action"]?.stringValue,
                  let titleText = raw["title"]?.stringValue else { return .failure(malformed) }
            guard let kind = AskPickKind(rawValue: kindText) else {
                return .failure(AskChooseError(message: "Unknown kind: \(kindText)."))
            }
            guard let action = PlayAction(rawValue: actionText) else {
                return .failure(AskChooseError(message: "Unknown action: \(actionText)."))
            }
            let title = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...maxTitle).contains(title.count) else {
                return .failure(AskChooseError(message: "Every pick needs a title of 1 to \(maxTitle) characters."))
            }
            let artist = raw["artist"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            picks.append(AskPick(kind: kind, title: title, artist: artist?.isEmpty == true ? nil : artist,
                                 action: action))
        }
        guard picks.count <= maxPicks, picks.filter({ $0.kind != .track }).count <= maxOtherPicks else {
            return .failure(AskChooseError(message: "At most \(maxPicks) picks, and at most \(maxOtherPicks) that aren't tracks."))
        }
        let startsPlayback: (AskPick) -> Bool = { $0.action == .playNow || $0.action == .startRadio }
        guard !picks.dropFirst().contains(where: startsPlayback) else {
            return .failure(AskChooseError(message: "play_now and start_radio only on the first pick."))
        }
        // Roon offers only Start Radio and Shuffle on an artist, so queueing one always fails.
        guard !picks.contains(where: { $0.kind == .artist && !startsPlayback($0) }) else {
            return .failure(AskChooseError(message: "An artist can only play_now or start_radio. To queue an artist, queue one of their albums."))
        }
        let reply = rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reply.count <= maxReply else {
            return .failure(AskChooseError(message: "The reply must be at most \(maxReply) characters."))
        }
        return .success(AskPicks(picks: picks, reply: reply))
    }
}
