#!/usr/bin/env bash
# Build, sign and publish a Centipede release: a signed Centipede-X.Y.Z.zip as an
# asset of GitHub release vX.Y.Z (majorgreys/centipede), plus the Sparkle
# appcast on the `appcast` branch (the app's SUFeedURL reads it from there via
# raw.githubusercontent.com), then points the Homebrew cask
# (Casks/centipede.rb) at the new release.
#
#   scripts/publish.sh X.Y.Z [--dry-run | --resume]   (or: make publish VERSION=X.Y.Z)
#
# Needs SPARKLE_ED_KEY_FILE (Sparkle EdDSA private key file, mode 0600), the
# "Centipede Dev" signing identity, and `gh` logged in with push access to the
# repo. See docs/releasing.md.
#
# --dry-run runs steps 1-5 (everything local, output in dist/) and only prints
#   steps 6-8 (tag, push, release, appcast branch, cask). In dry-run the "must be on
#   main" check is a warning; CENTIPEDE_ALLOW_DIRTY=1 (dry-run only) downgrades
#   the clean-tree check to a warning too.
# --resume recovers a publish that failed after the build: it skips steps 2 and
#   5's regeneration, re-verifies dist/Centipede-X.Y.Z.zip and dist/appcast.xml,
#   then redoes only the steps 6-7 pieces that are not already done.
set -euo pipefail

usage() { echo "usage: $0 X.Y.Z [--dry-run | --resume]" >&2; exit 2; }

VERSION=""
DRY_RUN=0
RESUME=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --resume) RESUME=1 ;;
        -*) usage ;;
        *) [ -z "$VERSION" ] || usage; VERSION="$arg" ;;
    esac
done
[ -n "$VERSION" ] || usage
[ "$DRY_RUN" -eq 0 ] || [ "$RESUME" -eq 0 ] || usage

REPO_SLUG="majorgreys/centipede"
DOWNLOAD_PREFIX="https://github.com/$REPO_SLUG/releases/download/v$VERSION/"
TAG="v$VERSION"
# Leaf certificate hash of the shared "Centipede Dev" identity. Every artifact
# must be signed by exactly this leaf, not merely by something named Centipede
# Dev. A regenerated identity fails here on purpose: it would also reset every
# TCC grant and break updates for installed apps.
EXPECTED_LEAF="75bb43315da82c0d6dcba86cd2d54a1ea729b41d"

cd "$(git rev-parse --show-toplevel)"
ROOT="$PWD"
DIST="$ROOT/dist"
ZIP="$DIST/Centipede-$VERSION.zip"
# Release notes (scripts/release-notes.sh): the GitHub release body and, embedded
# in the appcast, what Sparkle's update dialog shows.
NOTES="$DIST/Centipede-$VERSION.md"
APP="$ROOT/build/Build/Products/Release/Centipede.app"
SPARKLE_BIN="$ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin"
EXPECTED_URL="${DOWNLOAD_PREFIX}Centipede-$VERSION.zip"

die() { echo "publish: error: $*" >&2; exit 1; }
warn() { echo "publish: warning: $*" >&2; }
step() { echo; echo "==> $*"; }
# Mutating commands (steps 6-7) go through run(): printed in dry-run, executed otherwise.
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] would run:'; printf ' %q' "$@"; echo
    else
        "$@"
    fi
}

verify_dir=""
WT_PARENT=""
WT=""
cleanup() {
    if [ -n "$WT" ] && [ -n "$WT_PARENT" ]; then
        git worktree remove --force "$WT" >/dev/null 2>&1 || true
    fi
    [ -z "$WT_PARENT" ] || rm -rf "$WT_PARENT"
    [ -z "$verify_dir" ] || rm -rf "$verify_dir"
}
trap cleanup EXIT

# --- 1. Preconditions ---------------------------------------------------------
step "1. Preconditions"

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION '$VERSION' must match X.Y.Z"

