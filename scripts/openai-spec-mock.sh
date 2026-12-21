#!/usr/bin/env bash
# Run a validating mock of OpenAI's pinned OpenAPI spec on 127.0.0.1:4010, for
# the OpenAISpecContractTests.
#
#   scripts/openai-spec-mock.sh start   fetch the spec, install the mock, start
#                                       it in the background, wait for health,
#                                       print the URL
#   scripts/openai-spec-mock.sh stop    stop the mock this script started
#
# Mock choice: Steady (openai-oss-forks/steady on Deno), the tool OpenAI's own
# SDKs use (see openai/openai-go scripts/mock). Prism 5
# (@stoplight/prism-cli) loads the spec but does not validate requests against
# it: it answered 200 to {"model":5,"input":123}. Steady answers 400 with
# x-steady-error-* headers, and reports spec mismatches it will not reject
# (such as an unknown input item type) via x-steady-error-count.
# The Steady revision and Deno version below are the ones openai-go pins.
# Port 4010 (never the hub's 47731).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPEC="$ROOT/build/openai-spec/openapi-nowebhooks.yaml"
CACHE="$ROOT/build/steady"
PIDFILE="$ROOT/build/openai-spec/mock.pid"
LOG="$ROOT/build/openai-spec/mock.log"
HOST=127.0.0.1
PORT=4010
URL="http://$HOST:$PORT"

STEADY_REPO="https://github.com/openai-oss-forks/steady.git"
STEADY_REV="557276ca22e1d766404af7fd35ebfc1be3e83e62"
DENO_VERSION="2.7.11"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64)
    DENO_TARGET=aarch64-apple-darwin
    DENO_SHA256=2da6fd51ad6af3b8711ff327b448b76b1dc8ee75678842aff637b6827205d8bd ;;
  Darwin:x86_64)
    DENO_TARGET=x86_64-apple-darwin
    DENO_SHA256=a01abae36024b9a6cfa9ffa5fa8325d71993e115fb7a8ab79f2720fe83b7fb5b ;;
  *) echo "openai-spec-mock: unsupported platform $(uname -s):$(uname -m)" >&2; exit 1 ;;
esac

SRC="$CACHE/source-$STEADY_REV"
DENO_DIR_BIN="$CACHE/deno-$DENO_VERSION-$DENO_TARGET"
export DENO_DIR="$CACHE/deps-$STEADY_REV-$DENO_VERSION"
export DENO_NO_UPDATE_CHECK=1

