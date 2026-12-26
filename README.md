<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Centipede icon">
</p>

<h1 align="center">Centipede</h1>

<p align="center">
  A native macOS menubar controller for <a href="https://roon.app">Roon</a>,<br>
  with a command-line tool and an MCP server so Claude and other agents can control playback too.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#cli">CLI</a> ·
  <a href="#mcp-server">MCP server</a> ·
  <a href="#configuration">Configuration</a> ·
  <a href="#building-from-source">Build from source</a>
</p>

<p align="center">
  <img src="docs/images/demo.gif" width="400" alt="Centipede's popover playing an album: jumping to a track from the list, skipping, pausing and changing the volume">
</p>

## What it does

- **Now playing in the menubar.** Artwork, track, artist and album, a seek bar, transport controls and a volume slider (scroll over it to nudge the level).
- **The album or the queue.** While an album plays you see its track list; otherwise you see Roon's play queue. Click a row to jump to it. The list can be turned off for a compact card.
- **Ask in plain words.** "Queue something like this but calmer": with a ChatGPT Plus or Pro plan, ChatGPT picks the music from your Roon library, Centipede plays or queues it, and asks before interrupting what's playing.
- **A Notification Center widget.** The cover, title and artist of what's playing, at a glance ([Widget](#widget)).
- **Light and dark**, following the system.
- **`centipede` CLI.** The same controls from the terminal, plus search, zones and grouping, listening history, a local library cache, ListenBrainz or Last.fm listening stats and HQPlayer. Output is JSON.
- **`centipede-mcp` server** for Claude Code, Claude Desktop and other [MCP](https://modelcontextprotocol.io/) clients, and an agent skill that teaches agents to drive the CLI.
- **One Roon extension per Mac.** The app holds the only connection to your Roon Core and serves the CLI and MCP server over localhost, so you approve it in Roon once.
- **Quiet when you're away.** When the Core can't be reached the icon turns gray and the app waits for it to come back.

<p align="center">
  <img src="docs/images/album-dark.png" width="260" alt="Now playing with the album's track list, dark mode">
  &nbsp;
  <img src="docs/images/queue-light.png" width="260" alt="Now playing with the play queue, light mode">
  &nbsp;
  <img src="docs/images/now-playing-light.png" width="260" alt="Compact now-playing card without a track list, light mode">
</p>

I built Centipede to control Roon, and the HQPlayer it plays through, without leaving whatever I'm working on. I use it every day instead of keeping the Roon app open, and I'm sharing it in case it's useful to someone else. Issues and pull requests are welcome; I work on it in my spare time.

Centipede is built on [RoonKit](https://github.com/majorgreys/RoonKit), a from-scratch Swift implementation of Roon's extension protocols, and [HQPlayerKit](https://github.com/majorgreys/HQPlayerKit), both published as their own MIT-licensed packages. It is an independent project, not affiliated with Roon Labs or Signalyst.

## Install

You need macOS 14 or later (Apple silicon or Intel) and a Roon Core on your local network.

```bash
brew tap majorgreys/centipede https://github.com/majorgreys/centipede
brew install --cask majorgreys/centipede/centipede
```

Keep the full name in the second command: installing by full name is how Homebrew knows you trust this cask. The short name can be refused as coming from an untrusted tap.

This puts Centipede.app in `/Applications` and the `centipede` and `centipede-mcp` commands on your `PATH`. Then open Centipede and:

1. **Allow Local Network access** when macOS asks. The app needs it to reach the Core. If you miss the prompt the app only reports the Core as not reachable; turn Centipede on in System Settings → Privacy & Security → Local Network.
2. **Enable the extension in Roon.** In Roon, open Settings → Extensions and click **Enable** next to `centipede (<your Mac's name>)`. The menubar icon then switches to now playing.

The app finds the Core by itself and remembers its address. If discovery fails, [set `coreHost`](#configuration) by hand.

Centipede is signed with a self-signed identity, not an Apple Developer ID, and is not notarized. The cask removes the quarantine flag so it opens without a Gatekeeper prompt. `brew uninstall --cask centipede` removes it.

### Updates

The app updates itself: it checks once a day, only while the Core is reachable, using [Sparkle](https://sparkle-project.org/), and never installs anything without asking. **Check for Updates…** is in the popover's gear menu. `brew upgrade` leaves the app alone.

## Using the app

Click the menubar icon to open the popover. The gear menu holds **Settings…**, **Check for Updates…** and **Quit Centipede**. In Settings you can:

- pick the default zone (otherwise the first zone Roon reports)
- show or hide the track list or queue, track lengths, "Track N of M" and the volume slider
- show the playing track beside the menubar icon (experimental): title and artist, title, or artist; "Fit the text" grows to about 50 characters, "Fixed" keeps a short slot so the icons beside it stay put; dimmed while paused, or cleared after 1, 5 or 15 minutes; optionally without the Centipede icon while the track shows
- launch Centipede at login
- reset the pairing with Roon

### Widget

Centipede has a **Now Playing** widget for Notification Center.

<p align="center">
  <img src="docs/images/widget-small.png" width="172" alt="The small Now Playing widget: the album cover with the title and artist over it">
  &nbsp;
  <img src="docs/images/widget-medium.png" width="352" alt="The medium Now Playing widget: the album cover beside the title, artist, album and zone">
</p>

To add it:

1. Click the date and time in the menu bar to open Notification Center.
2. Scroll to the bottom and click **Edit Widgets**.
3. Search for **Centipede** and add the small or medium **Now Playing** widget (or both), then click **Done**.

The widget appears in the list once Centipede has been opened.

It shows what's playing in the popover's zone: the medium size has the cover, title, artist, album and zone, the small one the title and artist over the cover. A play or pause icon shows whether it's playing; a paused cover is dimmed. When nothing is loaded it says "Nothing playing", and it also says when the Core isn't reachable or Centipede isn't running (it notices that within about 20 minutes even after a crash). Click it to open the popover.

The app keeps what the widget shows in `~/.config/centipede/widget/`; the widget can read only that folder.

### When the Core isn't reachable

If the Core is down or you're on another network, the menubar icon turns gray, its tooltip reads "Centipede — Roon Core not reachable", and the popover shows that one line with a **Check for Updates…** button. There are no alerts, and the app makes no network traffic beyond probing the Core. It reconnects on its own when the Core comes back.

If you click **Cancel** while the app is waiting for approval in Roon, it stops trying until the Core goes away and comes back, or you choose **Reset Pairing**.

### Ask

Sign in to ChatGPT in Settings → Ask, and an **Ask** pill appears at the bottom right of the popover: it switches the popover to Ask, where you type what you want to hear ("play some late Coltrane", "queue something calmer") and watch Centipede look it up and pick. `/` or ⌘K opens it too. Settings → Ask can also give Ask a shortcut that works from any app (off by default: ⌃⌥⌘Space, ⌃⌥⌘K or ⌃⌥⌘A). ChatGPT looks through your library and history and picks up to 25 tracks, of which at most five can instead be albums, artists or playlists, each to play now, queue next, add to the end of the queue or start radio from (an artist only plays now or starts radio: Roon can't queue one). Centipede does the playing, in the zone the popover shows, and the popover lists what it did. ChatGPT never controls Roon itself: it can't skip, pause, change the volume or touch another zone. When Roon matches a pick to a different artist than ChatGPT meant, the step says what Roon played.

<p align="center">
  <img src="docs/images/ask-ready-light.png" width="260" alt="Ask mode ready: suggested asks and the field, light mode">
  &nbsp;
  <img src="docs/images/ask-running-dark.png" width="260" alt="An ask in progress: the steps so far and a Stop button, dark mode">
</p>
<p align="center">
  <img src="docs/images/ask-pending-light.png" width="260" alt="A plan waiting for your OK: the picks with Cancel, Queue instead and Play now, light mode">
  &nbsp;
  <img src="docs/images/ask-answered-dark.png" width="260" alt="A finished ask: what Centipede queued, dark mode">
</p>

- **Sign in** under Settings → Ask with **Continue with ChatGPT**. Only a ChatGPT Plus or Pro plan through Sign in with ChatGPT is supported, not API keys; asks count toward your plan's limits. The sign-in is kept in `~/.config/centipede/chatgpt.json` (mode 0600), never in `config.json`, `hub.json` or the Keychain.
- **What goes to OpenAI:** what you type, today's date, the zone's name and state, what's playing and the next few queued tracks, your mood names (when you have moods), and the results of the lookups ChatGPT makes: searches, library and playlist lookups, recent history and listening stats (when ListenBrainz or Last.fm is set up), with Roon's ids and keys left out and each list cut to a few items.
- **Nothing interrupts what's playing without you.** Queueing runs at once. When music is playing and ChatGPT's first pick would play now or start radio, nothing runs yet: the popover lists the picks with **Play**, **Queue instead** (when a pick plays now: queues it after the current track and drops any radio) and **Cancel**. An unanswered plan expires after 2 minutes, and a new ask replaces it.

## CLI

```sh
centipede now-playing                     # track, artist, album, position, state, zone
centipede pause                           # also: resume, next, previous, seek <seconds>
centipede volume 50                       # absolute; +5 raises, `volume -- -5` lowers
centipede mute                            # `mute --unmute` to undo
centipede search "Boards of Canada"       # artists, albums and tracks, without playing
centipede play "Music Has the Right to Children"
centipede play "Kid A" --action add_to_queue   # or queue_next, start_radio
centipede play "White Rabbit" --kind track --artist "Jefferson Airplane"   # only that, or nothing
centipede ask "queue something calmer"        # ChatGPT picks, Centipede plays; --yes to run a held plan
centipede queue show                      # `queue play <queue-item-id>` jumps to an item
centipede zone list                       # also: zone select, group, ungroup, transfer
centipede shuffle on                      # also: repeat off|one|all, auto-radio on|off
centipede history today                   # also: recent, artist, album, last
centipede library rebuild                 # refresh the local library cache
centipede listens top --type artists      # your ListenBrainz/Last.fm stats; also recent, loved, now
centipede --help                          # the rest: browse, playlists, image, hqplayer, mood, completions
```

- Commands print JSON to stdout. Commands that only change something print nothing and exit 0. `now-playing` and `zone list` take `--pretty` for human-readable output.
- Commands act on the default zone unless you pass `--zone-id`. `centipede zone select <zone-id>` changes the default for the app, CLI and MCP server together.
- The CLI needs the app running. Without it, a command prints `centipede: Centipede isn't running (start the app)` and exits with code 69. `--version`, `completions` and `skill` work without the app.
- Listening history is recorded by the app for as long as it runs, not only while you use the CLI.
- The app walks your Roon library into the local cache by itself: on its first connect to the Core, and again on a connect once the last complete walk is a week old. Artists, albums and tracks no longer in Roon drop out of the cache after a walk that completes without errors. `centipede library rebuild` still forces a walk now (or follows the one already running).
- `centipede --version` prints the version of the app the CLI is bundled in (`dev` for a CLI built outside the app).

## MCP server

`centipede-mcp` ships inside the app but is **never started by it**. It runs only when an MCP client launches it over stdio, or when you run it yourself in HTTP mode. Like the CLI it needs Centipede.app running; when the app isn't, its tools return "Centipede isn't running (start the app)." Restarting the app does not require restarting the MCP server.

**Claude Code:**

```sh
claude mcp add centipede ~/.local/bin/centipede-mcp
```

**Claude Desktop:** add the server to `~/Library/Application Support/Claude/claude_desktop_config.json`, using an absolute path, then restart Claude Desktop:

```json
{
  "mcpServers": {
    "centipede": {
      "command": "/Users/<you>/.local/bin/centipede-mcp"
    }
  }
}
```

The tools mirror the CLI: `now_playing`, `list_zones`, `pause`, `resume`, `set_volume`, `search`, `play`, and others for the queue, history, library and HQPlayer.

The listening-stats tools (`listens_top`, `listens_recent`, `listens_loved`, `listens_now`) appear only once `listenbrainz.json` or `lastfm.json` is set up (see [Configuration](#configuration)). When you add or remove one of those files, the server tells connected clients that its tool list changed; Claude Code picks the change up on its own, while other clients may need the server restarted from their MCP menu.

**Remote clients (HTTP).** HTTP mode is opt-in: set `mcpHttpPort` and `mcpAuthToken` in `config.json`, run `centipede-mcp --http`, and put a TLS-terminating proxy in front of it. [`docs/setup-iphone-claude.md`](docs/setup-iphone-claude.md) walks through it for Claude on iPhone and iPad.

## Agent skill

The CLI carries an agent skill (`SKILL.md`) that teaches Claude Code and other agents how to drive it: look at the current state first, ask before changing what's audible, and what exit code 69 and the Roon approval prompt mean.

```sh
centipede skill install          # writes ~/.claude/skills/centipede/SKILL.md (no-op if unchanged)
centipede skill install --dir ~/some/agent/skills/centipede
centipede skill show             # print it
```

## Configuration

Everything lives in `~/.config/centipede/`. Most people never need to edit it.

`config.json`:

| Key              | Type     | Used by            | Description |
|------------------|----------|--------------------|-------------|
| `coreHost`       | `string` | App                | `host:port` of your Roon Core, e.g. `<core-ip>:9330`. Saved by discovery; set it yourself to pin the Core. |
| `coreId`         | `string` | App                | Written after the first pairing, to tell your Core from another Core at the same address. |
| `selectedZoneId` | `string` | App, CLI, MCP      | The default zone, shared by all three. Without it, the first zone Roon reports. |
| `mcpHttpPort`    | `int`    | MCP HTTP mode only | TCP port for the HTTP MCP transport, e.g. `8443`. |
| `mcpAuthToken`   | `string` | MCP HTTP mode only | Bearer token clients must send. Generate one with `openssl rand -hex 32`. |

For example, to pin the Core:

```json
{ "coreHost": "<core-ip>:9330" }
```

The app reads `coreHost` and `selectedZoneId` at launch, so restart it after editing them by hand.

**Reset Pairing** (in Settings) makes the app forget its registration, so you approve it again in Roon. It keeps `coreId`; if you then pair with a *different* Core at the same address, remove the `coreId` key and relaunch.

Other files in the same directory:

| File            | Contents |
|-----------------|----------|
| `install.json`  | An 8-hex-character `installId`, created once. The extension registers with Roon as `centipede (<Computer Name>)` with id `io.github.majorgreys.centipede.<installId>`, so each Mac gets its own extension and several Macs can share one Core. |
| `token`         | The Roon pairing token (mode 0600). |
| `hub.json`      | The address and bearer token of the running app's local API (mode 0600). See below. |
| `chatgpt.json`  | Your ChatGPT sign-in for [Ask](#ask) and the chosen model (mode 0600). Written by Settings → Ask. **Sign out** revokes and deletes the tokens; the account's id, email and chosen model stay, so signing in again reuses the registration. |
| `hqplayer.json` | Optional: HQPlayer host and profiles, for `centipede hqplayer`. |
| `listenbrainz.json` | Optional: your ListenBrainz account (`{"username": "...", "token": "..."}`), for `centipede listens`. The token (from [listenbrainz.org/settings](https://listenbrainz.org/settings/)) is optional, since everything read is public, and only raises the rate limit; a file holding one is kept at mode 0600. Centipede only reads ListenBrainz: Roon's own ListenBrainz connection does the scrobbling. |
| `lastfm.json`   | Optional: Last.fm credentials (`{"apiKey": "...", "username": "..."}`), for `centipede listens` (the default only when ListenBrainz isn't set up; else pass `--source lastfm`). |
| `moods/<name>.md` | Optional: prompt files printed by `centipede mood <name>`. |
| `widget/` | What the [widget](#widget) shows: `now-playing.json` (the zone, track, play state and the time the app last refreshed it) and `cover.jpg` (mode 0600). Written by the app, read by the widget. |

### How the CLI and MCP server reach Roon

They don't connect to Roon themselves. They call the app over HTTP on `127.0.0.1` (port 47731 by default, another free port if it's taken), authenticating with a bearer token. The app writes the address and a fresh token to `hub.json` on every launch and deletes the file when it quits; the clients re-read it on every CLI invocation and every MCP tool call. Because they only talk to localhost, neither needs Local Network permission to control Roon (the MCP server's HTTP mode, which serves other devices, is the exception).

## Building from source

You need a recent Xcode (the project is developed against the latest release) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/majorgreys/centipede.git
cd centipede
scripts/install-codesign-identity.sh   # one-time: create your own signing identity
make install                           # app → /Applications, CLI + MCP → ~/.local/bin
```

`scripts/install-codesign-identity.sh` creates a self-signed code-signing identity named **"Centipede Dev"** in your login keychain (files in `~/.config/centipede/codesign/`). A stable identity keeps macOS's Local Network permission from being reset by every build. It is yours alone: official releases are signed with a different certificate, so after switching between your own build and a release you may have to turn Local Network access off and on again in System Settings.

`make test` and `make kit-test` run the tests and `make uninstall` removes what `make install` installed. The other targets, the architecture and the release steps are in [`CLAUDE.md`](CLAUDE.md) and [`docs/releasing.md`](docs/releasing.md).

To see the app's logs:

```sh
log show --predicate 'subsystem == "io.github.majorgreys.centipede"' --info --debug --last 5m
```

## Credits

The protocol knowledge in RoonKit and HQPlayerKit comes from people who worked it out first. Each library's README has a Sources section with the details:

- Roon: Roon Labs' [node-roon-api](https://github.com/RoonLabs/node-roon-api), The Appgineer's [rust-roon-api](https://github.com/TheAppgineer/rust-roon-api) and Greg Dowling's [pyroon](https://github.com/pavoni/pyroon).
- HQPlayer: Lee Felarca's [hqpwv](https://github.com/zeropointnine/hqpwv) and Jamie Kirkpatrick's [hqp-control](https://github.com/jkp/hqp-control).

Centipede also uses [Sparkle](https://sparkle-project.org/) for updates, the [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk), [SwiftNIO](https://github.com/apple/swift-nio) for the local HTTP server and [Swift Argument Parser](https://github.com/apple/swift-argument-parser) for the CLI. [ViewInspector](https://github.com/nalexn/ViewInspector) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) help with tests and the build, and the demo animation is recorded with [Cap](https://cap.so).

## License

[MIT](LICENSE).