if [ -n "$(git status --porcelain)" ]; then
    if [ "$DRY_RUN" -eq 1 ] && [ "${CENTIPEDE_ALLOW_DIRTY:-}" = "1" ]; then
        warn "working tree is dirty (allowed by CENTIPEDE_ALLOW_DIRTY=1, dry-run only)"
    else
        die "working tree is dirty; commit or stash first"
    fi
fi

branch="$(git rev-parse --abbrev-ref HEAD)"
if [ "$branch" != "main" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
        warn "on branch '$branch', not main (a real publish refuses this)"
    else
        die "must be on main (on '$branch')"
    fi
fi

HEAD_SHA="$(git rev-parse HEAD)"

# origin must be the GitHub repo the release and the appcast go to.
origin_url="$(git remote get-url origin 2>/dev/null || true)"
case "$origin_url" in
    https://github.com/$REPO_SLUG|https://github.com/$REPO_SLUG.git|git@github.com:$REPO_SLUG|git@github.com:$REPO_SLUG.git|ssh://git@github.com/$REPO_SLUG|ssh://git@github.com/$REPO_SLUG.git) ;;
    *)
        if [ "$DRY_RUN" -eq 1 ]; then
            warn "origin is '$origin_url', not github.com/$REPO_SLUG (a real publish refuses this)"
        else
            die "origin is '$origin_url', not github.com/$REPO_SLUG"
        fi
        ;;
esac

if [ "$DRY_RUN" -eq 0 ]; then
    git fetch -q origin main || die "could not fetch origin/main"
    [ "$HEAD_SHA" = "$(git rev-parse origin/main)" ] \
        || die "HEAD is not origin/main; push (or pull) main first so the release matches what is on the server"
fi

# Tag state. A fresh publish refuses any existing tag. --resume accepts one only
# when it points at HEAD, so a resumed release is always the same commit.
LOCAL_TAG_SHA=""
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    LOCAL_TAG_SHA="$(git rev-parse "$TAG^{commit}")"
fi
REMOTE_TAG_SHA=""
if remote_tags="$(git ls-remote --tags origin "refs/tags/$TAG" "refs/tags/$TAG^{}" 2>/dev/null)"; then
    # Prefer the peeled line (annotated tags), else the direct one.
    REMOTE_TAG_SHA="$(awk '/\^\{\}$/ {p=$1} !/\^\{\}$/ {d=$1} END {print (p != "" ? p : d)}' <<<"$remote_tags")"
else
    if [ "$DRY_RUN" -eq 1 ]; then
        warn "could not reach origin to check for an existing $TAG"
    else
        die "could not reach origin to check for an existing $TAG"
    fi
fi
if [ "$RESUME" -eq 0 ]; then
    [ -z "$LOCAL_TAG_SHA" ] || die "tag $TAG already exists locally (use --resume to finish an interrupted publish)"
    [ -z "$REMOTE_TAG_SHA" ] || die "tag $TAG already exists on origin (use --resume to finish an interrupted publish)"
else
    [ -z "$LOCAL_TAG_SHA" ] || [ "$LOCAL_TAG_SHA" = "$HEAD_SHA" ] || die "local tag $TAG points at $LOCAL_TAG_SHA, not HEAD ($HEAD_SHA)"
    [ -z "$REMOTE_TAG_SHA" ] || [ "$REMOTE_TAG_SHA" = "$HEAD_SHA" ] || die "origin tag $TAG points at $REMOTE_TAG_SHA, not HEAD ($HEAD_SHA)"
    # A real failure always leaves a tag (step 6 tags before pushing or
    # uploading); without one, dist/ may hold a dry-run build of a dirty tree.
    [ -n "$LOCAL_TAG_SHA$REMOTE_TAG_SHA" ] || die "--resume: no $TAG tag locally or on origin; nothing to resume (run without --resume)"
fi

[[ "$EXPECTED_LEAF" =~ ^[0-9a-f]{40}$ ]] \
    || die "EXPECTED_LEAF is not set to the Centipede Dev leaf hash (edit scripts/publish.sh; see docs/releasing.md)"