TMPDIRS=()
cleanup_tmp() { [ ${#TMPDIRS[@]} -eq 0 ] || rm -rf "${TMPDIRS[@]}"; }
trap cleanup_tmp EXIT

# macOS has no timeout(1): run "$@" in its own process group and, after $1
# seconds, TERM then KILL the whole group (git-remote-https, deno and other
# grandchildren included). Returns 124 only when the watchdog fired.
run_with_timeout() {
  local secs="$1"; shift
  local fired; fired="$(mktemp "${TMPDIR:-/tmp}/openai-spec-mock.fired.XXXXXX")"; rm -f "$fired"
  set -m
  "$@" & local pid=$!
  set +m
  ( sleep "$secs" || exit 0; : > "$fired"; kill -TERM -- "-$pid" 2>/dev/null; sleep 3; kill -KILL -- "-$pid" 2>/dev/null ) >/dev/null 2>&1 &
  local watchdog=$!
  local rc=0
  wait "$pid" 2>/dev/null || rc=$?
  pkill -P "$watchdog" 2>/dev/null || true
  kill "$watchdog" 2>/dev/null || true
  wait "$watchdog" 2>/dev/null || true
  if [ -e "$fired" ]; then rm -f "$fired"; return 124; fi
  return "$rc"
}

install_mock() {
  mkdir -p "$CACHE"
  if [ ! -d "$SRC" ]; then
    local tmp; tmp="$(mktemp -d "$CACHE/src.XXXXXX")"; TMPDIRS+=("$tmp")
    git init -q "$tmp"
    run_with_timeout 180 git -C "$tmp" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 \
      fetch -q --no-tags "$STEADY_REPO" "$STEADY_REV" \
      || { echo "openai-spec-mock: failed to fetch Steady $STEADY_REV from $STEADY_REPO" >&2; exit 1; }
    git -C "$tmp" -c advice.detachedHead=false checkout -q --detach "$STEADY_REV" \
      || { echo "openai-spec-mock: failed to check out Steady $STEADY_REV" >&2; exit 1; }
    mv "$tmp" "$SRC"
  fi
  if [ ! -x "$DENO_DIR_BIN/deno" ]; then
    local tmp; tmp="$(mktemp -d "$CACHE/deno.XXXXXX")"; TMPDIRS+=("$tmp")
    curl --fail --silent --show-error --location --connect-timeout 20 --max-time 120 --retry 2 \
      "https://github.com/denoland/deno/releases/download/v$DENO_VERSION/deno-$DENO_TARGET.zip" -o "$tmp/deno.zip" \
      || { echo "openai-spec-mock: failed to download Deno $DENO_VERSION" >&2; exit 1; }
    [ "$(shasum -a 256 "$tmp/deno.zip" | cut -d' ' -f1)" = "$DENO_SHA256" ] \
      || { echo "openai-spec-mock: deno checksum mismatch" >&2; exit 1; }
    unzip -q "$tmp/deno.zip" -d "$tmp" || { echo "openai-spec-mock: failed to unzip Deno" >&2; exit 1; }
    rm -rf "$DENO_DIR_BIN"; mv "$tmp" "$DENO_DIR_BIN"
  fi
  run_with_timeout 180 "$DENO_DIR_BIN/deno" cache --quiet --frozen --config "$SRC/deno.json" "$SRC/cmd/steady.ts" >&2 \
    || { echo "openai-spec-mock: failed to cache Steady's dependencies" >&2; exit 1; }
}

healthy() { curl -sf -m 2 "$URL/_x-steady/health" >/dev/null 2>&1; }

start() {
  if healthy; then
    local pid=""; [ -f "$PIDFILE" ] && pid="$(cat "$PIDFILE")"
    if [ -n "$pid" ] && ps -p "$pid" -o command= 2>/dev/null | grep -q deno; then echo "$URL"; return; fi
    echo "openai-spec-mock: something we did not start already answers on $URL; stop it first" >&2
    exit 1
  fi
  if (exec 3<>"/dev/tcp/$HOST/$PORT") 2>/dev/null; then
    echo "openai-spec-mock: port $PORT is in use by something else; free it first" >&2
    exit 1
  fi
  rm -f "$PIDFILE"
  "$ROOT/scripts/openai-spec.sh" fetch >&2 || { echo "openai-spec-mock: failed to fetch the OpenAI spec" >&2; exit 1; }
  install_mock
  : > "$LOG"
  "$DENO_DIR_BIN/deno" run --cached-only --frozen --config "$SRC/deno.json" \
    --allow-read --allow-net --allow-env --allow-write "$SRC/cmd/steady.ts" \
    --host "$HOST" -p "$PORT" \
    --validator-query-array-format=brackets --validator-form-array-format=brackets \
    --validator-query-object-format=brackets --validator-form-object-format=brackets \
    "$SPEC" >"$LOG" 2>&1 &
  echo $! > "$PIDFILE"
  for _ in $(seq 1 150); do
    if healthy; then echo "$URL"; return; fi
    if ! kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
      cat "$LOG" >&2; echo "openai-spec-mock: mock exited" >&2; stop; exit 1
    fi
    sleep 1
  done
  cat "$LOG" >&2
  echo "openai-spec-mock: timed out waiting for the mock" >&2
  stop
  exit 1
}

stop() {
  if [ -f "$PIDFILE" ]; then
    kill "$(cat "$PIDFILE")" 2>/dev/null || true
    rm -f "$PIDFILE"
  fi
}

case "${1:-}" in
  start) start ;;
  stop) stop ;;
  *) echo "usage: $0 start|stop" >&2; exit 2 ;;
esac
