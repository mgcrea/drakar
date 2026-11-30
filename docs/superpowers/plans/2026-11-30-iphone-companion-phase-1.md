# Drakar for iPhone, phase 1: foundations and reading

> Implement inline in the main session, task by task, with one review pass over the full diff
> at the end (the person's standing rule). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** an iPhone paired with the Mac's Drakar by a QR code sees, through an end to end
encrypted relay, what wants the person (the Inbox, read-only), every session by project, and
a session's live transcript. Nothing is written to a session from the phone yet (phase 2);
nothing notifies yet (phase 3).

**Spec:** `docs/superpowers/specs/2026-11-29-iphone-companion-design.md`. Its §-numbers are
cited below; read §2 to §6 and §9 before Task 5.

**Architecture:** four new pieces and two widened ones.
- `DrakarRender` (new target in the DrakarKit package, macOS + iOS): the drawing models.
- `DrakarRemote` (new package, macOS + iOS): wire types, frame codec, HPKE channel, pairing.
- `apps/relay` (new Worker `drakar-relay`): one Durable Object per Mac.
- `apps/apple/DrakarMobile` (new iOS target in `Drakar.xcodeproj`).
- Widened: `DrakarMCP`'s `SessionSource` (§5.1), and the app's `SessionMCPSource`.
- New on the Mac: `apps/apple/Drakar/Remote/` (`Pairing`, `RelayConnection`, `RemoteLink`,
  `PhoneSettingsPane`).

**Tech stack:** Swift 6.3 (CI) / 6.4 (local), SwiftUI, CryptoKit (HPKE, X25519, HKDF,
ChaChaPoly), VisionKit (scanner), Swift Testing; TypeScript, Wrangler 4, Durable Objects
(SQLite), Vitest with `@cloudflare/vitest-pool-workers`.

## Global constraints

- **Never relaunch the person's Drakar.** No `make run`, `make quit`, `open` of a build. App
  tests are hosted (SupportKitTestHost) and must pass `make -C apps/apple hosted-windows-check`.
- **Another session works on `main` at the same time** (2026-11-30: Agy, PermissionSheet,
  Transcript.swift…). Build this on a branch in a worktree, `.claude/worktrees/iphone-phase-1`,
  and rebase on main before the merge.
- DrakarKit keeps zero dependencies. `DrakarRender` has none either. `DrakarRemote` has none
  beyond Foundation and CryptoKit.
- Every write still goes through the window's own call (spec anti-goals). Phase 1 adds no write
  from the phone; the `SessionSource` additions that write (`stop`, `mode`) are reached by MCP
  only until phase 2.
- **One network file on the Mac**: `apps/apple/Drakar/Remote/RelayConnection.swift` holds the
  only `URLSession` use outside `CLIUpdates.swift` (§9). `RemoteLink` constructs it only while a
  device is paired or a pairing runs.
- Nothing logs frame content, titles, prompts or transcript text: Logger category `Remote`,
  connection events and counts only. The Worker logs the same.
- Keychain: the Mac's key `io.mgcrea.Drakar.remote` (Release) / `io.mgcrea.Drakar.remote-dev`
  (Debug); the phone's in access group `75QE9PRT3V.io.mgcrea.Drakar.mobile.shared`,
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
- Defaults: `drakar.remote.relayHost` (default `relay.drakar.mgcrea.io`), the device list in
  `~/Library/Application Support/io.mgcrea.Drakar/remote/devices.json` (mode 0600, public keys
  and names only; never in iCloud KVS sync).
- Bundle ids are registered already (§10): `io.mgcrea.Drakar.mobile` (push on). Automatic
  signing, team 75QE9PRT3V. If Xcode ever signs with prefix `CDV6DT8QF2`, the legacy wildcard
  profile won: see §10.
- Swift 6.3 on CI: a `Task` inside a closure whose result type is generic needs
  `Task<Void, Never>` spelled out.
- `make -C apps/apple format-swift-check`, `make audit`, `make changelog-check` pass before each
  commit that touches what they read.
- Commit messages: the repo's conventional style (`feat(app): …`), no attribution trailer.
- The public wording (README, SECURITY, PLAN §5, privacy page, EULA, llms.txt) is the person's
  to approve: Task 9 drafts it in its own commit, and nothing is pushed.

## Review focus

1. **The relay must never be able to read or forge.** A frame that fails to open closes the
   connection; the pairing frame is sealed with a key the relay never sees; a swapped phone key
   is refused. Tests in Task 5.
2. **A device revoked mid-connection** gets nothing more: the Mac drops its channel and follows,
   the relay closes its socket. Tests in Tasks 6 and 7.
3. **Large transcripts**: a 5 MB session is paged, never sent whole; no frame passes 1 MiB.
   Tests in Tasks 5 and 7.
4. **The audit stays exact both ways**: a second `webSocketTask(` or a `URLSession` in another
   Mac file fails it, and so does an entitlements file or key not in its list. Tests in Task 9.
5. **Background sessions in the Inbox** are listed as not answerable, with what they wait for,
   and taking one into a window (phase 2) is not triggered by anything in phase 1.

---

### Task 1: `SessionSource` grows (DrakarMCP)

Spec §5.1. Useful to MCP alone; lands first.

**Files:** `Packages/DrakarMCP/Sources/DrakarMCP/SessionSource.swift`, `Waiting.swift`,
`Tools.swift`, `Encoding.swift`; tests `FakeSessionSource.swift`, `ReadToolsTests.swift`,
`WaitToolTests.swift`, `WriteToolsTests.swift`, new `ChangesTests.swift`.

- [ ] `SessionRow` gains `costUSD: Double?` and `lastLine: String?` (init defaults nil).
      `drakar_list_sessions` / `drakar_get_session` encode them (`costUSD`, `lastLine`), omitted
      when nil.
- [ ] `StartRequest` gains `mode: PermissionMode?` (`PermissionMode` is DrakarKit's; DrakarMCP
      already depends on DrakarKit). `drakar_start_session` takes an optional `mode` argument
      (`default`, `acceptEdits`, `plan`, `bypassPermissions`), refused unknown values with the
      list.
- [ ] `func stop(_ id: String) async throws` beside `interrupt` (which keeps the queue).
      `drakar_interrupt` keeps calling `interrupt`. No new MCP tool in phase 1.
- [ ] `func attention(includeBackground: Bool) async -> [AttentionItem]`; the existing
      `attention()` becomes an extension calling it with `false`. `AttentionItem` gains
      `answerable: Bool` (true for a window's pending item, false for elsewhere and background).
- [ ] `func changes() -> AsyncStream<SourceChange>`, `enum SourceChange { case sessions,
      attention }`. `drakar_wait` waits on it, with a 30 s re-check as a floor so a missed
      change cannot hang it; `pollInterval` goes.
- [ ] `func follow(_ id: String) -> AsyncThrowingStream<Transcript, Error>`: the current
      transcript first, then each change. Throws the refusal `transcript(of:)` would.
- [ ] Fake source implements all of it; tests: fields encoded and omitted, mode parsing and
      refusal, stop vs interrupt reach different calls, attention with and without background,
      wait wakes on a change and on the floor, follow yields then updates then finishes on end.
- [ ] `make -C apps/apple test`; commit `feat(mcp): cost, last line, start mode, stop, background attention and change streams in SessionSource`.

### Task 2: The app's source answers them

**Files:** `Drakar/MCP/SessionMCPSource.swift`, `SessionMCPSource+Rows.swift`; tests in
`DrakarTests/` beside the existing `SessionMCPSource` tests.

- [ ] Rows: `costUSD` from the window session's `TranscriptStatus.costUSD`, else the summary's
      (as `CostText` shows in the sidebar); `lastLine` from the last assistant text entry, first
      line, 140 characters, for window sessions; from the summary for the rest where it has one.
- [ ] `startOnMain` applies `request.mode` through the call the composer's mode picker makes,
      before the first send.
- [ ] `stopOnMain` = `interruptOnMain`'s checks, then `session.interrupt()` (drops the queue).
- [ ] `attentionOnMain(includeBackground:)`: in `case .background`, when the row's state is
      `.waiting`, emit `AttentionItem(session: row, kind: <from waitingFor>, answerable: false)`;
      `.permission` when the registry says permission, else `.question`.
- [ ] `changes()`: one `AsyncStream` per caller, fed by `withObservationTracking` over the same
      `OpenSessions` / registry / summaries reads `found(includeEnded:)` makes, re-armed per
      change, coalesced to 250 ms on the main actor. Ends when the caller's task is cancelled.
- [ ] `follow(_:)`: for `.window`, observe `item.session.displayedTranscript` (load history first
      as `transcriptSource` does); for `.monitored` and background local Claude, read the file
      once and re-read on the summary's modification date changing; refusals as
      `transcriptSource`.
- [ ] Hosted tests: each field, mode applied, stop drops the queue while interrupt keeps it,
      a waiting background row listed only with `includeBackground`, a change fires once for a
      burst, follow emits on a new entry.
- [ ] `make -C apps/apple test-app` (focused: `-only-testing:DrakarTests/SessionMCPSource…`);
      commit `feat(app): answer the new SessionSource fields and streams`.

### Task 3: `openWindow` from launch

Spec §5.3, risk 5.

**Files:** `Drakar/DrakarApp.swift`, `Drakar/ContentView.swift`, `Drakar/MCP/MCPWindows.swift`.

- [ ] Add a `@MainActor enum LaunchWindowOpener` capturing the scene's `openWindow` at launch:
      first try a `.task` / `onAppear` on a view inside the `Commands` (`NewWindowCommand` is
      already built at launch to fill the menu); if the hosted test shows it is not called
      before any window exists, use a hidden `Window` scene with `.defaultLaunchBehavior(.suppressed)`
      whose `openWindow` environment is read through an `@Environment` holder at scene
      construction. Keep whichever the test proves; note the other in the spec's departures.
- [ ] `WindowTabs.openWindow` is set from it at launch; the `?? openWindow` fallbacks stay.
- [ ] `MCPWindows.project(for:)`'s "Open a Drakar window once" refusal stays for the case the
      capture failed, logged once.
- [ ] Hosted test: with no window registered, `MCPWindows.project(for:)` opens one (behind,
      key window unchanged) instead of refusing.
- [ ] Commit `fix(app): open a project window for MCP when Drakar launched with none`.

### Task 4: `DrakarRender`

Spec §6.2.

**Files:** `Packages/DrakarKit/Package.swift`; move `Markdown.swift`, `MarkdownSection.swift`,
`Syntax.swift`, `Diff.swift`, `ToolKind.swift`, `JSONValue.swift` to
`Packages/DrakarKit/Sources/DrakarRender/`; their tests to `Tests/DrakarRenderTests/`;
`Sources/DrakarKit/DrakarKit.swift`.

- [ ] Checked 2026-11-30: those six reference nothing else in DrakarKit (`ToolKind` uses only
      `JSONValue`). `Presentation` and `ToolOutput` use `Transcript` and stay in DrakarKit.
- [ ] `Package.swift`: `platforms: [.macOS(.v26), .iOS(.v26)]`; products `DrakarKit`,
      `DrakarRender`; target `DrakarRender` (no dependencies), `DrakarKit` depends on it;
      `DrakarRenderTests`. The comment's "zero dependencies" sentence extended to say the one
      dependency is the package's own target.
- [ ] `DrakarKit.swift`: `@_exported import DrakarRender`, so the app and DrakarMCP compile
      unchanged. The `JSONValue` alias trick (`DrakarKit.JSONValue`) still resolves: check with
      `xcodebuild build` and DrakarMCP's tests, which spell `DrakarKit.JSONValue`.
- [ ] `swift build --package-path Packages/DrakarKit --triple arm64-apple-ios26.0` (or
      `xcodebuild -scheme DrakarRender -destination generic/platform=iOS`) builds `DrakarRender`
      for iOS; DrakarKit itself still builds for macOS only (it is never built for iOS).
- [ ] `SWIFT_SRC` gains nothing new (same package path); `make test` runs the new test target
      by itself (`swift test --package-path $(KIT)` runs all).
- [ ] Commit `refactor(kit): split the drawing models into DrakarRender, buildable for iOS`.

### Task 5: `DrakarRemote`

Spec §2, §4.

**Files:** new package `apps/apple/Packages/DrakarRemote/` (`Package.swift`, swift-tools 6.3,
`platforms: [.macOS(.v26), .iOS(.v26)]`, depends on `DrakarRender` by path for `ToolKind` and
`Diff` in `Item`); sources `Wire.swift`, `Item.swift`, `Frame.swift`, `Channel.swift`,
`Pairing.swift`, `Version.swift`; tests for each. Makefile: `REMOTE = Packages/DrakarRemote`,
`test` runs it, `SWIFT_SRC` lists it (rerun `swift_src.py` as fleet-apple-conventions says).

- [ ] `Version`: `major = 1`, `minor = 0`; `Hello { major, minor, appVersion, macName?,
      agentColors? }`.
- [ ] `Wire`: `Request { id: UInt32, body: RequestBody }`, `RequestBody` the phase 1 subset of
      §4.3 (`sessions`, `attention`, `projects`, `follow`, `earlier`, `unfollow`, `unpair`);
      phase 2's cases are declared but the Mac answers them `refused("Not in this version of
      Drakar.")` until then. `Response { id, result: ok | refused(String) | sessions(...) |
      attention(...) | projects(...) | page(...) }`. `Event` (`sessionsChanged`,
      `attentionChanged`, `items`, `licence`). Wire copies of `SessionRow`, `AttentionItem`,
      `ProjectRow`, `RunnerStatus` (not DrakarMCP's types: the phone does not link DrakarMCP).
      JSON, `Codable`, unknown enum cases decode to `.unknown` and are skipped.
- [ ] `Item` (§4.3): `id`, `kind` (`prompt`, `text`, `thinking`, `tool`, `question`, `plan`,
      `permission`, `turnEnd`, `error`, `compaction`, `queued`, `unknown`), and per kind its
      fields; tool: `ToolKind`, title, summary, status, output preview (≤ 2 KB), diff
      (≤ 400 lines, `moreLines`). `Page { items, hasEarlier }`.
- [ ] `Frame`: binary, clear header (1 byte version, 1 byte kind `data|notify|control`,
      16 bytes `to`: device id or zeros for the Mac) then ciphertext; `control` bodies are JSON
      in clear (`expect`, `revoke`, `register`, `offline`, `limited`, `ping`). Max 1 MiB,
      refused above.
- [ ] `Channel`: wraps CryptoKit `HPKE.Sender` / `HPKE.Recipient`, ciphersuite
      `.Curve25519_SHA256_ChachaPoly`, auth mode with both static keys,
      `info = "drakar-remote/1" ‖ macID ‖ deviceID`. First outgoing frame carries the
      encapsulated key; `seal`/`open` thereafter. Any open failure throws `ChannelError.tampered`
      and the channel is dead.
- [ ] `Pairing`: `PairingCode { relayHost, macID, macPublicKey, secret }` to and from the
      `drakar://pair?...` URL (base64url); `claimToken = HKDF<SHA256>(secret, info:
      "drakar-claim")`, `pairKey = HKDF(secret, info: "drakar-pair")`; `PairRequest
      { devicePublicKey, deviceID, name }` sealed with ChaChaPoly under `pairKey`; `Paired` back.
- [ ] Tests: round trips of every message; unknown case skipped; a frame over 1 MiB refused;
      channel round trip both ways; a flipped byte, a replayed first frame into a new channel, a
      reordered frame: all `tampered`; a `PairRequest` sealed with a key derived from another
      secret refused; a relay that substitutes its own device key cannot produce a sealed
      `PairRequest` (it has `claimToken` only: assert `claimToken` ≠ `pairKey` and that a
      request sealed with `claimToken` material fails).
- [ ] Commit `feat(remote): the wire, the channel and pairing for Drakar for iPhone`.

### Task 6: The relay Worker

Spec §3. Phase 1: claim, routing, offline, limits, revoke, `register` stored; `notify` answered
`control: limited` with reason "notifications arrive in a later version" (phase 3).

**Files:** `apps/relay/` (`package.json` `@mgcrea/drakar-relay`, scripts as `apps/api`'s:
`dev`, `release`, `test`, `typecheck`, `types`), `wrangler.jsonc` (account 0121e885…, name
`drakar-relay`, route `relay.drakar.mgcrea.io` custom domain, DO binding `RELAY` class
`MacRelay`, migration `new_sqlite_classes`, `observability`), `src/index.ts`, `src/relay.ts`,
`src/frame.ts`, `test/*.test.ts`, `vitest.config.ts`, `tsconfig.json`. Root: `Makefile`
`relay-deploy` (curl `/health` after, as `site-deploy`), `deploy` runs api, relay, site;
`.github/workflows/ci.yml` Node job runs `pnpm -C apps/relay typecheck` and `test`; production
deploy job deploys it.

- [ ] Endpoints and storage exactly as §3's table; bearer tokens compared by SHA-256 in constant
      time; the Mac's token hash set on first connect (TOFU) and immutable after.
- [ ] `acceptWebSocket` with tags `mac` / `device:<id>`, `setWebSocketAutoResponse("ping",
      "pong")`; `webSocketMessage` parses the clear header only, routes `data`, answers
      `offline(since)` when the target is absent, handles `control`.
- [ ] Limits: 1 MiB frame, 8 devices, 50 frames/s sustained per Mac (token bucket in memory,
      reset on wake), over → `control: limited`, dropped.
- [ ] `revoke(deviceID)` from the Mac only: delete row, close socket 4001.
- [ ] Logs: connect, close, refusals, counts; never a frame body.
- [ ] Tests (Miniflare DOs): TOFU then mismatch refused; claim once, expired, reused; routing
      both ways; offline; 1 MiB + 1 refused; 9th device refused; revoke closes and refuses the
      next connect; hibernation round trip (`runDurableObjectAlarm` / restart) keeps tokens.
- [ ] `pnpm -C apps/relay typecheck && pnpm -C apps/relay test`; commit
      `feat(relay): the Durable Object that carries Drakar for iPhone's frames`.
- [ ] **Deploy needs the person's go** (it goes live on a public hostname): ask, then
      `make relay-deploy`, `curl https://relay.drakar.mgcrea.io/health`. Check the new
      hostname with `dig @1.1.1.1`, never before the deploy (the NXDOMAIN cache trap in
      `docs/releasing.md`).

### Task 7: The Mac side

Spec §2, §5.2, §8. Reads only.

**Files:** `apps/apple/Drakar/Remote/` `Pairing.swift` (keys, `macID`, devices file, QR
payload, Forget All), `RelayConnection.swift` (the one socket: connect, backoff 1 s doubling to
60 s, reset on `NWPathMonitor` change and on `NSWorkspace.didWakeNotification`, protocol ping
every 30 s), `RemoteLink.swift` (channels per device, requests → `SessionSource`, follow →
`items` diffs, events from `changes()`), `ItemMapping.swift` (`Transcript.Entry` → `Item`,
using `Presentation` and `ToolOutput`), `PhoneSettingsPane.swift` (Settings › iPhone: Pair
iPhone with the QR and countdown, devices with Revoke, per-device switches greyed "in a later
version", Relay field under Advanced, Forget All), and the Settings tab entry beside MCP Server.
Tests in `DrakarTests/Remote/` with an in-process relay stand-in (a pair of async streams
speaking `Frame`).

- [ ] Starts at launch when `devices.json` lists a device, or when Pair iPhone is pressed; stops
      when the last device is revoked.
- [ ] Item mapping: by `Transcript.Entry.id`; diff successive transcripts by id and equality,
      emit `upserted` / `removed`, coalesced to 250 ms; `follow` sends the last 60 as a page;
      `earlier` pages back; a page never passes 512 KB (fewer items if needed).
- [ ] `licence` event from `allowsWork()` changes (greys the future composer; sent now so the
      phone shows it).
- [ ] Hosted tests: pairing end to end through the stand-in (QR → claim → sealed request →
      device stored); a wrong secret refused; requests answered from a fake `SessionSource`;
      follow emits upserts for a streaming entry at ≤ 4 Hz; a 5 MB transcript paged; revoke
      drops the channel; offline phone → frames dropped, nothing queued; `RelayConnection` not
      constructed with no device (the audit's runtime twin).
- [ ] Commit `feat(app): Settings › iPhone, pairing and the relay link (read-only)`.

### Task 8: The iPhone app

Spec §6, §10 demo mode.

**Files:** `apps/apple/DrakarMobile/` (`DrakarMobileApp.swift`, `Connection/`
(`MacConnection` protocol, `RelayMacConnection` over `URLSessionWebSocketTask` and `Channel`,
`DemoMacConnection` fixed data), `Pairing/` (scanner with VisionKit `DataScannerViewController`,
`drakar://pair` URL handling, keys in the shared Keychain group), `Inbox/`, `Sessions/`,
`Session/` (transcript list with `DrakarRender`'s `Markdown`, `Syntax`, `Diff`), `Settings/`,
`DrakarMobile.entitlements` (`keychain-access-groups` only in phase 1; `aps-environment` comes
with phase 3), `Assets.xcassets` (icon from the Mac's artwork)); `Drakar.xcodeproj`: target
`DrakarMobile` (iOS 26, iPhone, bundle `io.mgcrea.Drakar.mobile`, `MARKETING_VERSION` 1.0,
links `DrakarRender` and `DrakarRemote`), scheme `DrakarMobile`; tests target
`DrakarMobileTests` (view models on `DemoMacConnection`).

- [ ] Screens as §6.1 minus every write: Inbox rows show what is wanted, background rows "Open on
      Mac" disabled with "Coming in a later version"; Sessions; Session (live, paging earlier on
      scroll, composer absent); New Session absent; Settings (Mac, online/offline since,
      relay, App Lock, Unpair, "Try without a Mac" toggling demo).
- [ ] Offline and relay-unreachable states per §6.1.
- [ ] `-DemoMode` launch argument and the pairing screen's "Try without a Mac".
- [ ] Builds for the Simulator in CI: `xcodebuild build -scheme DrakarMobile -destination
      'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` added to the App job;
      `DrakarMobileTests` run on a Simulator in `make test-mobile` (local; CI later if the
      runner has the runtime).
- [ ] Check on the person's phone through the ios-device lane (install, launch with
      `-DemoMode`, screenshots), then paired with the Mac through the real relay once Task 6 is
      deployed.
- [ ] Commit `feat(mobile): Drakar for iPhone, reading`.

### Task 9: The audit and the claim

Spec §9.

**Files:** `scripts/audit-network.sh` and its tests in `scripts/`, `apps/apple/Makefile`
(the entitlements check at ~210 and `SWIFT_SRC`), then, in a separate commit for the person:
`README.md`, `SECURITY.md`, `PLAN.md` §5, `apps/website/src/pages/privacy.astro` (CLAIM and
date, new "Drakar for iPhone" section), `apps/apple/EULA` (network section),
`apps/website/public/llms.txt`.

- [ ] `OUTGOING` allowed in exactly `Services/CLIUpdates.swift` and `Remote/RelayConnection.swift`;
      in the latter exactly one `webSocketTask(with:`, no `data(for:`/`dataTask`, no
      `URLRequest(` but the one built from `RelaySettings.host`; `RelayConnection(` constructed
      only in `RemoteLink.swift`. The source scan excludes `apps/apple/DrakarMobile/` by name.
- [ ] Entitlements: `CODE_SIGN_ENTITLEMENTS` allowed only as
      `DrakarMobile/DrakarMobile.entitlements` (and in phase 3
      `DrakarNotifications/DrakarNotifications.entitlements`), never on the Drakar target's
      configurations; files exactly those plus `Drakar.entitlements`, each with its exact keys.
      Same rule in the Makefile.
- [ ] Bundle: rebuild Release (`make bundle ALLOW_PLACEHOLDER_KEYS=1`), measure Drakar's
      executable as the script's comment says, and replace its row with the exact new set.
- [ ] Script tests: each new row fails on the violation it names and passes on the tree.
- [ ] `make audit` green; commit `chore(audit): admit the relay connection and the iPhone targets, exactly`.
- [ ] Draft the wording commit `docs: the network claim with Drakar for iPhone's relay`;
      show the person the diff; do not push.

### Task 10: Docs, changelog, full suites

- [ ] `docs/remote.md` (pairing, relay, channel, offline, revoke, self-hosting, the protocol
      table as built); `docs/mcp.md` (new fields, `mode`); the spec's "Departures in the build"
      section with what Tasks 3 and 4 decided; CHANGELOG Unreleased entries (the MCP additions,
      Settings › iPhone, the openWindow fix).
- [ ] Full suites once: `make -C apps/apple test`, `make -C apps/apple test-app`,
      `make test-mobile`, `pnpm -C apps/relay test`, `pnpm -C apps/api test`, `make audit`,
      `make -C apps/apple format-swift-check`, `make changelog-check`. Known flakes: rerun alone
      before calling one a regression (memory: known-test-flakes).
- [ ] One review pass over the full branch diff (model one step down, effort high), fix inline.
- [ ] Rebase on main, merge by fast-forward with the person's go.

## By hand, owed by the person after the merge

- Pair their iPhone from Settings › iPhone of their real Drakar (after they relaunch it
  themselves into the build carrying this).
- Inbox, Sessions, a live transcript while a turn streams; a background session's row.
- Mac asleep → "offline since"; wake → back within seconds.
- Revoke from the Mac → the phone shows it is no longer paired.

## Cleanup of the spike

- [ ] `wrangler delete --name drakar-relay-spike` (Magenta Creations), once the overnight log
      is read and its numbers copied into the spec's risk table.
- [ ] Kill the probe (`pkill -f .claude/spikes/iphone/mac/probe`), delete
      `.claude/spikes/iphone/` (it holds the spike token).
- [ ] Ask the person to delete Drakar Spike from their phone (the real app reuses its bundle id,
      so installing DrakarMobile replaces it anyway).