# gh: `gh release create --verify-tag`, `gh release view --json`, `gh release edit`.
command -v gh >/dev/null 2>&1 || die "gh (GitHub CLI) is not installed"
# Capture first: `gh ... | grep -q` can SIGPIPE gh and trip pipefail.
gh_help=$(gh release create --help 2>/dev/null || true)
grep -q -- '--verify-tag' <<<"$gh_help" \
    || die "gh is too old (needs \`gh release create --verify-tag\`)"
if [ "$DRY_RUN" -eq 0 ]; then
    gh auth status --hostname github.com >/dev/null 2>&1 || die "gh is not logged in to github.com (run: gh auth login)"
fi

[ -n "${SPARKLE_ED_KEY_FILE:-}" ] || die "SPARKLE_ED_KEY_FILE is unset (path to the Sparkle EdDSA private key file)"
[ -f "$SPARKLE_ED_KEY_FILE" ] || die "SPARKLE_ED_KEY_FILE '$SPARKLE_ED_KEY_FILE' is not a file"
key_mode="$(stat -f '%Lp' "$SPARKLE_ED_KEY_FILE")"
[ "$key_mode" = "600" ] || die "SPARKLE_ED_KEY_FILE must be mode 0600 (is $key_mode)"

BUILD_NUMBER="$(git rev-list --count HEAD)"
echo "version $VERSION (build $BUILD_NUMBER), branch $branch$([ "$RESUME" -eq 1 ] && echo ', resuming')"

# --- signature checks (used on the built app and on the extracted zip) --------
require_leaf() {
    local what="$1" path="$2" req
    req="$(codesign -d -r- "$path" 2>&1)" || die "could not read the signature of $what"
    grep -qF "certificate leaf = H\"$EXPECTED_LEAF\"" <<<"$req" \
        || die "$what is not signed by the pinned Centipede Dev leaf ($EXPECTED_LEAF)"
}

check_signed_app() {
    local app="$1"
    codesign --verify --deep --strict "$app" || die "codesign --verify --deep --strict failed for $app"

    local ents
    ents="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)" || die "could not read entitlements of $app"
    if grep -q 'get-task-allow' <<<"$ents"; then
        die "app entitlements contain get-task-allow"
    fi
    local keys
    keys="$(entitlement_keys "$ents")" || die "could not parse entitlements"
    [ "$keys" = "com.apple.security.cs.disable-library-validation" ] \
        || die "app entitlements must be exactly com.apple.security.cs.disable-library-validation, got: $keys"
    plutil -extract 'com\.apple\.security\.cs\.disable-library-validation' raw -o - - <<<"$ents" | grep -qx true \
        || die "disable-library-validation is not true"

    # Capture first: `codesign | grep -q` can SIGPIPE codesign and trip pipefail.
    local info
    info="$(codesign -dvv "$app" 2>&1)"
    grep -q '^CodeDirectory .*flags=.*runtime' <<<"$info" || die "app is not signed with the hardened runtime"

    require_leaf "the app" "$app"
    local comp
    local fw="$app/Contents/Frameworks/Sparkle.framework"
    for comp in \
        "$fw" \
        "$fw/Versions/B/Autoupdate" \
        "$fw/Versions/B/Updater.app" \
        "$fw/Versions/B/XPCServices/Installer.xpc" \
        "$fw/Versions/B/XPCServices/Downloader.xpc" \
        "$app/Contents/Helpers/centipede" \
        "$app/Contents/Helpers/centipede-mcp"; do
        [ -e "$comp" ] || die "expected component missing: ${comp#$app/}"
        require_leaf "${comp#$app/}" "$comp"
    done

    require_helper "$app" centipede io.github.majorgreys.centipede.cli
    require_helper "$app" centipede-mcp io.github.majorgreys.centipede.mcp
    require_widget "$app"
}

