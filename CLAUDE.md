# CLAUDE.md

Project context for Claude Code and other contributors. For workflow and commits, see [AGENTS.md](AGENTS.md).

---

## What This Repo Builds

Three deliverables built from the `Packages/CentipedeKit` Swift package plus two published libraries:

| Deliverable | Path | Distribution |
|---|---|---|
| **Centipede.app** | `Centipede/` (SwiftUI menubar) | `/Applications/Centipede.app` |
| **`centipede`** CLI | `Packages/CentipedeKit/Sources/CentipedeCLI/` | `~/.local/bin/centipede` |
| **`centipede-mcp`** server | `Packages/CentipedeKit/Sources/CentipedeMCP/` | `~/.local/bin/centipede-mcp` (bundled in the app; never started by it) |

| Package | Contents |
|---|---|
| [`RoonKit`](https://github.com/majorgreys/RoonKit) | Separate public repo (MIT), a from-scratch Swift port of Roon's MOO (TCP/JSON-over-WebSocket on port 9330) and SOOD (UDP discovery on port 9003) protocols. No Centipede names or `~/.config` paths. |
| [`HQPlayerKit`](https://github.com/majorgreys/HQPlayerKit) | Separate public repo (MIT), the HQPlayer control client. Same rule. |
| `Packages/CentipedeKit` | `CentipedeCore` (config, `CentipedePaths`, install identity, history, library cache, moods, skill), `LastFM`, `ListenBrainz` (read-only clients behind `listens`), `CentipedeHub` (the hub), `CentipedeHubClient`, `CentipedeTools` (the tool catalog, handlers over `any HubAPI`, served by the MCP server; the ask runs a few of its read-only tools; never imports `MCP`), `CentipedeAsk` (Sign in with ChatGPT, the `chatgpt.json` store, the Responses client and the ask: the model only reads and picks music with `choose`, and `AskPickRunner` plays the picks), `CentipedeCLICommands` + `CentipedeCLI`, `CentipedeMCP` (the MCP wiring: serves `CentipedeTools`' catalog). Depends on RoonKit and HQPlayerKit by version (`from: 0.1.0`). |

**Changing RoonKit or HQPlayerKit.** Fix it in its own repo, tag a release (0.x semver), then bump the version in `Packages/CentipedeKit/Package.swift` and, for RoonKit, `project.yml`, and refresh both `Package.resolved` files (see the `gen` notes in the Makefile). While developing, drag a local clone into the Xcode project (local override) or use `swift package edit RoonKit` in `Packages/CentipedeKit`.

**Embedded hub.** `CentipedeHub` is the only Roon client. Centipede.app runs it in-process (the popover talks to it directly) and serves the same API over HTTP on `127.0.0.1` (default port 47731, an ephemeral one when taken) for `centipede` and `centipede-mcp`, which are thin clients (`CentipedeHubClient`). Auth is a bearer token (every route but `GET /v1/health`), plus `Host` (`127.0.0.1`/`localhost` with the port) and no-`Origin` checks. The address and token are in `~/.config/centipede/hub.json` (0600, dir 0700), rewritten on every app launch with a fresh token and deleted when the app quits; clients re-read it on every CLI invocation / MCP tool call and never cache it. It is deliberately not in `config.json`, which older binaries rewrite and would strip. History is recorded continuously by the hub, not only while an MCP runs. The hub also walks the library on `.connected` when the cache was never walked, still has RoonKit 0.2.x browse-key ids (`hasLegacyLibraryRows`), or its last complete walk is over 7 days old (`startAutoWalkIfNeeded`, `Hub.Timing.autoWalkAfter`/`wallClock`), one walk at a time (`library rebuild` joins it); only a complete walk with no failed drills prunes `source = 'library'` rows unseen since its start, while any complete walk drops the 0.2.x-id library rows (`dropLegacyLibraryRows`). `POST /v1/ask` (`{text, zone?}`) and `POST /v1/ask/confirm` (`{id, choice: run|queue|cancel}`) hand asks to the app's `AskService` (`Hub.setAskHandler`, held weakly; without one an ask is `failed/not_signed_in` and a confirm `404`), and `GET /v1/health` carries an optional `ask: {signed_in, model}` (never tokens or the email); `HubClient` gives those two calls a 150 s timeout (an ask: up to 60 s of model loop plus up to 50 s queueing 25 picks). Tests never bind 47731 and always use a temp config dir.

RoonKit and HQPlayerKit log under their own subsystems unless the host sets `RoonKitLog.subsystem` / `HQPlayerKitLog.subsystem`; the app, CLI and MCP set both to `CentipedeLog.subsystem` at startup. End-user docs live in [README.md](README.md).

## Commands

```bash
# Build / test
make build            # debug build of the Mac app
make release          # release build
make test             # Xcode tests (ADHOC_SIGNING=1 without the "Centipede Dev" identity)
make kit-test         # swift test in CentipedeKit
make ui-shots         # popover screenshots, light + dark (see "UI screenshots")
make demo             # record the README animation with Cap (see "UI screenshots")
make clean            # wipe build/ and the regenerated .xcodeproj

# Install
make install          # builds and installs all three (app + cli + mcp)
make install-app      # rebuild + reinstall just the Mac app
make install-cli      # rebuild + reinstall just the centipede CLI
make install-mcp      # rebuild + reinstall just the centipede-mcp server
make install-skill    # install-cli, then `centipede skill install` (agent SKILL.md → ~/.claude/skills/centipede)

# Custom assets
# Icons: assets/icons/ holds the editable sources (CentipedeMenuBar.svg, AppIcon-1024.png, Centipede.icns)
```

## Architecture Notes That Aren't Obvious From Code

- **`project.yml` is the source of truth for `Info.plist`.** XcodeGen regenerates `Centipede/Info.plist` on every `make gen` (and `build`/`release` depend on `gen`). Edits to the plist directly are wiped on the next build. Add Info.plist keys under `targets.Centipede.info.properties` in `project.yml`.
- **One Roon extension per Mac**, owned by the hub: display name `centipede (<Computer Name>)`, id `io.github.majorgreys.centipede.<installId>`, where `installId` is 8 hex chars minted once into `~/.config/centipede/install.json` (`InstallIdentity.swift`). Roon kicks duplicate-extensionId registrations, so each Mac needs its own id (several Macs share a Core), but the app, CLI and MCP on one Mac share it through the hub. The old `.cli`/`.mcp` ids and `token.cli`/`token.mcp` are gone; the token is `~/.config/centipede/token` (0600).
- **Roon sends inbound heartbeat pings.** Extensions must declare `com.roonlabs.ping:1` in `providedServices` and respond `COMPLETE Success` to inbound `REQUEST com.roonlabs.ping:1/ping`. Without this, Roon Server closes the WebSocket on idle (~minute when paused) and the client cycles through reconnects forever. See `MOOTransport.swift` in RoonKit.
- **MOO frames use LF, not CRLF.** Encoder is strict (LF only); parser is lenient. The Roon docs/captures imply CRLF — they're wrong.
- **Roon's MOO port is 9330**, not 9332. 9332 is internal Sooloos/Broker. Discovery (`SOOD`) is UDP 9003.
- **CLI/MCP need the app running.** With no reachable hub the CLI exits 69 with `centipede: Centipede isn't running (start the app)` (2 s connect timeout); MCP tools return "Centipede isn't running (start the app)." `--version`, `completions` and `skill` never need the hub. `watch`, `discover`, `setup` and `queue probe` no longer exist; `library rebuild` starts a background rebuild (202) and polls. Test/dev hooks only (not user settings), overriding the config dir: `CENTIPEDE_CONFIG_DIR` (CLI), `CENTIPEDE_CONFIG` (MCP, a `config.json` path).
- **Listening stats are read-only and gated on config.** `listens` (CLI), `/v1/listens/*` and the MCP `listens_*` tools read ListenBrainz (`listenbrainz.json`) or Last.fm (`lastfm.json`), ListenBrainz first when both are set up. Roon scrobbles to ListenBrainz itself, so Centipede never submits listens. `configuredListenSources(in:)` decides what's configured for the hub, the CLI (`shouldDisplay`) and the MCP (`visibleTools`); the MCP declares `listChanged: true` and its `ConfigWatcher` sends `notifications/tools/list_changed` when those files appear or go. The ListenBrainz token is optional (reads are public) and never leaves the `Authorization` header.
- **Asks run in the app, on the ChatGPT plan.** `AskService` (one ask at a time; a second gets `busy`) runs `AskLoop`: the zone is pinned at the start (the popover's zone, else the now-playing default) and snapshotted; the first input is a short zone summary plus the ask; up to 5 rounds and 60 s; tool output to the model is trimmed (`AskOutputTrim`: 20 items, key fields). Reads always run; changes run until the first call that would interrupt a zone that was playing, and every acting call from there on is held as a plan (Play/Continue, Queue instead, Cancel; 2-minute expiry; a new ask replaces it). `AskPickRunner` sends a track, album or artist pick as `POST /v1/play` with `kind` (and `artist` for tracks and albums), so Roon plays only that kind by that artist or nothing (`No track “T” by A in Roon`, a 404); playlist picks are a plain search-and-play. `centipede play --kind/--artist` and the MCP `play` tool's `kind`/`artist` do the same. Only Sign in with ChatGPT (Plus/Pro) is supported; credentials live in `~/.config/centipede/chatgpt.json` (0600, dir 0700), never in `config.json`, `hub.json`, HTTP responses or the Keychain. Ask mode (the Ask pill in the footer) exists only when signed in with ChatGPT: ⌘K or `/` opens it and focuses its field, and the global Ask shortcut opens the popover in Ask mode with the field focused; while the field has focus the bare-key shortcuts (Space, arrows, M) stand down. Never log the ask text, model output, tokens or email.
- **The Now Playing widget is a sandboxed appex with no App Group.** `CentipedeWidget` (bundle id `io.github.majorgreys.Centipede.widget`, kind `NowPlaying`, small + medium) is embedded in `Contents/PlugIns/`. "Centipede Dev" has no Team ID, so there's no shared container: the app's `WidgetFeed` writes `~/.config/centipede/widget/now-playing.json` + `cover.jpg` (0600, cover first; `CentipedeWidget/Shared/NowPlayingSnapshot.swift`, compiled into the app, the fixture host and the appex) and calls `WidgetCenter.reloadTimelines(ofKind: "NowPlaying")`; the widget reads them through `com.apple.security.temporary-exception.files.home-relative-path.read-only` = `/.config/centipede/widget/` (path built from `getpwuid`, since the sandbox's home is the container). Changes settle 0.5 s (a skip is one write; seek ticks never write); a 5-minute heartbeat refreshes `updatedAt` without a reload, and the widget re-reads every 15 minutes and shows "Centipede isn't running" for a snapshot older than that. `willTerminate` writes `notRunning`; wake writes at once. `scripts/publish.sh` checks the appex's leaf, identifier, runtime and exact entitlements. The fixture host never instantiates the feed. Computer use can't open Notification Center: check the widget by hand.
- **`~/.config/centipede/config.json`** holds `coreHost`, optional `selectedZoneId`, and (for MCP HTTP mode) `mcpHttpPort` + `mcpAuthToken`. Read at app launch: edits to `selectedZoneId` / `coreHost` need an app restart (or Reset Pairing, which also re-pairs). The stale Roon entries `centipede` (pre-per-Mac id), `centipede (cli)` and `centipede (mcp)` can be removed. See README for the full schema.

## macOS Sequoia Local Network Privacy

The Mac app needs Local Network access to reach the Core. `NSLocalNetworkUsageDescription` and `NSBonjourServices: [_roonserver._tcp]` are in `project.yml`. Two things have to stay the same from build to build, or the grant silently stops working (`local_network_denied` in `GET /v1/health`, `URLError -1009`, no re-prompt):

- **The executable's LC_UUID.** The permission is saved under the bundle id, but macOS applies it to the Mach-O UUIDs the app had when the switch was last flipped. The linker derives the UUID from the binary's content, so every build that changes code gets a new one and is denied until the user turns Centipede off and on in System Settings → Privacy & Security → Local Network. The "Stable executable UUID" build phase (`scripts/stable-uuid.py`, before CodeSign) rewrites it to a fixed value derived from the bundle id, in Debug and Release. Measured on macOS 27.2: same signature + new UUID is denied (deleting the bundle or updating it in place makes no difference); different code + same UUID stays connected. The cost is that builds can't be told apart by UUID in crash logs or dSYMs. The helpers (`centipede`, `centipede-mcp`) keep their linker UUIDs.
- **The signing identity.** With ad-hoc signing every rebuild produces a fresh designated requirement.

**Fix:** sign with a stable identity. We use a self-signed cert ("Centipede Dev"). One-time setup on a fresh checkout:

```bash
scripts/install-codesign-identity.sh
```

The script generates an RSA keypair, self-signs an X.509 cert with `codeSigning` EKU, imports it to the login keychain, and authorizes `codesign` to use it. Idempotent. Cert lives in `~/.config/centipede/codesign/`. Never regenerate an existing identity: a new certificate changes the leaf hash pinned as `EXPECTED_LEAF` in `scripts/publish.sh` and resets every TCC grant. `project.yml` already points `CODE_SIGN_IDENTITY` at "Centipede Dev"; subsequent `make build` / `make install` sign with it automatically. The cert is **not** installed as a trusted root: TCC keys on the designated requirement (bundle ID + cert leaf hash), not Gatekeeper trust, so trust install would only add a sudo prompt for no functional benefit.

If the grant ever does need a reset (cert rotation, a stray rebuild that pre-dated the cert, etc.):

```bash
tccutil reset All io.github.majorgreys.Centipede && open /Applications/Centipede.app
```

Only the app (the hub) talks to the Roon Core, so only the app needs the grant.

### MCP / `centipede-mcp` and Local Network

The CLI and the MCP server only talk to the hub on `127.0.0.1`, so neither needs Local Network access to control Roon (the old per-rebuild `-1009` / empty `list_zones` problem is gone). The MCP's Info.plist (`Packages/CentipedeKit/Sources/CentipedeMCP/Info.plist`) keeps `NSLocalNetworkUsageDescription` for `--http` mode, where it serves remote clients; the CLI's Info.plist (`Sources/CentipedeCLI/Info.plist`) keeps its bundle id `io.github.majorgreys.centipede.cli`.

The bundled copy (`Centipede.app/Contents/Helpers/centipede-mcp`, linked from `~/.local/bin/centipede-mcp`) is signed with the stable "Centipede Dev" identity and identifier `io.github.majorgreys.centipede.mcp`. `centipede-mcp` has no stable-UUID step, so `--http` mode loses its grant after each `make install-mcp` dev build that changes its code:

```bash
# In System Settings → Privacy & Security → Local Network,
# toggle "centipede-mcp" OFF then ON. Or:
tccutil reset Network io.github.majorgreys.centipede.mcp
# Then restart the MCP via Claude's /mcp menu.
```

The real fix would need an Apple Developer ID and notarization.

## Distribution, away mode and updates

- **Away mode.** `AwayPolicy` (in `CentipedeHub`) decides when the app is away (2 s probe, re-probe every 60 s while away and on network-path changes; one slow probe while connected gets a 5 s second look). Away shows a gray icon, tooltip "Centipede — Roon Core not reachable", and `AwayView` with "Check for Updates…". Cancel during pairing stops reconnects until the Core goes away and returns or Reset Pairing. Reset Pairing keeps `coreId`, so re-pairing to a different Core at the same address reads as away; fix by removing `coreId` from `config.json`.
- **Embedded helpers.** (Thin hub clients; see "Embedded hub" above.) `Centipede.app/Contents/Helpers/centipede` (CLI, identifier `io.github.majorgreys.centipede.cli`) and `Contents/Helpers/centipede-mcp` (MCP, identifier `io.github.majorgreys.centipede.mcp`), both built by `scripts/build-cli.sh` (universal in Release) and embedded + signed by `scripts/embed-cli.sh`. `CLILinker` links `~/.local/bin/centipede` and `~/.local/bin/centipede-mcp` to them only when the app runs from `/Applications` or `~/Applications`, and never replaces a regular file (delete a `make install` copy first). The app never launches `centipede-mcp`; Claude clients start it over stdio, or the user runs `centipede-mcp --http`. `centipede --version` is the containing app's version, `dev` when not built into an app. CLI exit code 69 means the app isn't running.
- **Token storage.** The hub's Roon pairing token is a 0600 file (`~/.config/centipede/token`) via RoonKit's `FileTokenPersistence`, because login-Keychain ACLs bind to the cdhash and prompt after every rebuild or update. No Keychain→file migration. `KeychainTokenPersistence` has been deleted. `hub.json` uses the same O_EXCL + fchmod 0600 + rename write.
- **Sparkle 2.** Daily checks (`SUScheduledCheckInterval = 86400`) only while the Core is reachable; the app, not Sparkle, triggers background checks after a fresh reachability probe (`UpdateGate`, `Updater`). Never installs automatically. Sparkle refuses `file://` feeds; the feed is `appcast.xml` on the `appcast` branch, served over HTTPS by `raw.githubusercontent.com`.
- **Self-signed library validation.** A self-signed identity has no Team ID, so `Sparkle.framework` fails library validation. Release signatures carry `com.apple.security.cs.disable-library-validation` (and no `get-task-allow`), and `scripts/resign-sparkle.sh` re-signs every Sparkle component with the same "Centipede Dev" identity.

## Releases

`make publish VERSION=X.Y.Z` builds, signs, zips, generates the Sparkle appcast and uploads to a GitHub release (via `gh`), then bumps the Homebrew cask (`Casks/centipede.rb`; this repo is its own tap) with `scripts/update-cask.sh` and pushes that commit to `main`. Release notes come from `scripts/release-notes.sh`: generated from the `feat`/`fix`/`perf` commit subjects since the last tag, or `docs/release-notes/X.Y.Z.md` when that file exists; they go into the GitHub release and the Sparkle update dialog. See [docs/releasing.md](docs/releasing.md). EdDSA signing uses a key file (`SPARKLE_ED_KEY_FILE`), never the Keychain. Losing the EdDSA key or the "Centipede Dev" identity strands existing installs.

## UI screenshots

```bash
make ui-shots    # → build/ui-shots/<state>-<light|dark>.png + build/ui-shots/metrics.json
```

XCUITests (`CentipedeUITests/`) launch `CentipedeUITestHost`, click its menubar item, and screenshot the real popover (the `StatusItemController` panel) for every fixture state in light and dark. `metrics.json` holds each popover window's size in points.

- **Bundle-id rule:** the app under test is `io.github.majorgreys.Centipede.uitest` ("Centipede UITest"), never `io.github.majorgreys.Centipede`. `XCUIApplication.launch()` terminates running instances of its target bundle id, so pointing UI tests at the real app would kill the user's running Centipede.
- **Fixture mode:** `CentipedeUITestHost` compiles the same `Centipede/` sources plus `Centipede/Fixtures/` with `CENTIPEDE_FIXTURES`. It never builds a `RoonClient`, never runs SOOD, never touches `~/.config/centipede/` or the pairing token. The real `Centipede` target excludes `Fixtures/`. Launch args: `-CentipedeFixture <state> -CentipedeAppearance light|dark`.
- **README images:** `docs/images/album-dark.png`, `queue-light.png` and `now-playing-light.png` are the `albumMidAlbum-dark`, `queueMidQueue-light` and `nowPlaying-light` shots. `ask-ready-light.png`, `ask-running-dark.png`, `ask-pending-light.png` and `ask-answered-dark.png` are the `askReady`, `askRunning`, `askPending` and `askAnswered` shots. `widget-small.png` and `widget-medium.png` are hand-cropped Notification Center screenshots (UI tests can't reach Notification Center). `make demo` records `docs/images/demo.gif`: the `demo` fixture state (a pretend zone that plays and answers the controls) is clicked through by `testDemoRecording` while [Cap](https://cap.so)'s CLI records the popover; `scripts/demo-edit.py` adds the background and the zoom on the clicks. It needs Cap (`brew install --cask cap`) and takes over the pointer too. The fixtures show real releases with their covers (`Centipede/Fixtures/Art/`, fixture host only).
- **Adding a state:** add a `FixtureState` case + branch in `Centipede/Fixtures/Fixtures.swift` and a one-line test in `CentipedeUITests/PopoverScreenshotTests.swift`.
- **macOS 27 quirks:** the test finds its status item by accessibility label (`MenuBarLabel.accessibilityName`: "Centipede UITest" in fixture builds, "Centipede" otherwise), so it never clicks the real app's. The popover shows up as `app.dialogs`, not `app.windows`. With "Automatically hide and show the menu bar" on, status items leave the accessibility tree while the bar is hidden, so the test parks the pointer on the top edge first. First run needs Automation Mode approved at the console (not over SSH, not while locked).
- **Hover:** `hover(_:in:)` in the UI tests hovers by `.accessibilityIdentifier` with the real pointer before the shot.
- Fast content checks (no screenshots) use ViewInspector in `CentipedeTests` (see `ViewInspectionTests.swift`).

## Logging

App-level events use `os.Logger(subsystem: "io.github.majorgreys.centipede", category: "app")`:

```bash
log show --predicate 'subsystem == "io.github.majorgreys.centipede"' --info --debug --last 5m
```

The `--info --debug` flags are required — without them, info-level logs from non-Apple subsystems are filtered out and you'll see an empty result.

`centipede` (CLI) and `centipede-mcp` log to stderr. The hub logs in the app's process under the same subsystem.

## CI

GitHub Actions workflow: [.github/workflows/ci.yml](.github/workflows/ci.yml). Runs on every push and pull request to `main`, on a GitHub-hosted macOS runner with the newest installed Xcode:

- `swift build` in `Packages/CentipedeKit` (builds all three packages).
- `swift test --filter` over the fast, hermetic suites of each package (one step per package). The full package suite has network-touching tests that can hang on CI, so add new suites to the filter only when they are hermetic.
- `make test ADHOC_SIGNING=1`. The runner has no "Centipede Dev" identity, so the build signs ad hoc. `ADHOC_SIGNING=1` passes `CODE_SIGN_IDENTITY=-` and `CENTIPEDE_ALLOW_ADHOC_SIGNING=1`; `scripts/embed-cli.sh` and `scripts/resign-sparkle.sh` accept ad-hoc signing only with that flag set and never for Release builds.

UI screenshot tests (`make ui-shots`) don't run in CI.

## Key Files

- `Centipede/CentipedeApp.swift` — `@main`, builds and starts the hub, `appLog`.
- `Centipede/HubBinding.swift` — drives the popover from the hub: hub events → `Player.State`, zones → `PlaybackCoordinator`, controls → hub.
- `Packages/CentipedeKit/Sources/CentipedeHub/` — the hub: `Hub.swift` (owner), `HubBootstrap.swift` (default port, `hub.json`), `HubConnection.swift` (Roon connection), `Server/` (loopback HTTP, auth, Host/Origin checks), `Routes.swift` / `HubAPI.swift` (the `/v1` API), `Ops/` (`Hub+Listens.swift`: `/v1/listens/*` over ListenBrainz or Last.fm, whichever is configured), `AwayPolicy.swift` (away/reachable decision: probe timing, second look).
- `Packages/CentipedeKit/Sources/CentipedeTools/` — the shared tool catalog: definitions in `Tools+Zones/Library/HQPlayer/Listens.swift`, assembly in `ToolCatalog.swift`, read/change/interrupt classes in `ToolClassifier.swift`; `CentipedeMCP/Tools.swift` only adapts it to MCP `Tool`s.
- `Packages/CentipedeKit/Sources/CentipedeAsk/AskService.swift` — runs asks one at a time, holds the pending plan and runs, queues or drops it on confirm; `AskLoop.swift` — one ask: model turns, run or hold each tool call, budgets.
- `Packages/CentipedeKit/Sources/CentipedeHub/Ops/Hub+Ask.swift` — `/v1/ask` and `/v1/ask/confirm`: checks the text, resolves the zone, hands off to the `AskHandling`.
- `Centipede/Ask/AskModel.swift` — the popover's ask state (field, running, answered, pending plan, signed out); outlives the popover. Views in `Centipede/Views/Ask/`, Settings → Ask in `Centipede/Settings/ChatGPTSettingsSection.swift`.
- `Packages/CentipedeKit/Sources/CentipedeHubClient/HubClient.swift` — HTTP client used by the CLI and MCP; reads `hub.json` per use.
- `Packages/CentipedeKit/Sources/CentipedeCLICommands/` — the `centipede` commands (`CentipedeCLI` is the thin executable).
- `Packages/CentipedeKit/Sources/CentipedeCore/InstallIdentity.swift` — `installId` and Computer Name for the per-Mac extension.
- `CentipedeWidget/` — the Now Playing widget extension (views, timeline); `Centipede/Widget/` — the app's side (`WidgetFeed`, `WidgetCover`, `WidgetURL`, `Player.State` → snapshot).
- `Centipede/CLILinker.swift` — links `~/.local/bin/centipede` to the embedded CLI.
- `Centipede/Updates/UpdateGate.swift`, `Updater.swift` — Sparkle wrapper; gates update checks on reachability.
- `scripts/build-cli.sh`, `embed-cli.sh`, `resign-sparkle.sh` — build the CLI, embed it in the app, re-sign Sparkle.
- `scripts/stable-uuid.py` — build phase that fixes the app executable's LC_UUID so the Local Network grant survives rebuilds.
- `scripts/publish.sh` — `make publish` implementation.
- `scripts/triage/triage.py` — weekly pass over crash reports and logs that files tasks ([docs/triage.md](docs/triage.md)).
- `Centipede/Player.swift` — `Player.State` enum, `apply()` reconciles incoming zone snapshots.
- `Centipede/Views/MenuBarLabel.swift` — menubar icon (custom Centipede glyph + tooltip + state-based tint).
- `Centipede/Views/States/*.swift` — one view per `Player.State`.
- `Centipede/PlaybackCoordinator.swift` — owns the queue subscription, album lookup, artwork fetches and click-to-jump between the hub and `Player`.
- `Centipede/PlaybackList.swift` — pure logic choosing album track list vs. play queue vs. nothing; keeps session play history.
- `Centipede/Views/PopoverShell.swift` — fixed-width popover sizing + shell used by every state.
- `Centipede/Views/NowPlayingView.swift` — the Playing/paused state; composes the pieces in `Views/NowPlaying/`.
- `Centipede/Views/NowPlaying/*.swift` — header, progress row, controls row, track list section, list rows.
- `Centipede/Views/Components.swift` — shared controls such as `TransportButton`.
- `Centipede/Settings/` — `Preferences` (`@AppStorage` toggles: launch at login, track list, lengths, position, volume slider) and `SettingsView`.
- `Centipede/Fixtures/Fixtures.swift` — fixture states for UI screenshots (UITest host only).
- `Packages/CentipedeKit/Sources/CentipedeCore/CentipedeConfig.swift` — config file schema + load/save.
- `Packages/CentipedeKit/Sources/CentipedeCore/CentipedePaths.swift` — every `~/.config/centipede` path (config, tokens, hqplayer.json, moods).
- `assets/icons/CentipedeMenuBar.svg` — editable source for the menubar template glyph (`CentipedeMenuBar` imageset, 22×18 pt).
