SCHEME := Centipede
PROJECT := Centipede.xcodeproj
DERIVED := build
# Resolve Xcode. xcodebuild needs a FULL Xcode install, not the CLT-only
# `/Library/Developer/CommandLineTools` path. Priority:
#   1. Inherited DEVELOPER_DIR if the caller set one explicitly
#   2. /Applications/Xcode.app/Contents/Developer (typical install)
#   3. xcode-select -p — but ONLY if it doesn't point at CommandLineTools
# If none resolve to a real Xcode, the build fails with a clear error.
DEVELOPER_DIR ?= $(shell [ -d /Applications/Xcode.app/Contents/Developer ] && echo /Applications/Xcode.app/Contents/Developer || xcode-select -p 2>/dev/null | grep -v CommandLineTools)
ifeq ($(strip $(DEVELOPER_DIR)),)
$(error No usable Xcode found. Install Xcode.app to /Applications, set DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer, or `sudo xcode-select --switch /path/to/Xcode.app/Contents/Developer`)
endif
XCODEBUILD := DEVELOPER_DIR=$(DEVELOPER_DIR) xcodebuild
SWIFT := DEVELOPER_DIR=$(DEVELOPER_DIR) swift
PREFIX ?= $(HOME)/.local
BIN := $(PREFIX)/bin
# CentipedeKit builds the CLI + MCP and depends on the published RoonKit and
# HQPlayerKit packages (github.com/majorgreys).
KIT := Packages/CentipedeKit
KIT_PACKAGES := $(KIT)
KIT_RESOLVED := $(wildcard $(addsuffix /Package.resolved,$(KIT_PACKAGES)))

APPS_DIR ?= /Applications

.PHONY: all gen build release run run-release test ui-shots ui-shots-export demo clean kit-test ask-smoke triage triage-test \
        cli mcp install install-app install-cli install-mcp install-skill uninstall publish release-notes

all: build

# --- Mac app (Xcode) ---

# Package.resolved (repo root, tracked) pins the app project's SwiftPM deps
# (ViewInspector + the local packages' transitive deps). Seed it into the
# generated workspace: without a workspace-level file, Xcode 27 writes the
# app's pins into a local package's Package.resolved instead. After bumping a
# version in project.yml, copy the workspace file back to ./Package.resolved.
# scripts/check-pins.swift fails gen if a package pinned both here and in a
# local package's Package.resolved (KIT_RESOLVED) has a different
# version/revision.
XC_RESOLVED := $(PROJECT)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
gen:
	@for r in $(KIT_RESOLVED); do $(SWIFT) scripts/check-pins.swift Package.resolved $$r || exit 1; done
	xcodegen generate
	@mkdir -p $(dir $(XC_RESOLVED))
	cp Package.resolved $(XC_RESOLVED)

build: gen
	$(XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED) -configuration Debug build

# MARKETING_VERSION / CURRENT_PROJECT_VERSION (CFBundleShortVersionString /
# CFBundleVersion) pass through when given: `make release MARKETING_VERSION=0.2.0`.
VERSION_SETTINGS := $(if $(MARKETING_VERSION),MARKETING_VERSION=$(MARKETING_VERSION)) $(if $(CURRENT_PROJECT_VERSION),CURRENT_PROJECT_VERSION=$(CURRENT_PROJECT_VERSION))

release: gen
	$(XCODEBUILD) -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED) -configuration Release $(VERSION_SETTINGS) build

# ADHOC_SIGNING=1 signs ad-hoc instead of with "Centipede Dev", for CI
# runners that don't have the identity. Debug/test builds only: embed-cli.sh
# and resign-sparkle.sh still refuse ad-hoc without
# CENTIPEDE_ALLOW_ADHOC_SIGNING=1 and always refuse it for Release.
ADHOC_SETTINGS := $(if $(filter 1,$(ADHOC_SIGNING)),CODE_SIGN_IDENTITY=- CENTIPEDE_ALLOW_ADHOC_SIGNING=1)

test: gen
	$(XCODEBUILD) test -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED) $(ADHOC_SETTINGS)

# Screenshots of the real MenuBarExtra popover for every fixture state, light
# + dark, via XCUITest against CentipedeUITestHost (io.github.majorgreys.Centipede.uitest —
# never the real io.github.majorgreys.Centipede). Output: build/ui-shots/<state>-<light|dark>.png
# and build/ui-shots/metrics.json. Attachments are exported even if a test
# fails; make exits non-zero if the tests or the export fail.
UI_SHOTS := $(DERIVED)/ui-shots
UI_RESULT := $(DERIVED)/ui-shots.xcresult
ui-shots: gen
	rm -rf $(UI_RESULT) $(UI_SHOTS) $(UI_SHOTS).raw
	$(XCODEBUILD) test -project $(PROJECT) -scheme CentipedeUITests -derivedDataPath $(DERIVED) \
		-resultBundlePath $(UI_RESULT); status=$$?; \
	$(MAKE) --no-print-directory ui-shots-export; export_status=$$?; \
	if [ $$status -ne 0 ]; then exit $$status; fi; exit $$export_status

# Export step on its own (also re-exports an existing result bundle). Every
# UI test method shoots light + dark, so expect 2 PNGs per `func test_`.
# export-ui-shots.swift exits non-zero on 0 PNGs, fewer than expected, or a
# PNG/metrics count mismatch; xcresulttool failures fail the target too.
UI_SHOTS_EXPECT ?= $$(( $$(grep -c '^    func test_' CentipedeUITests/PopoverScreenshotTests.swift) * 2 ))
ui-shots-export:
	rm -rf $(UI_SHOTS).raw
	DEVELOPER_DIR=$(DEVELOPER_DIR) xcrun xcresulttool export attachments --path $(UI_RESULT) --output-path $(UI_SHOTS).raw
	$(SWIFT) scripts/export-ui-shots.swift $(UI_SHOTS).raw $(UI_SHOTS) --expect $(UI_SHOTS_EXPECT)
	rm -rf $(UI_SHOTS).raw