# Entitlement plist XML (the argument) → its top-level keys, sorted,
# one per line.
entitlement_keys() {
    plutil -convert json -o - - <<<"$1" | /usr/bin/python3 -I -c \
        'import json,sys; print("\n".join(sorted(json.load(sys.stdin))))'
}

# The Now Playing widget: pinned leaf, identifier, hardened runtime, and
# exactly the sandbox + read-only ~/.config/centipede/widget/ exception (no
# get-task-allow).
require_widget() {
    local app="$1" what="Contents/PlugIns/CentipedeWidget.appex" path info ents keys paths
    path="$app/$what"
    [ -d "$path" ] || die "expected component missing: $what"
    require_leaf "$what" "$path"
    info="$(codesign -dvv "$path" 2>&1)" || die "could not read the signature of $what"
    grep -qx "Identifier=io.github.majorgreys.Centipede.widget" <<<"$info" \
        || die "$what is not signed with identifier io.github.majorgreys.Centipede.widget"
    grep -q '^CodeDirectory .*flags=.*runtime' <<<"$info" \
        || die "$what is not signed with the hardened runtime"
    ents="$(codesign -d --entitlements - --xml "$path" 2>/dev/null)" || die "could not read entitlements of $what"
    keys="$(entitlement_keys "$ents")" || die "could not parse entitlements of $what"
    [ "$keys" = "$(printf '%s\n' com.apple.security.app-sandbox \
        com.apple.security.temporary-exception.files.home-relative-path.read-only)" ] \
        || die "$what entitlements must be exactly the app sandbox and the widget-folder exception, got: $keys"
    plutil -extract 'com\.apple\.security\.app-sandbox' raw -o - - <<<"$ents" | grep -qx true \
        || die "$what is not sandboxed"
    paths="$(plutil -convert json -o - - <<<"$ents" | /usr/bin/python3 -I -c \
        'import json,sys; print(json.dumps(json.load(sys.stdin)["com.apple.security.temporary-exception.files.home-relative-path.read-only"]))')" \
        || die "could not read the file exception of $what"
    [ "$paths" = '["/.config/centipede/widget/"]' ] \
        || die "$what may read only /.config/centipede/widget/, got: $paths"
}

# An embedded helper: expected signing identifier, hardened runtime, and a
# universal (arm64 + x86_64) binary. The leaf is checked in check_signed_app.
require_helper() {
    local app="$1" name="$2" identifier="$3" path info archs
    path="$app/Contents/Helpers/$name"
    info="$(codesign -dvv "$path" 2>&1)" || die "could not read the signature of Contents/Helpers/$name"
    grep -qx "Identifier=$identifier" <<<"$info" \
        || die "Contents/Helpers/$name is not signed with identifier $identifier"
    grep -q '^CodeDirectory .*flags=.*runtime' <<<"$info" \
        || die "Contents/Helpers/$name is not signed with the hardened runtime"
    archs=" $(lipo -archs "$path" 2>/dev/null) " || die "lipo could not read Contents/Helpers/$name"
    [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] \
        || die "Contents/Helpers/$name is not universal (archs:$archs)"
}

verify_zip() {
    verify_dir="$(mktemp -d)"
    ditto -x -k "$ZIP" "$verify_dir"
    check_signed_app "$verify_dir/Centipede.app"
}

