PROJECT = Drakar.xcodeproj
DERIVED_DATA = .build
BUNDLE_ID = io.mgcrea.Drakar

# The local packages, cheapest and most load-bearing first. Later ones join this list, `test`,
# `clean` and SWIFT_SRC as they arrive.
KIT = Packages/DrakarKit
MCP = Packages/DrakarMCP
REMOTE = Packages/DrakarRemote
# Not in `test` yet: it reaches swift-audio-models by a local path until 0.12.0 is tagged,
# and resolves mlx-swift, FluidAudio and WhisperKit. `swift test --package-path $(VOICE)`.
VOICE = Packages/DrakarVoice

# Mac only: a Developer ID app, never on the store, so there is no iOS destination and no
# `build-ios` (fleet-direct-conventions). DESTINATION stays a variable for an arm64/x86_64 pin.
SCHEME      ?= Drakar
APP_NAME    ?= Drakar
DESTINATION ?= platform=macOS
# SwiftTerm's pinned build plugin generates version and terminfo data. Headless
# xcodebuild cannot accept Xcode's interactive plugin trust prompt.
XCODE_PLUGIN_FLAGS = -skipPackagePluginValidation

.DEFAULT_GOAL := help

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

# ── Sparkle ───────────────────────────────────────────────────────────────────
#
# The updater, vendored rather than a Swift package, pinned by version AND digest
# identically to bastion, cupertino and armada. Fetched, never committed: Vendor/ is
# git-ignored, and a checkout reproduces the same framework from these two lines.
#
# Extracted into a throwaway directory and moved into place with `ditto`, then
# stamped, which is bastion's form rather than cupertino's `unzip -qo` in place:
# an interrupted in-place extraction leaves placeholder files where the
# framework's symlinks belong, and a Sparkle.framework without them links and
# then fails at launch. The stamp is what makes `make build` re-extract only on
# a version bump.
#
# DIVERGES from bastion and cupertino on where the tools land: Vendor/bin rather than
# .build/sparkle-cache/bin, as armada does. `make clean` removes .build but not the stamp,
# so in their layout a clean leaves a stamp claiming an extraction whose sign_update is
# gone — and `make appcast` is the target that needs it.
#
# XPCServices are stripped because they exist for sandboxed hosts and Drakar is
# not one; each would be one more binary a release audit had to pardon.
SPARKLE_VERSION   ?= 2.9.6
SPARKLE_SHA256    := 8d5fb41d960b43f4a68aa14126bf62b098544ec8d191cdcc73eb14e63a8e7606
SPARKLE_VENDOR    := Vendor
SPARKLE_FRAMEWORK := $(SPARKLE_VENDOR)/Sparkle.framework
SPARKLE_TOOLS     := $(SPARKLE_VENDOR)/bin
SPARKLE_STAMP     := $(SPARKLE_VENDOR)/.sparkle-$(SPARKLE_VERSION)

sparkle: $(SPARKLE_STAMP) ## Fetch the pinned Sparkle framework and verify its digest

$(SPARKLE_STAMP):
	@mkdir -p $(DERIVED_DATA)/sparkle-cache $(SPARKLE_VENDOR)
	@zip="$(DERIVED_DATA)/sparkle-cache/Sparkle-$(SPARKLE_VERSION).zip"; \
	[ -f "$$zip" ] || curl -fsSL -o "$$zip" \
		"https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-for-Swift-Package-Manager.zip"; \
	echo "$(SPARKLE_SHA256)  $$zip" | shasum -a 256 -c - >/dev/null \
		|| { echo "  Sparkle checksum mismatch — refusing to build against it"; rm -f "$$zip"; exit 1; }; \
	tmp=$$(mktemp -d "$${TMPDIR:-/tmp}/sparkle.XXXXXX") || exit 1; \
	trap 'rm -rf "$$tmp"' EXIT INT TERM; \
	ditto -x -k "$$zip" "$$tmp" || exit 1; \
	rm -rf $(SPARKLE_FRAMEWORK) $(SPARKLE_TOOLS); \
	mkdir -p $(SPARKLE_TOOLS); \
	ditto "$$tmp/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" $(SPARKLE_FRAMEWORK) || exit 1; \
	ditto "$$tmp/bin" $(SPARKLE_TOOLS) || exit 1
	@rm -rf $(SPARKLE_FRAMEWORK)/Versions/B/XPCServices
	@rm -f $(SPARKLE_VENDOR)/.sparkle-*
	@touch $(SPARKLE_STAMP)
	@echo "  Sparkle $(SPARKLE_VERSION) in $(SPARKLE_FRAMEWORK), tools in $(SPARKLE_TOOLS)"

