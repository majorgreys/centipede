#!/usr/bin/env bash
# Print the release notes for version X.Y.Z as markdown.
#
#   scripts/release-notes.sh X.Y.Z      (or: make release-notes VERSION=X.Y.Z)
#
# docs/release-notes/X.Y.Z.md wins when it exists: write one for a release that
# deserves more than a list. Otherwise the notes are built from the subjects of
# the commits since the previous release tag (conventional commits, one squash
# commit per PR): feat → New, fix → Fixed, perf → Improved. Other types (docs,
# chore, ci, test, build, refactor, style) are left out.
#
# scripts/publish.sh uses the output for the GitHub release and for the Sparkle
# update dialog.
set -euo pipefail

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "usage: $0 X.Y.Z" >&2; exit 2; }

cd "$(git rev-parse --show-toplevel)"

written="docs/release-notes/$VERSION.md"
if [ -f "$written" ]; then
    cat "$written"
    exit 0
fi

# The newest release tag reachable from HEAD, other than this version's own
# (which exists already when a publish is resumed).
prev="$(git tag --merged HEAD --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname \
    | grep -vx "v$VERSION" | head -n 1 || true)"
range="HEAD"
[ -z "$prev" ] || range="$prev..HEAD"

# section <heading> <type>: the subjects of that type, without the
# "type(scope): " prefix, first letter capitalised, oldest first. A "!" before
# the colon (breaking change) is accepted.
section() {
    local heading="$1" type="$2" lines
    lines="$(git log --reverse --no-merges --format='%s' "$range" \
        | sed -n -E "s/^$type(\([^)]*\))?!?: *(.+)$/\2/p" \
        | awk '{ print "- " toupper(substr($0, 1, 1)) substr($0, 2) }')"
    [ -n "$lines" ] || return 0
    printf '## %s\n\n%s\n\n' "$heading" "$lines"
}

body="$(section "New" feat; section "Fixed" fix; section "Improved" perf)"
if [ -n "$body" ]; then
    printf '%s\n\n' "$body"
else
    printf 'Maintenance release: no changes you should notice.\n\n'
fi

cat <<FOOTER
Centipede updates itself: **Check for Updates…** is in the popover's gear menu. For a new install see the [README](https://github.com/majorgreys/centipede#install).
FOOTER
if [ -n "$prev" ]; then
    printf '\n[All changes since %s](https://github.com/majorgreys/centipede/compare/%s...v%s)\n' "${prev#v}" "$prev" "$VERSION"
fi
