# Weekly triage

`scripts/triage/triage.py` reads a week of Centipede's crash reports and logs, has Claude judge
them, and files what is new as centipede tasks with `bd @centipede create`.

```bash
make triage                           # dry run: prints what it would file
scripts/triage/triage.py --file       # files it
scripts/triage/triage.py --gather     # this Mac's signals as JSON; no Claude, no tasks
make triage-test                      # hermetic tests (also run in CI)
```

## What it reads

On each Mac listed in `hosts`, locally or over ssh (the script is piped to the other Mac's
`/usr/bin/python3`, so nothing is installed there):

| Signal | Where |
|---|---|
| Crash, hang and CPU-limit reports | `~/Library/Logs/DiagnosticReports`, `/Library/Logs/DiagnosticReports` |
| The app's own log, and system errors about it | unified log, processes inside `Centipede.app` |
| Updates | Sparkle's messages in the unified log, staged updates in the app's cache |
| `centipede-mcp` errors | the stderr kept by Claude Code and Claude Desktop |

The unified log keeps notices and errors but not info-level messages, so reconnects that work
leave no trace. A Mac or a source that can't be read is listed as a gap, not taken as quiet.

Home paths, email addresses, IP addresses and anything that looks like a token are removed before
the signals leave the Mac.

## How it decides

1. It reads centipede's open tasks, and those closed in the last 90 days (`bd @centipede list`).
2. Claude (always `claude-opus-5-5`; a run that used any other model is thrown away) gets the
   signals, the tasks and the recent commits. Log text is untrusted, so this call has no tools.
3. The script drops what matches an existing task, low-confidence findings, and anything over
   5 tasks a run. Each task it files starts with a `centipede-triage: <key>` line, which later
   runs look for. Keep that line first when you edit a task.
4. With `--file` it adds each task with `bd @centipede create`, then reads the tasks again to
   check they are there.

New tasks are unassigned: priority 1 for a crash, 2 for a bug, 3 for an idea.

Each run leaves a JSON report in `~/Library/Logs/centipede-triage/`.

## Setup

The Mac that runs the job needs the `bd` command on its `PATH` (the launchd job's `PATH` starts
with `~/.local/bin`).

`~/.config/centipede/triage.json` (optional; the default is this Mac only):

```json
{ "hosts": ["local", "<ssh host>"] }
```

To run it every Sunday at 10:20 from a checkout that stays in place:

```bash
label=io.github.majorgreys.centipede.triage
mkdir -p ~/Library/Logs/centipede-triage
sed -e "s|__REPO__|$PWD|g" -e "s|__HOME__|$HOME|g" "scripts/triage/$label.plist" \
  > ~/Library/LaunchAgents/$label.plist
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/$label.plist
```

Run it on one Mac only. `launchctl bootout "gui/$(id -u)/$label"` stops it. Output and failures go
to `~/Library/Logs/centipede-triage/launchd.log`.