# The README animation (docs/images/demo.gif): the fixture app's `demo` state,
# clicked through by a UI test and recorded and edited with Cap
# (brew install --cask cap). Takes over the pointer like ui-shots.
# `scripts/record-demo.sh render` re-renders the last recording.
demo: gen
	scripts/record-demo.sh

run: build
	open $(DERIVED)/Build/Products/Debug/$(SCHEME).app

run-release: release
	open $(DERIVED)/Build/Products/Release/$(SCHEME).app

clean:
	$(XCODEBUILD) clean -project $(PROJECT) -scheme $(SCHEME) || true
	rm -rf $(DERIVED) $(PROJECT)
	for p in $(KIT_PACKAGES); do (cd $$p && $(SWIFT) package clean); done

# --- Weekly triage of crash reports and logs (docs/triage.md) ---

triage:
	@scripts/triage/triage.py

triage-test:
	/usr/bin/python3 -m unittest discover -s scripts/triage

# --- Swift package (CentipedeKit) ---

kit-test:
	@for p in $(KIT_PACKAGES); do echo "== $$p"; (cd $$p && $(SWIFT) test) || exit 1; done

# Developer-only live probe of the ChatGPT route (sign in from Settings first).
# Never run in CI. ARGS="--record DIR --model SLUG".
ask-smoke:
	swift run --package-path $(KIT) centipede-ask-smoke $(ARGS)

# Contract tests: the requests we send to OpenAI, validated against its pinned
# OpenAPI spec by a local Steady mock on 127.0.0.1:4010 (needs yq, git, curl).
openai-contract:
	@trap 'scripts/openai-spec-mock.sh stop' EXIT INT TERM; \
	scripts/openai-spec-mock.sh start && \
	OPENAI_SPEC_MOCK_URL=http://127.0.0.1:4010 $(SWIFT) test --package-path $(KIT) --filter OpenAISpecContractTests

# Release builds for the CLI + MCP server binaries.
cli:
	cd $(KIT) && $(SWIFT) build -c release --product centipede

mcp:
	cd $(KIT) && $(SWIFT) build -c release --product centipede-mcp

# --- Install / uninstall ---

install: install-app install-cli install-mcp

# Re-sign with the same stable identity the .app uses (see project.yml +
# scripts/install-codesign-identity.sh). Without this the binary's
# designated requirement defaults to its cdhash, which changes every
# rebuild and invalidates macOS Local Network grants — same root cause
# the app signing fixes.
CODESIGN_IDENTITY ?= Centipede Dev

install-cli: cli
	@mkdir -p $(BIN)
	install -m 0755 $(KIT)/.build/release/centipede $(BIN)/centipede
	codesign --force --sign "$(CODESIGN_IDENTITY)" $(BIN)/centipede
	@echo "installed: $(BIN)/centipede"

install-mcp: mcp
	@mkdir -p $(BIN)
	install -m 0755 $(KIT)/.build/release/centipede-mcp $(BIN)/centipede-mcp
	codesign --force --sign "$(CODESIGN_IDENTITY)" $(BIN)/centipede-mcp
	@echo "installed: $(BIN)/centipede-mcp"

# Agent skill (SKILL.md) for driving the CLI from Claude Code and other agents.
# The text is built into the binary; this writes ~/.claude/skills/centipede/SKILL.md
# (only when it changed). Override with SKILL_DIR=...
install-skill: install-cli
	$(BIN)/centipede skill install $(if $(SKILL_DIR),--dir "$(SKILL_DIR)")

# Drop the Release-config Centipede.app into /Applications. Quits any running
# instance first so the copy can replace the bundle in place.
install-app: release
	@codesign --verify --deep --strict $(DERIVED)/Build/Products/Release/$(SCHEME).app \
		|| { echo "install-app: the built app's signature is invalid; run 'make clean' and try again" >&2; exit 1; }
	-pkill -x Centipede
	rm -rf $(APPS_DIR)/$(SCHEME).app
	cp -R $(DERIVED)/Build/Products/Release/$(SCHEME).app $(APPS_DIR)/
	@echo "installed: $(APPS_DIR)/$(SCHEME).app"
	@echo "open it with: open $(APPS_DIR)/$(SCHEME).app"

uninstall:
	rm -f $(BIN)/centipede $(BIN)/centipede-mcp
	rm -rf $(APPS_DIR)/$(SCHEME).app
	@echo "removed: $(BIN)/centipede $(BIN)/centipede-mcp $(APPS_DIR)/$(SCHEME).app"

# --- Release ---

# Signed Sparkle release to GitHub Releases: `make publish VERSION=X.Y.Z`
# (DRY_RUN=1 for steps 1-5 only; RESUME=1 to finish an interrupted publish). See docs/releasing.md.
release-notes:
	@test -n "$(VERSION)" || { echo "usage: make release-notes VERSION=X.Y.Z" >&2; exit 2; }
	@scripts/release-notes.sh "$(VERSION)"

publish:
	@test -n "$(VERSION)" || { echo "usage: make publish VERSION=X.Y.Z [DRY_RUN=1]" >&2; exit 2; }
	scripts/publish.sh "$(VERSION)" $(if $(filter 1,$(DRY_RUN)),--dry-run) $(if $(filter 1,$(RESUME)),--resume)
