#!/bin/bash
# Xcode post-build phase for the Centipede target: copy the release helpers into
# Contents/Helpers/ and sign each with the app's identity (hardened runtime):
#   centipede      (CLI)         identifier io.github.majorgreys.centipede.cli
#   centipede-mcp  (MCP server)  identifier io.github.majorgreys.centipede.mcp
# The app never launches centipede-mcp; it ships so updates move it too. Xcode's
# own CodeSign step for the app runs after this phase and seals the helpers.
set -euo pipefail

# Ask SwiftPM where the product went: a multi-arch build lands in a different
# directory (.build/apple/Products/Release or .build/out/Products/Release,
# depending on the toolchain) than a host-arch one (.build/<triple>/release).
arch_flags=()
if [ "${CONFIGURATION:-}" = "Release" ]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi
bin_path="$(cd "$SRCROOT/Packages/CentipedeKit" && env -i HOME="$HOME" \
    PATH="/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin" \
    DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}" TMPDIR="${TMPDIR:-/tmp}" \
    swift build -c release ${arch_flags[@]+"${arch_flags[@]}"} --show-bin-path)"
dest_dir="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
for name in centipede centipede-mcp; do
    [ -x "$bin_path/$name" ] || { echo "error: $bin_path/$name missing; build-cli.sh did not run" >&2; exit 1; }
done
if [ -z "${CODE_SIGN_IDENTITY:-}" ] || [ "$CODE_SIGN_IDENTITY" = "-" ]; then
    # Ad-hoc is allowed only for CI test builds (`make test ADHOC_SIGNING=1`
    # sets CENTIPEDE_ALLOW_ADHOC_SIGNING=1), and never for Release: a real
    # build must carry the shared identity or the Local Network grant breaks.
    if [ "$CODE_SIGN_IDENTITY" = "-" ] && [ "${CENTIPEDE_ALLOW_ADHOC_SIGNING:-}" = "1" ] \
        && [ "${CONFIGURATION:-}" != "Release" ]; then
        echo "warning: signing the helpers ad-hoc (CENTIPEDE_ALLOW_ADHOC_SIGNING=1, CI only)" >&2
    else
        echo "error: CODE_SIGN_IDENTITY is empty or ad-hoc; the helpers must be signed with the shared identity" >&2
        exit 1
    fi
fi

embed() {
    local name="$1" identifier="$2"
    install -m 0755 "$bin_path/$name" "$dest_dir/$name"
    /usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" \
        --options runtime --identifier "$identifier" "$dest_dir/$name"
}

mkdir -p "$dest_dir"
embed centipede io.github.majorgreys.centipede.cli
embed centipede-mcp io.github.majorgreys.centipede.mcp
