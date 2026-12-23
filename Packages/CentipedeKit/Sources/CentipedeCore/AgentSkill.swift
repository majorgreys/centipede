import Foundation

/// The agent skill (a Claude Code `SKILL.md`) that teaches an AI agent to drive
/// the `centipede` CLI. The text ships inside the binary so `centipede skill
/// install` works wherever the CLI is installed, including the copy embedded
/// in Centipede.app.
public enum AgentSkill {

    public enum Outcome: Equatable, Sendable { case created, updated, unchanged }

    public struct InstallResult: Equatable, Sendable {
        public let path: URL
        public let outcome: Outcome
    }

    /// `~/.claude/skills/centipede`, where Claude Code looks for personal skills.
    public static func defaultDirectory(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home.appendingPathComponent(".claude/skills/centipede", isDirectory: true)
    }

    /// Writes `SKILL.md` into `directory` (created if needed). Rewrites an
    /// existing copy only when its text differs, so reinstalling is a no-op.
    @discardableResult
    public static func install(into directory: URL = defaultDirectory()) throws -> InstallResult {
        let fm = FileManager.default
        let file = directory.appendingPathComponent("SKILL.md")
        let existing = try? String(contentsOf: file, encoding: .utf8)
        if existing == markdown { return InstallResult(path: file, outcome: .unchanged) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(markdown.utf8).write(to: file, options: .atomic)
        return InstallResult(path: file, outcome: existing == nil ? .created : .updated)
    }

    public static let markdown = #"""
    ---
    name: centipede
    description: Control and query Roon music playback with the `centipede` CLI — what's playing, play/pause/skip, search and play music, queue, zones, volume, listening history, local library, ListenBrainz/Last.fm listening stats and HQPlayer. Use whenever the user asks about or wants to change the music playing through Roon, e.g. "what's playing", "play some Boards of Canada", "skip this", "turn it down", "what did I listen to today".
    ---

    # centipede — Roon from the command line

    `centipede` controls Roon through the Centipede menubar app, which holds the one
    Roon connection on this Mac. The app must be running. Every command prints JSON
    to stdout; write commands print nothing and exit 0 on success. Errors go to
    stderr with a non-zero exit code.

    ## Ground rules

    - **Playback is audible.** Anything that changes what's playing (play, pause,
      resume, next, previous, seek, queue play, volume, mute, shuffle, repeat,
      auto-radio, zone transfer/group) affects a room someone may be listening in.
      Do it when the user asked for that change; if the request is ambiguous, ask
      first. Read commands are always safe.
    - Look before acting: `centipede now-playing` and `centipede zone list` first, so
      you act on the right zone and describe the change accurately.
    - Some outputs are fixed-volume (e.g. HQPlayer feeding a DAC): `volume` may be
      rejected or meaningless there. Don't change volume unless the user asks;
      use `centipede hqplayer volume` only for HQPlayer's own level.
    - Commands default to the selected zone; pass `--zone-id <id>` (from
      `zone list`) to target another one.

    ## Reading state

    ```bash
    centipede now-playing                 # track, artist, album, position, state, zone
    centipede zone list                   # zones, outputs, playback state, volume
    centipede queue show                  # upcoming tracks with queue_item_id
    centipede history recent              # recent track changes (newest first)
    centipede history today
    centipede history artist "<name>"     # also: history album "<name>"
    centipede history last --track "<title>"      # or --album "<title>"
    centipede library stats               # local library cache
    centipede library search "<text>"     # also: library artist, library album, library random
    centipede image <image_key> --scale large --out cover.jpg   # small | medium | large
    ```

    ## Finding and playing music

    ```bash
    centipede search "kid a"              # artists / albums / tracks, no playback
    centipede play "Kid A"                # search and play the top match now
    centipede play "Kid A" --action queue_next     # or add_to_queue, start_radio
    centipede play "White Rabbit" --kind track --artist "Jefferson Airplane"   # that track or nothing
    centipede playlists                   # saved playlists
    centipede browse --hierarchy genres   # browse, internet_radio, playlists, genres
    centipede browse --item-key <key> --session-key <session>   # drill in from a previous result
    centipede queue play-browse <item_key> <session_key>   # play an item found via browse/playlists
    centipede mood <name>                 # prompt text from ~/.config/centipede/moods/<name>.md
    ```

    Prefer `search` first when the request is vague, then `play` with the exact
    title you found, so the top match is the one the user meant. When you know
    what it is, add `--kind track|album|artist` (and `--artist` for a track or
    album): then only a match of that kind by that artist plays, and otherwise
    nothing does and it reports "No track “…” by … in Roon".

    ## Transport and queue

    ```bash
    centipede pause | resume | next | previous
    centipede seek <seconds>
    centipede queue play <queue_item_id>  # jump to an item from `queue show`
    centipede volume 40 | +5 | -5         # absolute or relative
    centipede mute [--unmute]
    centipede shuffle on|off ; centipede repeat off|one|all ; centipede auto-radio on|off
    centipede zone select <zone_id>       # default zone for later commands
    centipede zone transfer <from_zone_id> <to_zone_id>
    centipede zone group ... ; centipede zone ungroup ...   # see --help
    ```

    Run `centipede help <command>` for exact arguments before using a command you
    haven't used yet in this session.

    ## Listening stats (if `~/.config/centipede/listenbrainz.json` or `lastfm.json` is configured)

    ```bash
    centipede listens top --type artists --period month   # types: artists|albums|tracks
    centipede listens recent --limit 20   # newest first, with played_at
    centipede listens loved
    centipede listens now                 # what the service shows playing, on any player
    ```
    Periods: week, month, quarter, half_year, year, all_time (ListenBrainz also
    this_week, this_month, this_year). With both services set up ListenBrainz is
    the default; pick one with `--source listenbrainz|lastfm`. `pending: true`
    means ListenBrainz hasn't calculated that period yet: try a longer one.
    `centipede history` is what Roon played through Centipede; `listens` is the
    user's scrobble service, covering every player they use.

    ## HQPlayer (if configured in `~/.config/centipede/hqplayer.json`)

    ```bash
    centipede hqplayer status             # filter, shaping, mode, rate, volume
    centipede hqplayer apply-profile <name>
    ```
    Changing filter/mode/rate can interrupt playback briefly — confirm first.

    ## When things fail

    - **exit code 69**, `centipede: Centipede isn't running (start the app)`: the
      Centipede app isn't running. Ask the user to start Centipede.app (or open it
      for them if they ask); don't retry in a loop.
    - The app is running but Roon isn't reachable (e.g. a laptop away from home) or
      isn't enabled yet: the app's menubar icon shows it. If it's waiting for
      approval, the user must open Roon → Settings → Extensions and click Enable
      next to "centipede (<this Mac's name>)". Tell them what to click.
    - "no zones": nothing is set up to play in Roon; report it.
    """#
}
