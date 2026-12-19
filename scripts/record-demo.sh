#!/bin/bash
# Record and render the README animation with Cap (https://cap.so, open
# source): the fixture app's `demo` state, clicked through by
# CentipedeUITests/testDemoRecording, recorded by Cap's CLI, then given a
# background, a smoothed cursor and zooms on the clicks, and exported.
#
#   scripts/record-demo.sh            record, then render
#   scripts/record-demo.sh render     render the last recording again
#   make demo
#
# Output: docs/images/demo.gif (for the README) and build/demo/demo.mp4.
# The Cap project stays in build/demo/demo.cap; open it in Cap to edit by hand.
#
# Like `make ui-shots`, recording takes over the pointer for about half a
# minute. The fixture app covers the desktop with a plain backdrop meanwhile,
# and only the popover's rectangle is recorded. The app under test is the
# fixture host (io.github.majorgreys.Centipede.uitest), never the real app.
#
# Needs Cap (brew install --cask cap) and Screen Recording permission for
# the terminal. DEMO_APPEARANCE=light|dark (default dark).
set -euo pipefail

cd "$(dirname "$0")/.."
APPEARANCE="${DEMO_APPEARANCE:-dark}"
DERIVED="${DERIVED:-build}"
WORK="$PWD/$DERIVED/demo"
PROJECT="$WORK/demo.cap"
GIF="${DEMO_GIF:-docs/images/demo.gif}"
CAP="${CAP_CLI:-/Applications/Cap.app/Contents/MacOS/cap-cli}"
MAX_SECONDS=90

[ -x "$CAP" ] || { echo "record-demo: Cap not found at $CAP (brew install --cask cap)" >&2; exit 1; }

record() {
    local test_pid="" recording=""
    cleanup() {
        [ -n "$recording" ] && "$CAP" record stop --path "$PROJECT" >/dev/null 2>&1 || true
        [ -n "$test_pid" ] && kill "$test_pid" 2>/dev/null || true
    }
    trap cleanup EXIT
    rm -rf "$WORK"
    mkdir -p "$WORK"

    # TEST_RUNNER_<NAME> reaches the UI test runner as <NAME>. The runner is
    # sandboxed, so it reports through its output (DEMO-FRAME, DEMO-DONE).
    TEST_RUNNER_CENTIPEDE_DEMO=1 TEST_RUNNER_CENTIPEDE_DEMO_APPEARANCE="$APPEARANCE" \
        xcodebuild test -project Centipede.xcodeproj -scheme CentipedeUITests -derivedDataPath "$DERIVED" \
        -only-testing:CentipedeUITests/PopoverScreenshotTests/testDemoRecording >"$WORK/test.log" 2>&1 &
    test_pid=$!

    wait_for() {   # wait_for <line prefix in the test log> <seconds>
        local n=0
        while ! grep -q "^$1" "$WORK/test.log"; do
            kill -0 "$test_pid" 2>/dev/null || { tail -30 "$WORK/test.log" >&2; echo "record-demo: the UI test ended early" >&2; exit 1; }
            n=$((n + 1))
            [ "$n" -gt $(($2 * 10)) ] && { echo "record-demo: timed out waiting for $1" >&2; exit 1; }
            sleep 0.1
        done
    }

    echo "record-demo: building and launching the fixture app…"
    wait_for DEMO-FRAME 600
    local x y w h screen
    read -r _ x y w h <<<"$(grep -m1 '^DEMO-FRAME' "$WORK/test.log")"
    screen="$("$CAP" targets screens --json | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')"

    echo "record-demo: recording $x,$y ${w}x$h"
    "$CAP" record start --detach --screen "$screen" --area "$x,$y,$w,$h" --path "$PROJECT" \
        --fps 60 --no-keyboard --no-automations --duration "$MAX_SECONDS" >"$WORK/record.log" 2>&1
    recording=1
    wait_for DEMO-DONE "$MAX_SECONDS"
    sleep 1
    "$CAP" record stop --path "$PROJECT" >>"$WORK/record.log" 2>&1
    recording=""
    wait "$test_pid" || { tail -30 "$WORK/test.log" >&2; echo "record-demo: the UI test failed" >&2; exit 1; }
    test_pid=""
    trap - EXIT
    "$CAP" project validate "$PROJECT" >/dev/null
}

render() {
    [ -d "$PROJECT" ] || { echo "record-demo: no recording at $PROJECT (run without 'render' first)" >&2; exit 1; }
    /usr/bin/python3 -I scripts/demo-edit.py "$CAP" "$PROJECT"
    "$CAP" export "$PROJECT" -o "$WORK/demo.mp4" --format mp4 --fps 60 --quality web >/dev/null
    mkdir -p "$(dirname "$GIF")"
    "$CAP" export "$PROJECT" -o "$GIF" --format gif --fps 15 --resolution 580x800 >/dev/null
    echo "record-demo: wrote $GIF ($(du -h "$GIF" | cut -f1 | tr -d ' ')) and $WORK/demo.mp4 ($(du -h "$WORK/demo.mp4" | cut -f1 | tr -d ' '))"
}

case "${1:-all}" in
    all) record; render ;;
    record) record ;;
    render) render ;;
    *) echo "usage: $0 [record|render]" >&2; exit 2 ;;
esac
