<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Centipede icon">
</p>

<h1 align="center">Centipede</h1>

<p align="center">
  A native macOS menubar controller for <a href="https://roon.app">Roon</a>,<br>
  with a command-line tool and an MCP server so Claude and other agents can control playback too.
</p>

<p align="center">
  <a href="https://github.com/majorgreys/centipede/releases">Download</a> ·
  <a href="#install">Install</a> ·
  <a href="#cli">CLI</a> ·
  <a href="#mcp-server">MCP server</a> ·
  <a href="#configuration">Configuration</a> ·
  <a href="#building-from-source">Build from source</a>
</p>

<p align="center">
  <img src="docs/images/album-dark.png" width="260" alt="Now playing with the album's track list, dark mode">
  &nbsp;
  <img src="docs/images/queue-light.png" width="260" alt="Now playing with the play queue, light mode">
  &nbsp;
  <img src="docs/images/now-playing-light.png" width="260" alt="Compact now-playing card without a track list, light mode">
</p>

## What it does

- **Now playing in the menubar.** Artwork, track, artist and album, a seek bar, transport controls and a volume slider (scroll over it to nudge the level).
- **The album or the queue.** While an album plays you see its track list; otherwise you see Roon's play queue. Click a row to jump to it. The list can be turned off for a compact card.
- **Light and dark**, following the system.
- **`centipede` CLI.** The same controls from the terminal, plus search, zones and grouping, listening history, a local library cache, Last.fm stats and HQPlayer. Output is JSON.
- **`centipede-mcp` server** for Claude Code, Claude Desktop and other [MCP](https://modelcontextprotocol.io/) clients, and an agent skill that teaches agents to drive the CLI.
- **One Roon extension per Mac.** The app holds the only connection to your Roon Core and serves the CLI and MCP server over localhost, so you approve it in Roon once.
- **Quiet when you're away.** When the Core can't be reached the icon turns gray and the app waits for it to come back.

Centipede is built on [RoonKit](https://github.com/majorgreys/RoonKit), a from-scratch Swift implementation of Roon's extension protocols, and [HQPlayerKit](https://github.com/majorgreys/HQPlayerKit). It is an independent project, not affiliated with Roon Labs.

## Requirements

- macOS 14 or later, on Apple silicon or Intel
- A Roon Core on your local network

## Install

### Homebrew

```bash
brew tap majorgreys/centipede https://github.com/majorgreys/centipede
brew install --cask majorgreys/centipede/centipede
```

This puts Centipede.app in `/Applications` and `centipede` and `centipede-mcp` on your `PATH`. The cask removes the quarantine flag, so there is no Gatekeeper prompt: skip to step 3 below. The app still updates itself (see [Updates](#updates)); `brew upgrade` leaves it alone. `brew uninstall --cask centipede` removes it.

### Manual download

Download `Centipede-X.Y.Z.zip` from the [latest release](https://github.com/majorgreys/centipede/releases). The app bundles the `centipede` CLI and the `centipede-mcp` server, so one download (and each later update) covers all three.

Releases are signed with a self-signed identity, not an Apple Developer ID, and are not notarized, so macOS asks for a few approvals the first time:

1. **Move the app to Applications.** Unzip the download and drag Centipede.app to `/Applications` in Finder. An app copied into place with `ditto` or `cp` runs translocated, and Sparkle can't update it.
2. **Open Anyway.** Gatekeeper blocks the first launch. Open System Settings → Privacy & Security, scroll to the message about Centipede, and click **Open Anyway**.
3. **Allow Local Network access.** The app needs it to reach the Core. Before the first pairing the app can't tell a denied grant from an unreachable Core, so if you miss or deny the prompt it only reports the Core as not reachable. In that case turn Centipede on in System Settings → Privacy & Security → Local Network.
4. **Enable the extension in Roon.** In Roon, open Settings → Extensions and click **Enable** next to `centipede (<your Mac's name>)`. The menubar icon then switches to now playing.

The app finds the Core by itself and remembers its address. If discovery fails, [set `coreHost`](#configuration) by hand.

### Command-line tools

When the app runs from `/Applications` or `~/Applications` it links `~/.local/bin/centipede` and `~/.local/bin/centipede-mcp` to the copies inside the app bundle (`Centipede.app/Contents/Helpers/`). Add `~/.local/bin` to your `PATH` to use them (a Homebrew install also links both into Homebrew's `bin`, which is already on it). The app never replaces a regular file at either path, so delete any older copy there first.

### Updates

The app checks for updates once a day, only while the Core is reachable, using [Sparkle](https://sparkle-project.org/). It never installs anything without asking. **Check for Updates…** is in the popover's gear menu.

## Using the app

Click the menubar icon to open the popover. The gear menu holds **Settings…**, **Check for Updates…** and **Quit Centipede**. In Settings you can:

- pick the default zone (otherwise the first zone Roon reports)
- show or hide the track list or queue, track lengths, "Track N of M" and the volume slider
- launch Centipede at login
- reset the pairing with Roon

### When the Core isn't reachable

If the Core is down or you're on another network, the menubar icon turns gray, its tooltip reads "Centipede — Roon Core not reachable", and the popover shows that one line with a **Check for Updates…** button. There are no alerts, and the app makes no network traffic beyond probing the Core. It reconnects on its own when the Core comes back.

If you click **Cancel** while the app is waiting for approval in Roon, it stops trying until the Core goes away and comes back, or you choose **Reset Pairing**.

## CLI

```sh
centipede now-playing                     # track, artist, album, position, state, zone
centipede pause                           # also: resume, next, previous, seek <seconds>
centipede volume 50                       # absolute; +5 raises, `volume -- -5` lowers
centipede mute                            # `mute --unmute` to undo
centipede search "Boards of Canada"       # artists, albums and tracks, without playing
centipede play "Music Has the Right to Children"
centipede play "Kid A" --action add_to_queue   # or queue_next, start_radio
centipede queue show                      # `queue play <queue-item-id>` jumps to an item
centipede zone list                       # also: zone select, group, ungroup, transfer
centipede shuffle on                      # also: repeat off|one|all, auto-radio on|off
centipede history today                   # also: recent, artist, album, last
centipede library rebuild                 # refresh the local library cache
centipede --help                          # the rest: browse, playlists, image, lastfm, hqplayer, mood, completions
```

- Commands print JSON to stdout. Commands that only change something print nothing and exit 0. `now-playing` and `zone list` take `--pretty` for human-readable output.
- Commands act on the default zone unless you pass `--zone-id`. `centipede zone select <zone-id>` changes the default for the app, CLI and MCP server together.
- The CLI needs the app running. Without it, a command prints `centipede: Centipede isn't running (start the app)` and exits with code 69. `--version`, `completions` and `skill` work without the app.
- Listening history is recorded by the app for as long as it runs, not only while you use the CLI.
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

The tools mirror the CLI: `now_playing`, `list_zones`, `pause`, `resume`, `set_volume`, `search`, `play`, and others for the queue, history, library, Last.fm and HQPlayer.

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
| `hqplayer.json` | Optional: HQPlayer host and profiles, for `centipede hqplayer`. |
| `lastfm.json`   | Optional: Last.fm credentials (`{"apiKey": "...", "username": "..."}`), for `centipede lastfm`. |
| `moods/<name>.md` | Optional: prompt files printed by `centipede mood <name>`. |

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

### Signing identity

macOS ties the app's Local Network permission to its code signature. Ad-hoc signing produces a new signature on every build, which silently revokes the grant; connections then fail with `-1009`, "The Internet connection appears to be offline". So the project signs with a stable self-signed identity named **"Centipede Dev"**.

`scripts/install-codesign-identity.sh` creates that identity: it generates a key pair and a self-signed code-signing certificate in `~/.config/centipede/codesign/`, imports them into your login keychain, and lets `codesign` use the key. It is idempotent and never overwrites existing identity files. The certificate is not installed as a trusted root; it doesn't need to be.

Your identity is yours alone. Official releases are signed with a different certificate, so switching between your own build and an official release changes the app's designated requirement, and you may have to turn Local Network access off and on again in System Settings.

### Make targets

| Target | What it does |
|---|---|
| `make build`, `make release` | Debug or Release build of the app |
| `make test` | App unit tests (Xcode) |
| `make kit-test` | CentipedeKit package tests (`swift test`) |
| `make install` | Build and install the app, CLI and MCP server |
| `make install-app`, `install-cli`, `install-mcp` | Build and install one of them |
| `make install-skill` | `install-cli`, then `centipede skill install` |
| `make uninstall` | Remove the installed app, CLI and MCP server |
| `make clean` | Wipe `build/` and the generated `.xcodeproj` |

`PREFIX=...` (default `~/.local`) and `APPS_DIR=...` (default `/Applications`) change the install locations. `make install-cli` and `make install-mcp` put regular files in `~/.local/bin`, which the app will not replace with links to its bundled copies.

`Info.plist` is regenerated from `project.yml` by XcodeGen on every build, so edit `project.yml`, not the plist. Maintainer release steps are in [`docs/releasing.md`](docs/releasing.md); contributor notes are in [`CLAUDE.md`](CLAUDE.md).

### Logs

The app logs with `os.Logger` under the subsystem `io.github.majorgreys.centipede`:

```sh
log show --predicate 'subsystem == "io.github.majorgreys.centipede"' --info --debug --last 5m
```

The `--info --debug` flags matter: without them macOS hides info-level logs from non-Apple subsystems. `centipede` and `centipede-mcp` log to stderr.

### Repo layout

```
Centipede/                   SwiftUI menubar app
CentipedeTests/              app unit tests (hosted by the fixture app)
CentipedeUITests/            popover screenshot UI tests
Packages/CentipedeKit/       (uses github.com/majorgreys/RoonKit and HQPlayerKit)
  Sources/CentipedeHub/      the hub: Roon client, services and HTTP API (embedded in the app)
  Sources/CentipedeHubClient/ HTTP client used by the CLI and MCP
  Sources/CentipedeCLICommands/, CentipedeCLI/   centipede commands + thin binary
  Sources/CentipedeMCP/      centipede-mcp binary
  Sources/CentipedeCore/     shared logic (config, paths, history, library cache, skill)
  Sources/LastFM/            Last.fm client
scripts/                     build, signing and release scripts
project.yml                  XcodeGen spec (source of truth for Info.plist)
```

## License

[MIT](LICENSE).