# Checks on dist/appcast.xml, about the NEW item specifically (not the whole feed).
verify_appcast() {
    local feed="$DIST/appcast.xml" line sig expect_sig
    [ -f "$feed" ] || die "$feed missing"
    if grep -o '<enclosure url="[^"]*"' "$feed" | grep -v '<enclosure url="https://' >/dev/null; then
        die "appcast contains a non-https <enclosure url>"
    fi
    line="$(grep -F "<enclosure url=\"$EXPECTED_URL\"" "$feed" || true)"
    [ -n "$line" ] || die "appcast has no <enclosure> for $EXPECTED_URL"
    sig="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$line")"
    [ -n "$sig" ] || die "the <enclosure> for $EXPECTED_URL has no sparkle:edSignature"
    grep -q "length=\"$(stat -f '%z' "$ZIP")\"" <<<"$line" || die "enclosure length does not match $ZIP"
    # Ed25519 is deterministic: the key file must reproduce the feed's signature.
    expect_sig="$("$SPARKLE_BIN/sign_update" -p --ed-key-file "$SPARKLE_ED_KEY_FILE" "$ZIP")" \
        || die "sign_update failed"
    [ "$sig" = "$expect_sig" ] || die "enclosure signature does not match what SPARKLE_ED_KEY_FILE produces for $ZIP"
    grep -q "<sparkle:shortVersionString>$VERSION<" "$feed" || die "appcast lacks shortVersionString $VERSION"
    grep -q "<sparkle:version>$BUILD_NUMBER<" "$feed" || die "appcast lacks sparkle:version $BUILD_NUMBER"
    grep -q '<description sparkle:format="markdown">' "$feed" || die "appcast has no embedded release notes"
    echo "$feed OK"
}

if [ "$RESUME" -eq 0 ]; then
    # --- 2. Release build -----------------------------------------------------
    step "2. make release"
    make release MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER"
    [ -d "$APP" ] || die "$APP missing after make release"

    built_short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
    built_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
    [ "$built_short" = "$VERSION" ] || die "built CFBundleShortVersionString is '$built_short', expected $VERSION"
    [ "$built_build" = "$BUILD_NUMBER" ] || die "built CFBundleVersion is '$built_build', expected $BUILD_NUMBER"

    # --- 3. Verify the signature ----------------------------------------------
    step "3. Verify signature"
    check_signed_app "$APP"
    echo "signature OK"

    # --- 4. Zip ---------------------------------------------------------------
    step "4. Zip"
    mkdir -p "$DIST"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    # The archive is what users get: verify the extracted copy, not just the build.
    verify_zip
    echo "$ZIP ($(du -h "$ZIP" | cut -f1)), extracted copy verified"
else
    step "2-5. Resume: re-verify dist/ instead of rebuilding"
    [ -f "$ZIP" ] || die "$ZIP missing; nothing to resume (run a normal publish)"
    verify_zip
    echo "$ZIP: extracted copy verified"
fi

# --- 5. Appcast ---------------------------------------------------------------
step "5. Appcast"
[ -x "$SPARKLE_BIN/generate_appcast" ] || die "Sparkle's generate_appcast not found in $SPARKLE_BIN (run make release so SPM resolves the Sparkle artifact bundle)"
[ -x "$SPARKLE_BIN/sign_update" ] || die "Sparkle's sign_update not found in $SPARKLE_BIN"

# Does the appcast branch exist on origin? Exit 2 means "no such ref"; any
# other failure (network, auth) aborts instead of silently starting a new feed.
appcast_branch_exists=0
if git ls-remote --exit-code --heads origin appcast >/dev/null 2>&1; then
    appcast_branch_exists=1
else
    rc=$?
    [ "$rc" -eq 2 ] || die "could not query origin for the appcast branch (git ls-remote exited $rc)"
fi

