#!/bin/bash
# Xcode post-build phase for the Centipede target, after Embed Frameworks and
# "Embed centipede CLI": re-sign Sparkle.framework's nested code with the app's
# identity, inside-out, hardened runtime on. Sparkle ships signed by its own
# developer; a self-signed app with a different (absent) Team ID has to carry
# components signed by the same identity.
# No --deep: each component is signed explicitly, innermost first. Leaves the
# centipede helper (embed-cli.sh) alone. Xcode's CodeSign of the app runs after
# this phase and seals everything.
set -euo pipefail

if [ -z "${CODE_SIGN_IDENTITY:-}" ] || [ "$CODE_SIGN_IDENTITY" = "-" ]; then
    # Ad-hoc is allowed only for CI test builds (`make test ADHOC_SIGNING=1`
    # sets CENTIPEDE_ALLOW_ADHOC_SIGNING=1), and never for Release: a real
    # build must carry the shared identity or the Local Network grant breaks.
    if [ "$CODE_SIGN_IDENTITY" = "-" ] && [ "${CENTIPEDE_ALLOW_ADHOC_SIGNING:-}" = "1" ] \
        && [ "${CONFIGURATION:-}" != "Release" ]; then
        echo "warning: re-signing Sparkle ad-hoc (CENTIPEDE_ALLOW_ADHOC_SIGNING=1, CI only)" >&2
    else
        echo "error: CODE_SIGN_IDENTITY is empty or ad-hoc; Sparkle must be signed with the shared identity" >&2
        exit 1
    fi
fi

fw="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
v="$fw/Versions/B"
[ -d "$v" ] || { echo "error: $v missing; Sparkle.framework was not embedded" >&2; exit 1; }

sign() {
    echo "resign-sparkle: $*"
    /usr/bin/codesign --force --sign "$CODE_SIGN_IDENTITY" --options runtime "$@"
}

sign "$v/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$v/XPCServices/Downloader.xpc"
sign "$v/Autoupdate"
sign "$v/Updater.app"
sign "$fw"
