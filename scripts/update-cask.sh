#!/usr/bin/env bash
# Point the Homebrew cask (Casks/centipede.rb) at a release: sets `version`
# and the sha256 of that release's zip.
#
#   scripts/update-cask.sh X.Y.Z [path/to/Centipede-X.Y.Z.zip]
#
# The zip defaults to dist/Centipede-X.Y.Z.zip (what `make publish` leaves
# behind). Only edits the file; scripts/publish.sh commits and pushes it.
set -euo pipefail

die() { echo "update-cask: error: $*" >&2; exit 1; }

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "usage: $0 X.Y.Z [zip]" >&2; exit 2; }
VERSION="$1"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION '$VERSION' must match X.Y.Z"

cd "$(git rev-parse --show-toplevel)"
ZIP="${2:-dist/Centipede-$VERSION.zip}"
CASK="Casks/centipede.rb"
[ -f "$ZIP" ] || die "$ZIP not found"
[ -f "$CASK" ] || die "$CASK not found"

SHA="$(shasum -a 256 < "$ZIP" | cut -d' ' -f1)"
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "could not hash $ZIP"

# Exactly one `version "..."` and one `sha256 "..."` line, or the cask has
# changed shape and this script needs another look.
[ "$(grep -cE '^  version "[^"]*"$' "$CASK")" = 1 ] || die "$CASK: expected one version line"
[ "$(grep -cE '^  sha256 "[0-9a-f]{64}"$' "$CASK")" = 1 ] || die "$CASK: expected one sha256 line"

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
sed -E \
    -e "s/^  version \"[^\"]*\"\$/  version \"$VERSION\"/" \
    -e "s/^  sha256 \"[0-9a-f]{64}\"\$/  sha256 \"$SHA\"/" \
    "$CASK" > "$tmp"
grep -qxF "  version \"$VERSION\"" "$tmp" || die "version was not rewritten"
grep -qxF "  sha256 \"$SHA\"" "$tmp" || die "sha256 was not rewritten"
cat "$tmp" > "$CASK"

echo "$CASK: version $VERSION, sha256 $SHA"