# ── Build ─────────────────────────────────────────────────────────────────────

# XCARGS reaches xcodebuild as extra build settings. The root's `bundle` switches signing off
# through it (the root's `sign` signs, in one identity and one order), and CI's release job
# sets MARKETING_VERSION and CURRENT_PROJECT_VERSION through it, as armada's does.
XCARGS ?=

# Use the whole repository's commit count, like Bastion, Cupertino and release CI.
APP_BUILD := $(shell git rev-list --count HEAD 2>/dev/null)
VERSION_ARGS := $(if $(filter CURRENT_PROJECT_VERSION=%,$(XCARGS)),,$(if $(APP_BUILD),CURRENT_PROJECT_VERSION=$(APP_BUILD)))

build: sparkle ## Build the app in Debug
	xcodebuild build $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme $(SCHEME) \
		-configuration Debug -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) \
		$(VERSION_ARGS) $(XCARGS)

build-release: sparkle ## Build the app in Release (the root's build-release is the signed, shippable one)
	xcodebuild build $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme $(SCHEME) \
		-configuration Release -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) \
		$(VERSION_ARGS) $(XCARGS)

# ── Tests ─────────────────────────────────────────────────────────────────────
#
# `test` is the package suites. DrakarKit uses only local packages and has no
# networking, and its tests are where the model is argued about. DrakarMCP resolves
# swift-mcp-kit from GitHub, the one network fetch of the suite; once resolved, it runs
# offline too. `test-app` is the hosted suite, which needs Xcode and launches the app.

test: ## Run the DrakarKit, DrakarMCP and DrakarRemote tests (offline, no Xcode)
	swift test --package-path $(KIT)
	swift test --package-path $(MCP)
	swift test --package-path $(REMOTE)

