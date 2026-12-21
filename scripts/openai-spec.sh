#!/usr/bin/env bash
# Fetch OpenAI's OpenAPI spec at a pinned commit, for contract tests.
# (The OpenAIResponses request types are hand-written; the generator drops
# fields of CreateResponse, so the spec is only used to check them.)
#
#   scripts/openai-spec.sh fetch            download + verify the pinned spec
#   scripts/openai-spec.sh update <commit>  re-pin to <commit>, then fetch
#
# Output: build/openai-spec/openapi.yaml and openapi-nowebhooks.yaml.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PIN="$ROOT/Packages/CentipedeKit/OpenAPI/openai-spec.pin"
WORK="$ROOT/build/openai-spec"
SPEC_PATH="openapi.yaml"

need() {
  for tool in "$@"; do
    command -v "$tool" >/dev/null 2>&1 || { echo "openai-spec: missing required tool: $tool" >&2; exit 1; }
  done
}

pin_value() { sed -n "s/^$1=//p" "$PIN"; }

download() {
  mkdir -p "$WORK"
  curl --fail --silent --show-error --location --connect-timeout 20 --max-time 120 --retry 2 "https://raw.githubusercontent.com/openai/openai-openapi/$1/$SPEC_PATH" -o "$WORK/openapi.yaml"
}

fetch() {
  need yq curl shasum
  local commit sha got
  commit="$(pin_value commit)"; sha="$(pin_value sha256)"
  download "$commit"
  got="$(shasum -a 256 "$WORK/openapi.yaml" | cut -d' ' -f1)"
  if [ "$got" != "$sha" ]; then
    echo "openai-spec: sha256 mismatch for $commit (pinned $sha, got $got)" >&2
    rm -f "$WORK/openapi.yaml"
    exit 1
  fi
  yq 'del(.webhooks)' "$WORK/openapi.yaml" > "$WORK/openapi-nowebhooks.yaml"
  echo "openai-spec: fetched $commit"
}

update() {
  need curl shasum
  local commit="${1:-}"
  [ -n "$commit" ] || { echo "usage: $0 update <commit>" >&2; exit 2; }
  download "$commit"
  printf 'commit=%s\nsha256=%s\n' "$commit" "$(shasum -a 256 "$WORK/openapi.yaml" | cut -d' ' -f1)" > "$PIN"
  fetch
}

case "${1:-}" in
  fetch) fetch ;;
  update) shift; update "$@" ;;
  *) echo "usage: $0 fetch|update <commit>" >&2; exit 2 ;;
esac