if [ "$RESUME" -eq 0 ]; then
    STAGE="$DIST/appcast-staging"
    rm -rf "$STAGE"
    mkdir -p "$STAGE"
    cp "$ZIP" "$STAGE/"

    # generate_appcast takes the release notes from a file named like the archive.
    scripts/release-notes.sh "$VERSION" > "$NOTES" || die "scripts/release-notes.sh failed"
    [ -s "$NOTES" ] || die "release notes are empty"
    cp "$NOTES" "$STAGE/"
    echo "release notes ($NOTES):"
    sed 's/^/    /' "$NOTES"

    # Keep earlier entries: seed the staging dir with the published appcast.
    # generate_appcast then appends the new item.
    if [ "$appcast_branch_exists" -eq 1 ]; then
        git fetch -q origin appcast:refs/remotes/origin/appcast
        git show origin/appcast:appcast.xml > "$STAGE/appcast.xml" || die "appcast branch has no appcast.xml"
        echo "seeded from origin/appcast ($(grep -c '<item>' "$STAGE/appcast.xml" || true) existing items)"
    else
        echo "no appcast branch on origin yet; generating a fresh appcast"
    fi

    # --maximum-versions 0: never prune earlier entries (their archives aren't in
    # the staging dir). --download-url-prefix only applies to the new item.
    gen_out="$("$SPARKLE_BIN/generate_appcast" --ed-key-file "$SPARKLE_ED_KEY_FILE" \
        --download-url-prefix "$DOWNLOAD_PREFIX" \
        --maximum-versions 0 \
        --embed-release-notes \
        "$STAGE" 2>&1)" || { echo "$gen_out" >&2; die "generate_appcast failed"; }
    echo "$gen_out"
    if grep -qi 'does not match' <<<"$gen_out"; then
        die "generate_appcast reported a key mismatch (SPARKLE_ED_KEY_FILE vs the app's SUPublicEDKey)"
    fi
    [ -f "$STAGE/appcast.xml" ] || die "generate_appcast did not produce appcast.xml"
    cp "$STAGE/appcast.xml" "$DIST/appcast.xml"
fi
verify_appcast
# --resume reuses dist/; the notes are rebuilt only if that file is gone (the
# appcast already carries the ones it was generated with).
[ -s "$NOTES" ] || scripts/release-notes.sh "$VERSION" > "$NOTES" || die "scripts/release-notes.sh failed"

# --- 6. Tag, push, GitHub release ---------------------------------------------
step "6. Tag, push, release"
if [ -n "$LOCAL_TAG_SHA" ]; then
    echo "tag $TAG already exists locally at HEAD; skipping git tag"
else
    run git tag "$TAG"
fi
if [ -n "$REMOTE_TAG_SHA" ]; then
    echo "tag $TAG already on origin at HEAD; skipping push"
else
    run git push origin "$TAG"
fi

# release_asset_state: prints "none" (no release), "draft-no-asset",
# "draft-ok", "no-asset" or "ok". `gh release create` makes a draft, uploads,
# then publishes, so an interrupted create can leave a draft behind.
# Anything but "release not found" (network, auth) aborts.
release_asset_state() {
    local json err
    err="$(mktemp)"
    if ! json="$(gh release view "$TAG" --repo "$REPO_SLUG" --json isDraft,assets 2>"$err")"; then
        if grep -qi 'release not found' "$err"; then
            rm -f "$err"; echo none; return
        fi
        cat "$err" >&2; rm -f "$err"
        die "could not query GitHub release $TAG"
    fi
    rm -f "$err"
    ASSET_NAME="Centipede-$VERSION.zip" ASSET_SIZE="$(stat -f '%z' "$ZIP")" /usr/bin/python3 -I -c '
import json, os, sys
r = json.load(sys.stdin)
prefix = "draft-" if r.get("isDraft") else ""
match = [a for a in r.get("assets", []) if a.get("name") == os.environ["ASSET_NAME"]]
if not match:
    print(prefix + "no-asset"); sys.exit()
a = match[0]
if a.get("state", "uploaded") != "uploaded" or int(a.get("size", -1)) != int(os.environ["ASSET_SIZE"]):
    print("mismatch"); sys.exit()
print(prefix + "ok")' <<<"$json"
}

if [ "$DRY_RUN" -eq 1 ]; then
    state="none"
else
    state="$(release_asset_state)"