# The hosted suite runs on the Mac someone is working at, so a test window is a `HostedWindow`,
# off every screen, and a document is shown through `HostedWindow.show`: a plain `NSWindow(`,
# an `openUntitledDocumentAndDisplay(true)` or a bare `showWindows()` draws over their work.
# Checked before every run, so the next helper written the old way fails here instead.
# Two exceptions, both by name. The benchmarks run only under `make bench` and
# `make bench-window` (`bench-redraws` stays off screen), never in `test-app`, and measure windows drawing on screen, so theirs
# are real ones. The
# MCP windows suite's stand-ins override `makeKeyAndOrderFront` to record it and never reach
# the window server; only that call is let through there.
hosted-windows-check: ## Fail on a hosted test that would draw on screen
	@bad=$$(grep -nE 'NSWindow\(|NSPanel\(|openUntitledDocumentAndDisplay\(true\)|showWindows\(\)|makeKeyAndOrderFront|orderFrontRegardless' \
		DrakarTests/*.swift | grep -vE '^DrakarTests/(SessionStreaming|ProjectWindow|MixedTranscript)Bench\.swift:' \
		| grep -vE '^DrakarTests/MCPWindowsTests\.swift:[0-9]+:[^(]*makeKeyAndOrderFront\((_ sender: Any\?|nil)\)'); \
	if [ -n "$$bad" ]; then echo "$$bad"; echo "Use HostedWindow (SupportKitTestHost)." >&2; exit 1; fi

# `xcodebuild test` on the app scheme does NOT run the local SPM test targets -- it reports
# green while skipping them -- so `test-all` invokes each half explicitly. A suite that
# silently stops running is worse than one that fails.
test-app: sparkle hosted-windows-check ## Run the app target's tests
	xcodebuild test $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme $(SCHEME) -destination 'platform=macOS' \
		-derivedDataPath $(DERIVED_DATA) $(VERSION_ARGS) $(XCARGS)

# Drakar for iPhone (DrakarMobile), for the Simulator, unsigned: what CI checks compiles.
# A device build signs automatically with the team's account; see the spec's §10.
build-mobile: ## Build Drakar for iPhone for the Simulator, unsigned
	xcodebuild build $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme DrakarMobile \
		-destination 'generic/platform=iOS Simulator' -derivedDataPath $(DERIVED_DATA)/mobile \
		CODE_SIGNING_ALLOWED=NO $(XCARGS)

# Its hosted suite, on a Simulator: what its model does with a stand-in connection. Not in CI,
# which only builds the app: booting a Simulator there costs more than the suite does.
MOBILE_DESTINATION ?= platform=iOS Simulator,name=iPhone 17 Pro
test-mobile: ## Run Drakar for iPhone's tests on a Simulator
	xcodebuild test $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme DrakarMobile \
		-destination '$(MOBILE_DESTINATION)' -derivedDataPath $(DERIVED_DATA)/mobile \
		CODE_SIGNING_ALLOWED=NO $(XCARGS)

test-all: test test-app test-mobile ## Every suite

# ── Drakar for iPhone on TestFlight ───────────────────────────────────────────
#
# The Mac app ships Developer ID through the root's `release`; only the iPhone app goes
# through App Store Connect. Its build number is the commit count, passed at archive time
# (VERSION_ARGS) as the Mac's is, so the pbxproj keeps 1 and nothing needs bumping; a
# second upload needs a new commit. `-allowProvisioningUpdates` with the API key creates the
# distribution certificate and App Store profile on first run. altool takes the key's id
# and finds the .p8 in ~/.appstoreconnect/private_keys.
ASC_KEY_ID     := MW93M7CHGP
ASC_ISSUER     := 69a6de86-015b-47e3-e053-5b8c7c11a4d1
ASC_KEY_PATH   := $(HOME)/.appstoreconnect/private_keys/AuthKey_$(ASC_KEY_ID).p8
ASC_AUTH       := -authenticationKeyPath $(ASC_KEY_PATH) -authenticationKeyID $(ASC_KEY_ID) \
	-authenticationKeyIssuerID $(ASC_ISSUER)
ARCHIVE_IOS    := $(DERIVED_DATA)/DrakarMobile.xcarchive
EXPORT_IOS     := $(DERIVED_DATA)/export-ios

archive-ios: ## Archive Drakar for iPhone in Release, numbered by the commit count
	xcodebuild archive $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme DrakarMobile \
		-configuration Release -destination 'generic/platform=iOS' -archivePath $(ARCHIVE_IOS) \
		-derivedDataPath $(DERIVED_DATA)/mobile -allowProvisioningUpdates $(ASC_AUTH) \
		$(VERSION_ARGS) $(XCARGS)

export-ios: archive-ios ## Export a signed .ipa for App Store Connect
	rm -rf $(EXPORT_IOS)
	xcodebuild -exportArchive -archivePath $(ARCHIVE_IOS) -exportOptionsPlist ExportOptions-Mobile.plist \
		-exportPath $(EXPORT_IOS) -allowProvisioningUpdates $(ASC_AUTH)

validate-ios: ## Validate the iPhone .ipa against App Store Connect
	xcrun altool --validate-app -f $(EXPORT_IOS)/DrakarMobile.ipa -t ios \
		--apiKey $(ASC_KEY_ID) --apiIssuer $(ASC_ISSUER)

upload-ios: ## Upload the iPhone .ipa to TestFlight
	xcrun altool --upload-app -f $(EXPORT_IOS)/DrakarMobile.ipa -t ios \
		--apiKey $(ASC_KEY_ID) --apiIssuer $(ASC_ISSUER)

# Each step a separate $(MAKE), so the order holds under `make -j` too.
testflight-ios: ## Archive, export, validate and upload Drakar for iPhone
	$(MAKE) export-ios
	$(MAKE) validate-ios
	$(MAKE) upload-ios

# Attaches to the Drakar already running, whichever build it is; for numbers worth comparing,
# run a Release build made here (`make build-release`); a notarized one should refuse the attach
# (hardened runtime, no get-task-allow), not tried.
# SECONDS_PROFILED is how long to record.
SECONDS_PROFILED ?= 30
profile: ## Time-profile the running Drakar's main thread (SECONDS_PROFILED=30)
	python3 -I scripts/profile.py --seconds $(SECONDS_PROFILED)

profile-jumps: ## Record 100 tile-to-draw intervals with Instruments on BENCH_HOST
	python3 scripts/bench-remote.py --profile

bench-indicator: ## Compare hosted and native atlas working indicators on BENCH_HOST
	python3 scripts/bench-remote.py --indicator

bench-predraw: ## Measure transcript jump work before Metal submission on BENCH_HOST
	python3 scripts/bench-remote.py --predraw

bench-native: ## Compare the transcript with a standalone Metal clear on BENCH_HOST
	python3 scripts/bench-remote.py --native

bench-timing: ## Compare isolated transcript jump display timing on BENCH_HOST
	python3 scripts/bench-remote.py --timing

bench-presentation: ## Compare moving and fixed transcript surfaces on BENCH_HOST
	python3 scripts/bench-remote.py --presentation

bench-jumps: ## Compare warm canvas jumps on BENCH_HOST
	python3 scripts/bench-remote.py --jumps

bench-canvas: ## Compare virtualized Core Graphics and Metal rows on BENCH_HOST
	python3 scripts/bench-remote.py --canvas

bench-remote-ui: ## Run hosted streaming and navigation tests on BENCH_HOST
	python3 scripts/bench-remote.py --ui

bench-remote: ## Compare transcript timeline paths on BENCH_HOST (default eva)
	python3 scripts/bench-remote.py

# The streaming benchmark, optimised as the app ships but testable, in a build folder of its
# own so it never rewrites the Release app that may be running. It prints BENCH lines.
# It compiles the whole test target in Release, which nothing else does: a test of code kept
# under `#if DEBUG` needs the same guard, or this stops building (DrivenHomeTests did).
bench: sparkle ## Main-thread cost of a session streaming on screen (prints BENCH figures)
	TEST_RUNNER_DRAKAR_BENCH=1 xcodebuild test $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme $(SCHEME) \
		-configuration Release ENABLE_TESTABILITY=YES -destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)/bench -only-testing:DrakarTests/SessionStreamingBench \
		$(VERSION_ARGS) $(XCARGS) \
		| grep -E 'BENCH|error:|failed|TEST (SUCCEEDED|FAILED)'

# Whole project windows rather than one session pane: 1, 4 and 8 of them, small and large,
# with sidebars listing sessions that write meanwhile. About four minutes, a window on screen.
bench-window: sparkle ## Main-thread cost of whole project windows, by their number and size
	TEST_RUNNER_DRAKAR_BENCH=1 xcodebuild test $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme $(SCHEME) \
		-configuration Release ENABLE_TESTABILITY=YES -destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)/bench -only-testing:DrakarTests/ProjectWindowBench \
		$(VERSION_ARGS) $(XCARGS) \
		| grep -E 'BENCH|error:|failed|TEST (SUCCEEDED|FAILED)'

# What one defaults write, one agent's token count and one letter typed cost eight project
# windows. Off screen, about a minute once built.
bench-redraws: sparkle ## Main-thread cost of one small change across eight project windows
	TEST_RUNNER_DRAKAR_BENCH=1 xcodebuild test $(XCODE_PLUGIN_FLAGS) -project $(PROJECT) -scheme $(SCHEME) \
		-configuration Release ENABLE_TESTABILITY=YES -destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA)/bench -only-testing:DrakarTests/RedrawTriggerBench \
		$(VERSION_ARGS) $(XCARGS) \
		| grep -E 'BENCH|error:|failed|TEST (SUCCEEDED|FAILED)'

# ── Build and relaunch ────────────────────────────────────────────────────────
#
# Copy-paste block, identical in every Mac app here. The canonical copy lives in
# ~/.claude/skills/appshot-screenshot-pipeline/assets/Makefile.run — take a fix there and
# bring it back, rather than letting the copies drift into that many dialects.
#
# It needs SCHEME, BUNDLE_ID and a `build` target. Everything else is a variable below, and
# an override goes *above* this block, never after it: `?=` only defers to an assignment
# make has already seen, so a later plain `=` wins and silently changes what runs.
#
# Quit before launching, because `open` on a bundle that is already running activates the
# existing process rather than launching the one just built. The build goes green, a window
# comes to the front, and it is yesterday's binary — which reads as "my fix did not work"
# rather than "the app never restarted". Graceful `quit` rather than `kill` so the app gets
# to save its documents; leading `-` so a first run with nothing to quit is not an error.
#
# The wait is not padding. `quit` returns before the process is gone, and `open` on a bundle
# that is still terminating fails outright with LaunchServices error -600 rather than
# launching — so without it the target trades a stale app for a broken one.
#
# The wait alone is not enough, though, which is what the retry below is for: `pgrep` going
# quiet means the process is gone, not that Launch Services has let go of it. It holds the
# dead instance's ASN a moment longer, and `open` resolves the bundle to that ASN and reports
# -600 for a process that has already exited. Retrying beats lengthening the wait, because it
# costs nothing in the common case where nothing was running to begin with.
#
# BUNDLE_ID is who the quit is addressed to, and is read out of the pbxproj rather than
# guessed from the scheme: the two need not agree, and an id nothing answers to turns the
# quit into a no-op that hands back the stale binary this block exists to prevent.
#
# QUIT_TIMEOUT is in quarter-seconds, so 40 is ten seconds.
APP_NAME      ?= $(SCHEME)
CONFIGURATION ?= Debug
APP_BUNDLE    ?= $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/$(APP_NAME).app
QUIT_TIMEOUT  ?= 40

quit: ## Quit the running app and wait for the process to go
	-@osascript -e 'tell application id "$(BUNDLE_ID)" to quit' 2>/dev/null
	@i=0; while pgrep -qx "$(APP_NAME)" && [ $$i -lt $(QUIT_TIMEOUT) ]; do \
		sleep 0.25; i=$$((i + 1)); \
	done

# The path goes through a shell variable rather than being named twice: a project that
# resolves its bundle with `xcodebuild -showBuildSettings` instead of a literal path would
# otherwise run xcodebuild a second time just to retry the `open`.
# ARGS reaches the app as launch arguments, which UserDefaults reads ahead of anything
# stored: `make run ARGS='-drakar.settingsPane about'` opens Settings on a pane without
# touching the stored defaults, so a forced pane never outlives the launch that forced it.
run: build quit ## Build and launch the app (ARGS='-drakar.settingsPane about')
	@app="$(APP_BUNDLE)"; open "$$app" --args $(ARGS) 2>/dev/null \
		|| { sleep 1; open "$$app" --args $(ARGS); }

# ── Formatting ────────────────────────────────────────────────────────────────
#
# `xcrun swift-format`, not Homebrew's SwiftFormat: it ships inside the toolchain, so every
# machine that can build the app already has it, and its lint mode carries enough rules that
# there is no SwiftLint to install either. Config is the repo root's `.swift-format`, which
# swift-format finds by walking up from each file -- no `--configuration` belongs here or in
# CI.
#
# Paths are relative to THIS makefile, because the root forwards with `make -C` and that
# chdirs first, and are spelled out rather than pointing `-r` at the parent. That is not
# tidiness: a SwiftPM package hides its dependencies' source under .build/checkouts, and
# swift-format has no ignore file, so a recursive walk from above reformats other people's
# code. The list is what `swift_src.py apps/apple` in fleet-apple-conventions computes;
# rerun it when a package is added.
SWIFT_SRC := \
	Drakar \
	DrakarMobile \
	DrakarMobileTests \
	DrakarNotifications \
	DrakarTests \
	$(KIT)/Package.swift \
	$(KIT)/Sources \
	$(KIT)/Tests \
	$(MCP)/Package.swift \
	$(MCP)/Sources \
	$(MCP)/Tests \
	$(REMOTE)/Package.swift \
	$(REMOTE)/Sources \
	$(REMOTE)/Tests \
	$(VOICE)/Package.swift \
	$(VOICE)/Sources \
	$(VOICE)/Tests

# swift-format's version follows whichever Xcode is selected, so a toolchain bump can
# reformat the whole tree with no change to `.swift-format` and turn the gate red on code
# nobody edited. Assert it, so that day arrives as a sentence rather than a mystery diff.
#
# One version since 2026-12-19: CI and a current Mac are both on Swift 6.4 (Xcode 27; the
# GitHub jobs run on the xcode-27 image, which macos-latest, on Xcode 26 and Swift 6.3, is
# not). Still a list: add a version only after linting this tree clean under it with
# `--strict`.
SWIFT_FORMAT_VERSIONS := 6.4
# Read off `swift --version`, never `swift-format --version`: Xcode 27's formatter reports
# the literal string `main`, which no pin can match. The compiler it ships inside is what
# decides its style, so that is the honest thing to assert.
#
# The assertion is fatal in CI and before anything is rewritten. A local lint under another
# toolchain only warns: it changes no file, and CI still lints under a listed version. $(1)
# is `fail` or `warn`. A macro each recipe calls rather than a shared prerequisite, which
# make would run once per invocation with whichever mode reached it first.
swift_format_guard = v="$$(xcrun swift --version 2>/dev/null \
	| sed -n 's/.*Apple Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)"; \
	ok=""; for w in $(SWIFT_FORMAT_VERSIONS); do \
	  case "$$v" in $$w|$$w.*) ok=1;; esac; \
	done; \
	if [ -z "$$ok" ]; then \
	  echo "Swift toolchain $${v:-unknown}, expected one of: $(SWIFT_FORMAT_VERSIONS) — the toolchain moved."; \
	  if [ -n "$$CI" ] || [ "$(1)" != warn ]; then \
	    echo "Reformat deliberately and add it to SWIFT_FORMAT_VERSIONS, or select a matching Xcode."; \
	    exit 1; \
	  fi; \
	  echo "Linting anyway. CI lints under $(SWIFT_FORMAT_VERSIONS) and may disagree."; \
	fi

swift-format-version:
	@$(call swift_format_guard,fail)

format-swift: ## Format the Swift half with swift-format
	@$(call swift_format_guard,fail)
	@xcrun swift-format format --in-place --recursive --parallel $(SWIFT_SRC)

# `--strict` is what makes this a gate: without it lint prints its findings and still exits
# 0, so CI would pass while reporting every violation it found.
format-swift-check: ## Fail on unformatted Swift
	@$(call swift_format_guard,warn)
	@xcrun swift-format lint --recursive --parallel --strict $(SWIFT_SRC)

# `git blame` walks straight into a reformat commit unless told not to, and the file that
# says so is per-clone config the repo cannot set for you. Empty until Drakar has one.
blame-setup: ## Teach git blame to skip the formatting-only commits
	@git -C ../.. config blame.ignoreRevsFile .git-blame-ignore-revs
	@echo "git blame will skip the commits in .git-blame-ignore-revs"

# ── Icon ──────────────────────────────────────────────────────────────────────

# The artwork is full bleed with its own square plate, so appshot only rasterises it: fraction
# 1.0, no plate, no tint. Flattened, because the glass is drawn over the plate's own dots and
# bends them, so the blades and the plate are one picture. design/drakar-icon.svg is written by
# the icon exploration's generator; edit that, not the SVG or the bundle.
icon: ## Rebuild Drakar.icon from design/drakar-icon.svg
	appshot icon build --from ../../design/drakar-icon.svg \
		--mark-fraction 1.0 --flatten \
		--out Drakar/Drakar.icon

# ── Screenshots ───────────────────────────────────────────────────────────────
#
# The canonical section from ~/.claude/skills/appshot-screenshot-pipeline/assets/
# Makefile.screenshots, its variables edited and nothing else. The app half is DemoSeed
# (Drakar/Screenshots), which runs the capture in a home folder of its own: it never reads
# or writes the person's preferences, transcripts or session host, so a capture runs beside
# their own Drakar without quitting it. Requires `appshot` on PATH (~/Projects/appshot,
# `make install`) and Screen Recording for the terminal that runs it.

# Each `name:stage` opens the app onto that screen via -ScreenshotStage (DemoSeed.Stage).
# Store ORDER is screens[] in the config, which stamps the 01-/02- prefix.
SCREENS = session:session agents:agents accounts:accounts review:review reviewed:reviewed moved:moved attention:attention changes:changes home:home

# Set to recapture a subset without touching the other captures:
#   make screenshots-capture SCREENS="home:home" PARTIAL=1
PARTIAL =

# Every flag the screens depend on, since one left out falls back to whatever this Mac
# has persisted. The accent is the asset's own (AccentColor), so only the text highlight,
# the locale and the scroll bars are pinned. Inner quotes single: the whole value is already
# inside --extra-args="…".
DEMO_ARGS = -ScreenshotMode YES \
            -AppleLocale en_US -AppleLanguages '(en)' \
            -AppleHighlightColor '0.698039 0.843137 1.000000 Blue' \
            -AppleShowScrollBars WhenScrolling

# Dark only, matching the config's "appearances": `appshot capture` does not read that key
# and defaults to dark AND light.
APPEARANCES = dark

# A floor, moot while READY is set: the app says when each screen exists (DemoSeed's
# ready file, once the tab's transcript is read and drawn).
SETTLE = 0.3

# Never take the screen: ScreenCaptureKit reads an occluded window, so a run photographs
# Drakar behind whatever you are working in. The app cooperates (DemoSeed): it never
# activates itself, forces controlActiveState to .key, holds off App Nap, and centres its
# window on -ScreenshotDisplay. --recolor-traffic-lights repaints the grey lights an
# inactive window gets; --no-wallpaper-tint switches the dark window's wallpaper tint off
# for the run and puts the person's setting back after. The goldens are from THIS mode: a
# focused capture against them fails on chrome nobody changed.
CAPTURE_FOCUS = --no-activate --recolor-traffic-lights --no-wallpaper-tint --capture-display builtin

READY = --ready-file

#   Screenshots/macos/screenshots.config.json  committed (text)
#   Screenshots/macos/golden/                  committed via GIT LFS (.gitattributes here)
#   Screenshots/macos/golden/manifest.json     committed as TEXT, the seal
#   Screenshots/macos/{source,appstore,diff}/  generated, gitignored (Screenshots/.gitignore)
SCREENSHOTS_DIR = Screenshots
MAC_DIR         = $(SCREENSHOTS_DIR)/macos
SOURCE_DIR      = $(MAC_DIR)/source
GOLDEN_DIR      = $(MAC_DIR)/golden
APPSTORE_DIR    = $(MAC_DIR)/appstore
DIFF_DIR        = $(MAC_DIR)/diff
CONFIG          = $(MAC_DIR)/screenshots.config.json

# The site's asset folder, owned by the pipeline: `compose website` deletes every .png in
# it before writing. No component uses the images yet.
WEBSITE_SCREENSHOTS_DIR = $(abspath ../website)/src/assets/screenshots

# The run block's bundle, so `make run` and a capture launch the same build.
APP_PATH = $(APP_BUNDLE)

.PHONY: screenshots screenshots-capture screenshots-check screenshots-update \
        screenshots-seal screenshots-selftest screenshots-appstore screenshots-website \
        screenshots-compose screenshots-doctor screenshots-clean

screenshots: build ## Capture, gate against goldens, and compose the store visuals
	appshot run \
		--app "$(APP_PATH)" \
		--config "$(CONFIG)" \
		--source "$(SOURCE_DIR)" \
		--golden "$(GOLDEN_DIR)" \
		--appstore-out "$(APPSTORE_DIR)" \
		--website-out "$(WEBSITE_SCREENSHOTS_DIR)" \
		--screens $(SCREENS) \
		--appearances $(APPEARANCES) \
		--extra-args="$(DEMO_ARGS)" \
		--settle $(SETTLE) $(READY) $(CAPTURE_FOCUS) \
		--wait \
		--require-manifest

screenshots-capture: build ## Capture only (no gate, no compose)
	appshot capture \
		--app "$(APP_PATH)" \
		--out "$(SOURCE_DIR)" \
		--config "$(CONFIG)" \
		--screens $(SCREENS) $(if $(PARTIAL),--partial) \
		--appearances $(APPEARANCES) \
		--extra-args="$(DEMO_ARGS)" \
		--settle $(SETTLE) $(READY) $(CAPTURE_FOCUS) \
		--wait

screenshots-check: ## Fail if the captures drifted from the goldens
	appshot check --source "$(SOURCE_DIR)" --golden "$(GOLDEN_DIR)" --config "$(CONFIG)" \
		--require-manifest

screenshots-update: ## Accept the current captures as the new goldens (review the diffs first!)
	appshot accept --source "$(SOURCE_DIR)" --golden "$(GOLDEN_DIR)"
	@$(MAKE) --no-print-directory screenshots-compose

screenshots-seal: ## Adopt the goldens on disk as the sealed baseline (one-time migration)
	appshot seal --golden "$(GOLDEN_DIR)"

screenshots-selftest: ## Prove the golden gate actually fails when it should
	appshot selftest --golden "$(GOLDEN_DIR)"

screenshots-appstore: ## Compose framed + captioned store visuals
	appshot compose appstore \
		--config "$(CONFIG)" --source "$(SOURCE_DIR)" --out "$(APPSTORE_DIR)"

screenshots-website: ## Emit bare app captures into the marketing site
	appshot compose website \
		--config "$(CONFIG)" --source "$(SOURCE_DIR)" --out "$(WEBSITE_SCREENSHOTS_DIR)"

screenshots-compose: screenshots-appstore screenshots-website ## Recompose both sets (no re-capture)

screenshots-doctor: ## Check the things that fail silently: font, permission, config
	appshot doctor --config "$(CONFIG)"

screenshots-clean: ## Remove generated captures and composites (keeps goldens)
	@rm -rf $(SOURCE_DIR) $(APPSTORE_DIR) $(DIFF_DIR)
	@echo "Removed generated screenshots. Goldens in $(GOLDEN_DIR) kept."

# ── Clean ─────────────────────────────────────────────────────────────────────

clean: ## Remove build products
	rm -rf $(DERIVED_DATA) $(KIT)/.build $(MCP)/.build

.PHONY: help sparkle build build-release build-mobile archive-ios export-ios validate-ios upload-ios testflight-ios test test-app test-mobile hosted-windows-check test-all profile bench bench-remote bench-remote-ui bench-canvas bench-jumps bench-presentation bench-timing bench-native bench-predraw bench-indicator profile-jumps bench-window bench-redraws quit run \
	swift-format-version format-swift format-swift-check blame-setup icon clean
