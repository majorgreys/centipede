# Releasing Centipede

This is for maintainers. A release is a signed `Centipede-X.Y.Z.zip` attached to GitHub release `vX.Y.Z` of [majorgreys/centipede](https://github.com/majorgreys/centipede/releases), plus an updated Sparkle `appcast.xml` on the `appcast` branch. The app reads the appcast from `https://raw.githubusercontent.com/majorgreys/centipede/appcast/appcast.xml` (`SUFeedURL` in `project.yml`).

> **WARNING: losing either key strands every existing install.**
> - The **Centipede Dev** signing identity: a new cert changes the designated requirement, so macOS resets the Local Network grant and Sparkle rejects the update as signed by a different identity.
> - The **Sparkle EdDSA private key**: installed apps only accept updates signed by the key matching their embedded `SUPublicEDKey`. Without it nobody can ship an update that existing installs will take; they would have to reinstall by hand.
>
> Keep both backed up somewhere safe, such as a password manager (below).

## One-time setup

1. **Back up the signing identity.** Export the "Centipede Dev" identity (cert plus private key) as a `.p12` from Keychain Access, or use the files in `~/.config/centipede/codesign/` (`centipede-dev.p12`, passphrase `centipede`). Store it in your password manager.
2. **Back up the Sparkle key.** Export it with Sparkle's tool (from `build/SourcePackages/artifacts/sparkle/Sparkle/bin/` after a build):

   ```bash
   generate_keys -x /path/to/ed25519.key
   ```

   Store the file's contents in your password manager.
3. **On a new release machine**, import the identity (idempotent):

   ```bash
   scripts/install-codesign-identity.sh --import path/to/centipede-dev.p12
   ```

   Set `CENTIPEDE_P12_PASSWORD` to skip the passphrase prompt. Plain `scripts/install-codesign-identity.sh` with no flag never regenerates an identity whose files already exist in `~/.config/centipede/codesign/`; it re-imports them.
4. **Place the Sparkle key file** at a path of your choice, mode `0600`, and export it:

   ```bash
   install -m 0600 ed25519.key ~/.config/centipede/sparkle/ed25519.key
   export SPARKLE_ED_KEY_FILE=~/.config/centipede/sparkle/ed25519.key
   ```

5. **Pin the identity.** Set `EXPECTED_LEAF` in `scripts/publish.sh` to the leaf hash of your "Centipede Dev" certificate. Sign any binary with it and read the hash from its designated requirement:

   ```bash
   cp /bin/echo /tmp/leaf-probe && codesign -f -s "Centipede Dev" /tmp/leaf-probe
   codesign -d -r- /tmp/leaf-probe   # ... certificate leaf = H"<40 hex chars>"
   ```

   `publish.sh` refuses to run while `EXPECTED_LEAF` is not a 40-character hex hash.

You also need the [GitHub CLI](https://cli.github.com/) (`gh`) logged in (`gh auth login`) with push access to `majorgreys/centipede`, and `origin` pointing at that repo.

## Why it is built this way

- **`--ed-key-file`, never `--account`.** `sign_update` / `generate_appcast` with `--account` read the key from the Keychain, which needs a GUI approval and is blocked over SSH. A key file works anywhere.
- **The `disable-library-validation` entitlement and the Sparkle re-sign.** "Centipede Dev" is self-signed, so there is no Team ID. Under the hardened runtime, library validation requires the app and every loaded framework to share a Team ID; Sparkle.framework (signed by its own developer) would be refused and the app would crash at launch. So Sparkle's nested code is re-signed with Centipede Dev (`scripts/resign-sparkle.sh`) and the app carries exactly `com.apple.security.cs.disable-library-validation` and nothing else (no `get-task-allow`). `publish.sh` fails the release if that changes.
- **No notarization.** There is no paid Apple account, so no Developer ID and no notarization.

## Publish

From a clean `main`:

```bash
export SPARKLE_ED_KEY_FILE=~/.config/centipede/sparkle/ed25519.key
make publish VERSION=0.2.0
```

`scripts/publish.sh` stops at the first failure and does, in order:

1. Refuses a dirty tree, a branch other than `main`, an `origin` that isn't `github.com/majorgreys/centipede`, a `HEAD` that differs from `origin/main` (push first), a version not matching `X.Y.Z`, an existing tag, an unset `EXPECTED_LEAF`, a missing or logged-out `gh`, or a missing / non-`0600` key file.
2. `make release` with `MARKETING_VERSION=X.Y.Z` and `CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD)`. These become `CFBundleShortVersionString` and `CFBundleVersion`.
3. Verifies the signature (`codesign --verify --deep --strict`, entitlements exactly the one key, hardened runtime). The app, the CLI helper and all five Sparkle components must be signed by the pinned Centipede Dev leaf certificate (`EXPECTED_LEAF` in `publish.sh`), not just by a cert with that name. A regenerated identity fails here on purpose: it would reset every TCC grant and break updates for installed apps. If you ever rotate the identity deliberately, update `EXPECTED_LEAF` and accept that existing installs strand.
4. Zips with `ditto` to `dist/Centipede-X.Y.Z.zip` and re-verifies an extracted copy.
5. Writes the release notes (see [Release notes](#release-notes)) and runs `generate_appcast` over a staging dir holding the new zip, the notes, plus the existing appcast fetched from the `appcast` branch (so older entries stay), then checks the new item specifically: https enclosure URL, non-empty `sparkle:edSignature` that the key file reproduces for the zip, matching length, embedded release notes, and no "does not match" key warning from `generate_appcast`.
6. Tags `vX.Y.Z`, pushes the tag, creates the GitHub release "Centipede X.Y.Z" with the notes as its body and the zip as an asset (`gh release create --verify-tag`, so gh never creates a tag of its own), then checks the asset is publicly downloadable (`curl -fsSIL`) and byte-identical to `dist/`.
7. Commits `appcast.xml` to the `appcast` branch (created as an orphan if absent) through a temporary worktree and pushes it.
8. Points the Homebrew cask at the release: `scripts/update-cask.sh` writes the version and the zip's sha256 into `Casks/centipede.rb`, and the script commits that as `chore(cask): centipede X.Y.Z` and pushes it to `main`. The release is already complete at this point, so a failure here is only a warning.

Dry run: `scripts/publish.sh 0.2.0 --dry-run` (or `make publish VERSION=0.2.0 DRY_RUN=1`) runs steps 1 to 5 and prints steps 6 to 8. Output lands in `dist/` (gitignored). In a dry run, being off `main` is a warning, and `CENTIPEDE_ALLOW_DIRTY=1` downgrades the clean-tree check to a warning.

Sparkle only fetches the feed and the archive over HTTPS, which `raw.githubusercontent.com` and GitHub release downloads provide.

## Release notes

`scripts/release-notes.sh X.Y.Z` (or `make release-notes VERSION=X.Y.Z`) prints the notes; run it before a publish to see what will go out. `publish.sh` puts the same text in the GitHub release and embeds it in the appcast, so Sparkle's update dialog shows it.

- **Generated by default** from the subjects of the commits since the previous release tag: `feat` commits go under "New", `fix` under "Fixed", `perf` under "Improved". Other types (`docs`, `chore`, `ci`, `test`, `build`, `refactor`) are left out. This is why squash subjects must be conventional commits that a user can read.
- **Hand-written when you want more:** commit `docs/release-notes/X.Y.Z.md` before publishing and it is used as is.

The notes in an appcast item are fixed once that appcast is published. To reword a release afterwards, edit the GitHub release (`gh release edit vX.Y.Z --notes-file …`).

## Homebrew cask

This repo is also the Homebrew tap: `Casks/centipede.rb` installs the release zip (see the README for the user's commands). Step 8 keeps it current. To redo it by hand, for example after its push failed:

```bash
scripts/update-cask.sh 0.2.0            # reads dist/Centipede-0.2.0.zip; or pass a zip path
git commit -m "chore(cask): centipede 0.2.0" Casks/centipede.rb && git push origin main
```

The cask removes the quarantine flag after install, because a self-signed app can never pass Gatekeeper. `brew style Casks/centipede.rb` lints it.

The cask commit lands on `main` after the tag, so `--resume` (which needs `HEAD` to be the tagged commit) no longer applies once step 8 has committed; finish with the two commands above instead.

## Recovering a failed publish

Steps 6 and 7 are not atomic. If a publish dies after the build (tag pushed but no release, release created but asset upload failed, appcast push rejected, ...), fix the cause and run:

```bash
make publish VERSION=0.2.0 RESUME=1     # or: scripts/publish.sh 0.2.0 --resume
```

`--resume` does not rebuild. It re-verifies `dist/Centipede-X.Y.Z.zip` (signature and pinned leaf) and `dist/appcast.xml` (signature reproduced by the key file), then redoes only what is missing:

- skips `git tag` / `git push` when `vX.Y.Z` already points at `HEAD` locally / on origin, and refuses if it points anywhere else;
- skips `gh release create` when the release already has `Centipede-X.Y.Z.zip`, uploads just the asset (`gh release upload`) when the release exists without it, publishes a draft left behind by an interrupted `gh release create` (`gh release edit --draft=false`), refuses if the release holds an incomplete or different-sized asset of that name, and creates the release when it is missing;
- requires the asset URL to be downloadable and identical to `dist/` before it touches the appcast;
- recommits the appcast, skipping the commit if the `appcast` branch already has it.

`HEAD` must still be the commit the build came from (the build number in the appcast is checked against `git rev-list --count HEAD`). If you need to change anything in the zip, delete the release and tag by hand and do a normal publish instead; never ship a different zip under a version whose appcast signature was already published.