fi
case "$state" in
    none)
        # --verify-tag: the tag was pushed above; never let gh create one.
        run gh release create "$TAG" "$ZIP" --repo "$REPO_SLUG" --verify-tag \
            --title "Centipede $VERSION" --notes-file "$NOTES"
        ;;
    no-asset|draft-no-asset)
        echo "release $TAG exists without Centipede-$VERSION.zip; uploading the asset"
        run gh release upload "$TAG" "$ZIP" --repo "$REPO_SLUG"
        if [ "$state" = "draft-no-asset" ]; then
            run gh release edit "$TAG" --repo "$REPO_SLUG" --draft=false
        fi
        ;;
    draft-ok)
        echo "draft release $TAG already has Centipede-$VERSION.zip; publishing it"
        run gh release edit "$TAG" --repo "$REPO_SLUG" --draft=false
        ;;
    ok)
        echo "release $TAG already has Centipede-$VERSION.zip; skipping"
        ;;
    mismatch)
        die "release $TAG has a Centipede-$VERSION.zip that is incomplete or a different size from $ZIP; delete that asset by hand (gh release delete-asset) and --resume"
        ;;
    *) die "unexpected release state '$state'" ;;
esac

# The appcast must never point at an asset that isn't downloadable, and the
# downloadable bytes must be the zip the appcast signature covers.
if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] would check: curl -fsSIL $EXPECTED_URL, and that the download matches $ZIP"
else
    curl -fsSIL "$EXPECTED_URL" >/dev/null || die "$EXPECTED_URL is not publicly downloadable; not touching the appcast"
    got="$(curl -fsSL "$EXPECTED_URL" | shasum -a 256 | cut -d' ' -f1)"
    [ "$got" = "$(shasum -a 256 < "$ZIP" | cut -d' ' -f1)" ] || die "the published asset differs from $ZIP; not touching the appcast"
fi

# --- 7. Appcast branch --------------------------------------------------------
step "7. Publish appcast to the appcast branch"
if [ "$DRY_RUN" -eq 1 ]; then
    WT="<temporary worktree>"
else
    WT_PARENT="$(mktemp -d)"
    WT="$WT_PARENT/appcast-wt"
fi
run git worktree add --detach "$WT"
if [ "$appcast_branch_exists" -eq 1 ]; then
    run git -C "$WT" checkout -B appcast origin/appcast
else
    # Orphan: the appcast branch carries only appcast.xml, no source history.
    # origin has no appcast branch, so a local one is a leftover from a failed
    # first publish; drop it so --orphan can recreate it.
    run git branch -D appcast >/dev/null 2>&1 || true
    run git -C "$WT" checkout --orphan appcast
    run git -C "$WT" rm -rfq --ignore-unmatch .
fi
run cp "$DIST/appcast.xml" "$WT/appcast.xml"
run git -C "$WT" add appcast.xml
if [ "$DRY_RUN" -eq 0 ] && git -C "$WT" diff --cached --quiet; then
    echo "appcast branch already has this appcast; nothing to commit"
else
    run git -C "$WT" -c commit.gpgsign=false commit -m "appcast: $TAG"
fi
run git -C "$WT" push origin appcast
run git worktree remove --force "$WT"
[ "$DRY_RUN" -eq 1 ] || WT=""

# --- 8. Homebrew cask ---------------------------------------------------------
step "8. Homebrew cask"
# The release and the appcast are published by now, so nothing here may fail
# the publish: a problem is a warning with the commands to finish by hand.
bump_cask() {
    scripts/update-cask.sh "$VERSION" "$ZIP" || return 1
    if git diff --quiet -- Casks/centipede.rb; then
        echo "Casks/centipede.rb already points at $VERSION"
    else
        git -c commit.gpgsign=false commit -q -m "chore(cask): centipede $VERSION" -- Casks/centipede.rb || return 1
    fi
    git push origin HEAD:main
}
if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] would run: scripts/update-cask.sh $VERSION $ZIP, then commit Casks/centipede.rb and push main"
elif ! bump_cask; then
    warn "the release is published, but the Homebrew cask was not updated. Finish by hand:"
    warn "  scripts/update-cask.sh $VERSION && git commit -m 'chore(cask): centipede $VERSION' Casks/centipede.rb && git push origin main"
fi

echo
if [ "$DRY_RUN" -eq 1 ]; then
    echo "dry run complete: $ZIP, $DIST/appcast.xml (nothing tagged or pushed)"
else
    echo "published $TAG"
fi
