# Drakar for iPhone

## Why

Drakar's sessions run for a long time without the person: a turn that takes twenty minutes,
a session in the host's background, a Claude Code session on the runner. Each of them stops
the moment it wants something (a permission, a question, a plan to approve, an MCP server's
form, or a turn that ended by asking) and stays stopped until the person is back at the Mac.
The person wants to see those from their phone, answer them, read what a session did and
give it the next piece of work, without being at the desk.

Claude Code's Remote Control, which Drakar already exposes (`RemoteControl.swift`), covers
part of it: one Claude session at a time, each its own URL, nothing for Codex, Grok or
Antigravity, and no list of what wants the person across sessions. Drakar's MCP server
(`docs/mcp.md`) has the right verbs, but listens on 127.0.0.1 only, and an MCP client on a
phone is not the product.

So: a companion app on the iPhone, which reaches the person's Mac through a relay and sees
and steers what that Mac's Drakar holds, with notifications when a session wants them.

## Goals

- An iPhone app, free on the App Store, paired with one Mac's Drakar by a QR code.
- An Inbox of everything that wants the person, across every session Drakar knows of, each
  answerable where it stands: permissions, questions, plans, MCP forms, closing asks.
- The sessions, by project, with their state, agent, cost and last line; a session's live
  transcript; a composer that sends, queues, stops and sends now.
- Start a session in a project, on this Mac or on the runner.
- Notifications when a session wants the person and they are away from the Mac, with Allow,
  Deny and Reply on the notification itself.
- End to end encryption: the relay forwards what it cannot read.

## Non-goals (v1)

- Files, the editor, Git, Branches, History, rewind, fork, Review, fan-out, attachments,
  `/compact`, changing model or mode on a live session, permission rules, settings. All stay
  on the Mac.
- iPad layout, Live Activities, widgets, the Watch, Shortcuts (phase 4, §Phases).
- Pairing more than one Mac with a phone. The phone keeps its pairing in a list so a second
  is additive later, but the UI handles one.
- Reaching the Mac when it sleeps or Drakar is not running. The phone says the Mac is
  offline and since when; it does not wake it.
- A direct path on the local network. Everything goes through the relay, at home too.

## Anti-goals

- **A second way to write.** The phone's writes go through `SessionSource`, whose app-side
  implementation (`SessionMCPSource`) makes the call the window's own control makes. What the
  window refuses (licence gate, read-only session, held by another Drakar, running
  elsewhere, a Codex session on the runner) the phone is refused, with the window's
  sentence. A phone path reaching around `AgentSession` is a bug.
- **A relay that can read.** Session content (titles, folders, prompts, transcripts,
  answers, notification text) never crosses the relay in clear. The relay learns that a Mac
  and a phone talk, when, how much, from which addresses, and the phone's push token.
- **Content in logs.** Neither the app, the Mac side nor the Worker logs frame content or
  notification text. The Worker logs connection events and counts only.
- **Transcript text as instructions.** The phone shows transcripts; nothing in one ever
  triggers an action without the person's tap.

## Constraints

- **DrakarKit stays dependency-free and macOS-only.** Fifteen of its files need processes
  or `libproc` (`AgentProcess`, `ProcessRunner`, `ProcessTransport`, `ProcessAncestry`,
  `ClaudeTranslator`, `ClaudeLocator`, `CLIRelease`, `CLIVersion`, and `Host/`), and others
  reach them (`SessionIndex` → `ProcessAncestry`). The phone does not link it (§6).
- **One Xcode project.** The iPhone app and its notification extension are new targets in
  `apps/apple/Drakar.xcodeproj`, as the fleet does (Zapette's targets build for both
  platforms; Chevalet and Pupitre carry a second target with its own entitlements). The
  Makefile, `SWIFT_SRC`, the format gate, CI and the bump scripts are extended, not copied.
- **The network audit stays exact.** `scripts/audit-network.sh` and `Makefile` are narrowed
  to admit exactly what this adds, both ways (§9), never loosened to a pattern.
- **Writes need a window.** `SessionMCPSource` writes into a project window, opening one
  behind the others where none is (`MCPWindows.project(for:)`). The phone keeps that model:
  Drakar runs no session headless (§5.3).
- **CryptoKit only.** No hand-rolled protocol: HPKE (RFC 9180) as CryptoKit ships it, on
  iOS 26 and macOS 26, the floors both apps already have.
- **Swift 6.3 on CI.** The CI Xcode is older than the local one: a `Task` inside a closure
  whose result type is generic needs its type spelled out (see the 1.3.0 notes in
  `docs/releasing.md`).

## §1 Shape

```
 iPhone                         Cloudflare                      Mac
┌────────────────────┐        ┌──────────────────────┐        ┌─────────────────────────┐
│ DrakarMobile       │  wss   │ drakar-relay Worker  │  wss   │ Drakar.app              │
│  Inbox · Sessions  │◀──────▶│  Durable Object       │◀──────▶│  Remote/RemoteLink      │
│  Session · New     │        │  per Mac: routes      │        │   └ SessionSource       │
│ DrakarNotifications│◀─APNs──│  frames, sends APNs   │        │      (SessionMCPSource) │
│  (decrypts alerts) │        │  stores tokens only   │        │  Remote/RelayConnection │
└────────────────────┘        └──────────────────────┘        └─────────────────────────┘
        ▲  DrakarRemote (wire + crypto + pairing) and DrakarRender (drawing), shared  ▲
```

- **`DrakarRemote`** (new package, macOS 26 + iOS 26, no dependencies): the wire types,
  HPKE channel, pairing payloads, frame codec. Opens no socket: each app owns its own
  `URLSessionWebSocketTask`, so the Mac's lives in one audited file.
- **`DrakarRender`** (new target in the DrakarKit package, macOS 26 + iOS 26): what drawing
  a transcript needs and nothing that runs a process (§6.2). DrakarKit depends on it.
- **Mac side** (`apps/apple/Drakar/Remote/`): `RemoteLink` (serves paired devices from
  `SessionSource`), `RelayConnection` (the one WebSocket), `Pairing` (keys, QR, device
  list), `PhoneSettingsPane` (Settings › iPhone), `AwayNotifier` (decides what notifies).
- **iPhone side** (`apps/apple/DrakarMobile/`, `apps/apple/DrakarNotifications/`): the app
  and its Notification Service Extension.
- **Relay** (`apps/relay/`): a Worker with one Durable Object class, deployed to
  `relay.drakar.mgcrea.io` on the Magenta Creations account, separate from `apps/api` so
  nothing it does can touch licences.

## §2 Pairing and keys

**Identities.** The Mac has one static X25519 key pair for remote use, made the first time
Settings › iPhone pairs, kept in the login Keychain (`io.mgcrea.Drakar.remote`), and a
random 128-bit `macID`. Each phone has its own static X25519 pair, in the Keychain access group
`75QE9PRT3V.io.mgcrea.Drakar.mobile.shared`, which the app and its extension share, with
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (the extension must read it while the
phone is locked), and a random 128-bit `deviceID`. No App Group: the spike showed the
shared Keychain group is all the extension needs.

**Relay tokens.** Each side authenticates to the relay with a random 256-bit bearer token of
its own: one for the Mac, one per device. The Durable Object stores their SHA-256 only. A
token says who may connect where; it is not the content key.

**Pairing, step by step.**

1. Settings › iPhone › **Pair iPhone**. The Mac makes a 256-bit one-time `secret`, derives
   `claimToken = HKDF(secret, "drakar-claim")` and `pairKey = HKDF(secret, "drakar-pair")`,
   and sends the relay `expect(claimHash: SHA256(claimToken), expires: now + 10 min)` over
   its own connection (opened now if this is the first pairing; the Durable Object takes the
   Mac's token hash on its first connection, trust on first use, `macID` being unguessable).
2. The pane shows a QR of `drakar://pair?relay=<host>&mac=<macID>&key=<macPublicKey>&s=<secret>`
   (base64url), with the Mac's name, and a countdown. Nothing else carries the secret.
3. The phone scans it (Camera or the app's scanner), makes its key pair, `deviceID` and
   token, and connects to `/v1/claim/<macID>` presenting `claimToken` and its token's hash.
   The Durable Object checks the claim hash and expiry, stores the device, burns the claim,
   and upgrades the socket into a device socket.
4. The phone sends one frame sealed with ChaChaPoly under `pairKey`: its public key and its
   name ("Olivier's iPhone"). The relay holds `claimToken`, not `secret`, so it can neither
   read nor forge that frame, and so cannot swap the phone's key for its own.
5. The Mac opens it, stores the device (`deviceID`, public key, name, date), answers with a
   sealed `paired` frame, and the pane lists the device. From here every frame uses §4's
   channel.

No code to compare: the QR was read off the Mac's screen, which is the authentication.

**Revoke and unpair.** The pane lists devices with **Revoke**: the Mac tells the relay to
drop the device (token hash, push token, open socket) and forgets its public key. Unpair on
the phone does the same from its side and wipes its keys. **Forget All** in the pane also
replaces the Mac's key pair and `macID`, so a phone that kept anything has nothing left to
reach. A Mac whose Keychain item is gone re-pairs; there is no recovery.

## §3 The relay

**Worker `drakar-relay`**, TypeScript, built and linted as `apps/api` is (pnpm, the repo's
tsconfig and oxc setup), deployed by `make deploy` and CI's production job beside the other
two. One Durable Object class, `MacRelay`, addressed by `idFromName(macID)`, SQLite storage.

**Endpoints**, all WebSocket upgrades with `Authorization: Bearer <token>`:

| Path | Who | Notes |
| --- | --- | --- |
| `/v1/mac/<macID>` | the Mac | First connection sets the Mac token hash; later ones must match. |
| `/v1/device/<macID>/<deviceID>` | a paired phone | Token hash must match the device's. |
| `/v1/claim/<macID>` | a phone pairing | Claim token, once, before expiry (§2). |

Plus `GET /health`. Nothing else answers.

**What it stores** (SQLite in the object): the Mac token hash and last-seen date; per
device its token hash, name hash (not the name), APNs token and environment, created and
last-seen dates; at most one pending claim. No frame is ever stored.

**What it does with frames.** A frame is binary: a small clear header the relay reads
(`to`: `mac` or a device id; `kind`: `data`, `notify` or `control`), then ciphertext.
`data` goes to the named socket, or comes back as `offline(since:)` when it is not
connected: no store and forward. `notify` goes to APNs (§7). `control` is the relay's own
vocabulary: `expect`, `revoke(deviceID)`, `register(apnsToken, environment)`, `ping`.
WebSocket protocol pings are answered by `setWebSocketAutoResponse`, so an idle connection
does not wake the object.

**Hibernation.** Sockets are accepted with `ctx.acceptWebSocket` (the Hibernation API), so
an idle Mac connected all day costs no duration. Per the current Cloudflare pricing page,
Durable Objects with SQLite storage are on the Workers Free plan (100,000 requests and
13,000 GB-s a day), incoming WebSocket messages are billed at 20:1, protocol pings and
outgoing messages are free. Whether the account is on the Paid plan already ($5/month) is
checked at deploy; the design fits either.

**Limits.** A frame is at most 1 MiB (the protocol pages anything bigger, §4.3). Per Mac:
at most 8 devices, 50 frames a second sustained, 2,000 notifications a day. Over a limit the
relay answers `control: limited` and drops, it never queues.

**Self-hosting.** The Worker's source is in the repo under the MIT licence, and Settings ›
iPhone has an advanced **Relay** field (default `relay.drakar.mgcrea.io`), carried in the
QR, so the phone follows. Everything works on a relay someone else runs except
notifications: APNs takes only the App Store app's team key, which only Drakar's relay
holds. The pane says so beside the field.

## §4 The wire

### §4.1 Channel

Each connection, on each side, makes a fresh HPKE context in authenticated mode
(`HPKE.Sender(recipientKey:ciphersuite:info:authenticatedBy:)`, ciphersuite
`Curve25519_SHA256_ChachaPoly`, `info = "drakar-remote/1" ‖ macID ‖ deviceID`): the Mac to
each device, each device to the Mac. The first data frame each way carries the encapsulated
key; every later one is `seal` on that context, whose nonce counts, so frames cannot be
reordered, replayed or dropped silently inside a connection. A frame that does not open
closes the connection.

A context, though, starts from whatever encapsulated key its first frame brings: a relay
that recorded a whole connection could replay it into a new one, and it would open. So each
hello carries a fresh challenge the other side must echo (`Handshake` in `DrakarRemote`):
the Mac says `hello(challenge: m)`; the phone, which says nothing before it, answers
`hello(challenge: p, echo: m)`; the Mac answers `ready(echo: p)`. Neither side takes
anything else before its peer's echo, and a replayed connection carries an old one. (Found
while building Task 5, 2026-11-30.)

### §4.2 Versions

`hello(major, minor, appVersion)` is the first frame each way after the channel opens. Major
1 to start; a major mismatch closes with a sentence the other side shows ("Update Drakar on
your Mac" / "Update Drakar on your iPhone"); minors add fields and messages, each side
ignoring what it does not know, as HostWire does. Messages are JSON (`Codable`) inside the
ciphertext: small enough, and debuggable in tests.

### §4.3 Messages

Requests carry an `id`; each gets one `ok`, `refused(sentence)` or a typed answer.

| Phone → Mac | Answer | Maps to |
| --- | --- | --- |
| `sessions(includeEnded)` | `[SessionRow]` | `SessionSource.sessions` |
| `attention` | `[AttentionItem]` | `SessionSource.attention(includeBackground: true)` |
| `projects` | `[ProjectRow]`, `RunnerStatus?` | `projects()`, `runner()` |
| `follow(sessionID, last: 60)` | snapshot page, then `items` events | `SessionSource.follow` (§5.1) |
| `earlier(sessionID, before: itemID, count: 60)` | page | same transcript |
| `unfollow(sessionID)` | `ok` | |
| `send(sessionID, text)` | `sent` / `queued` | `send` |
| `stop(sessionID)` | `ok` | `stop` (drops the queue) |
| `sendNow(sessionID)` | `ok` | `interrupt` keeping the queue |
| `answerPermission(sessionID, requestID, decision)` | `ok` | `answer(_:requestID:with: PermissionDecision)` |
| `answerForm(sessionID, requestID, answer)` | `ok` | `answer(_:requestID:with: ElicitationAnswer)` |
| `takeIntoWindow(sessionID)` | `ok` | §5.3 |
| `start(StartRequest)` | session id | `start` |
| `end(sessionID)` | `ok` | `end` |
| `unpair` | `ok` | §2 |

| Mac → phone (events) | When |
| --- | --- |
| `sessionsChanged([SessionRow])` | a row's state, title, cost or last line moved; coalesced to 1 s |
| `attentionChanged([AttentionItem])` | the Inbox moved |
| `items(sessionID, upserted: [Item], removed: [id], status)` | a followed transcript moved; coalesced to 250 ms |
| `licence(refusal?)` | the work gate opened or closed |

**`Item`** is the phone's own rendering of a `Transcript.Entry`, keyed by the entry's stable
`id`: a prompt, assistant text (markdown), thinking (collapsed, text included), a tool call
(kind, title, one-line summary, status, the output preview `ToolOutput` gives, and for edits
a diff capped at 400 lines with "N more lines on the Mac"), a question, a plan, a permission
card, a turn's end with its cost, an error, a compaction marker, a queued prompt. It is a
wire type in `DrakarRemote`, not `Transcript`, so a phone and a Mac a few versions apart
still talk; the Mac maps, the phone draws. Images in tool results are left out in v1 ("an
image, on the Mac").

## §5 The Mac side

### §5.1 `SessionSource` grows

The phone needs what MCP's v1 left out. Added to `DrakarMCP/SessionSource.swift` and
implemented in `SessionMCPSource`, so MCP can use them too:

- `SessionRow.costUSD: Double?` (the conversation's, as the sidebar shows it, from
  `TranscriptStatus.costUSD` for a window's session and the summary for the rest) and
  `SessionRow.lastLine: String?` (the last assistant text line, 140 characters).
- `StartRequest.mode: PermissionMode?`, applied as the window's mode picker would before
  the first send; nil keeps the project's default.
- `stop(_ id:)`, calling `interrupt()` (drops the queue), beside the existing `interrupt`
  which keeps it (`interrupt(keepingQueued: true)`, Send now). MCP's `drakar_interrupt`
  keeps its meaning.
- `attention(includeBackground: Bool)`. With `true`, a host's background session that its
  registry says is waiting is listed with `answerable: false` and what it waits for; MCP
  keeps calling with `false`, Home and the Dock keep not counting them.
- `changes() -> AsyncStream<SourceChange>` (`.sessions`, `.attention`), fed from the
  observation of `OpenSessions` and the registry the rows are already built from. `drakar_wait`
  moves onto it, replacing its polling.
- `follow(_ id:) -> AsyncStream<Transcript>`: a window session's `displayedTranscript` as it
  changes (`withObservationTracking`, re-armed per change), or the file's, once, for a session
  read from disk. `RemoteLink` turns successive transcripts into `items` by entry id and
  equality, 4 times a second at most.

### §5.2 `RemoteLink` and `RelayConnection`

`RelayConnection` is the Mac's only new network code: one `URLSessionWebSocketTask` to the
relay host from Settings › iPhone, made only while at least one device is paired (or a
pairing is in progress), reconnecting with backoff (1 s doubling to 60 s, reset on
`NWPathMonitor` path changes and on wake). Like Sparkle, it does not exist until the person
pairs.

`RemoteLink` (main actor) holds one channel per device, answers requests through
`SessionSource`, and keeps per device which sessions it follows. It lives in the app and
runs while Drakar is open, windows or not, as the MCP server does. It starts at launch when a
device is paired.

### §5.3 Windows and background sessions

- **Launch-time `openWindow`.** `WindowTabs.openWindow` is set today only by a window's
  `onAppear` (`ContentView.swift:43`) or by a File menu item (`DrakarApp.swift:94,107,123`), so
  a Drakar launched with no window answers every write that needs one "Open a Drakar window
  once, then try again." It is captured at launch instead, from the Commands view's
  environment if the spike shows it is there before any window, else from a hidden utility
  scene. This fixes the same dead end for MCP.
- **Taking a background session into a window.** `takeIntoWindow` does what MCP's writes
  already do through `target(of:resumingEnded:)`: the session's project window opens behind
  the others without the key, the session reattaches, replays, and its real pending
  requests appear, at which point `attentionChanged` brings the answerable item. The phone
  calls it when the person taps a background item, or opens a background session whose
  transcript `transcriptSource` refuses (runner, Codex, Grok, Antigravity).
- **Sessions running elsewhere** (a terminal, VS Code, another Drakar) are listed and
  readable, never answerable: their Inbox rows have no buttons, only what they want.

### §5.4 What notifies

`AwayNotifier` watches `changes()` and sends a notification when an Inbox item appears that
was not there, for a session, at that level:

- permission, question, plan, elicitation, asked-in-text: on by default; offered-in-text:
  off by default; a turn's end without an ask: only for a session the phone sent the turn's
  prompt to.
- **Only when away**, by default: no keyboard or mouse input for 2 minutes
  (`CGEventSource.secondsSinceLastEventType`), or the screen locked. Settings › iPhone ›
  Notify: **When I'm away from this Mac** / **Always** / **Never**, the delay 1 to 15
  minutes.
- One notification per session at a time: a newer one for the same session replaces it
  (APNs collapse id, an HMAC of the session id the relay cannot invert); 5 s debounce, so a
  burst of prompts is one notification.

## §6 The iPhone app

### §6.1 Screens

- **Inbox** (the first tab). The attention list, most urgent first. A permission row shows
  the tool, the command or path, and Allow / Allow for Session / Deny; a question shows its
  options; a plan opens to read and approve; a form opens as a sheet; an ask shows its text
  and a reply field. A background row shows "Waiting: <what>" and **Open on Mac**
  (`takeIntoWindow`), then turns into the answerable row. Empty: "Nothing needs you."
- **Sessions.** Grouped by project (this Mac's, then the runner's), each row with the agent's
  colour (the Mac's Appearance colours, sent in `hello`), title, state, cost, last line,
  relative time. Pull to refresh; ended sessions behind a toggle.
- **Session.** The transcript, newest at the bottom, loading earlier pages on scroll; tool
  calls closed by default with their summary, opened to their output preview or diff;
  pending cards inline. The composer: text, Send (queues while a turn runs, the queued
  prompts shown above it as on the Mac), Stop, Send now. A read-only, elsewhere or locked
  session shows the Mac's sentence instead of the composer.
- **New Session** (from Sessions' + button). Project (this Mac's tracked projects, then the
  runner's folders this Mac knows), agent, mode, prompt.
- **Settings.** The paired Mac (name, online or "offline since 14:02", relay), Notifications
  (the system's switch, a link to Settings › iPhone on the Mac for what notifies), App Lock
  (Face ID when the app comes back after 5 minutes, off by default), Unpair.

**Offline.** When the relay answers `offline`, every screen keeps what it last had, marked
"Mac offline since …", and writes are disabled with that sentence. When the relay itself
cannot be reached: "Can't reach the relay."

### §6.2 Targets and code

- `DrakarMobile` (iOS 26, iPhone, bundle `io.mgcrea.Drakar.mobile`), SwiftUI, Swift 6
  language mode as the Mac app.
- `DrakarNotifications` (Notification Service Extension, `io.mgcrea.Drakar.mobile.notifications`).
- Both link `DrakarRemote` and `DrakarRender`, never DrakarKit or DrakarMCP.
- `DrakarRender` takes from DrakarKit what drawing needs: `Markdown`, `MarkdownSection`,
  `Syntax`, `Diff`, `ToolKind`, and `Presentation` if it stands alone. The first task of the
  plan reads their imports and types; whatever pulls in a process type stays in DrakarKit,
  and the phone draws without it.
- The SwiftUI views that draw markdown, code and diffs on the Mac stay the Mac's; the phone
  has its own, smaller ones on the same `DrakarRender` models.

## §7 Notifications

1. The phone registers for remote notifications and sends the relay
   `register(apnsToken, environment)` (`development` from Xcode builds, `production` from
   TestFlight and the store).
2. When `AwayNotifier` fires, the Mac seals a payload for each device with single-shot HPKE
   (authenticated by the Mac's key): kind, session id, title, a 200-character body, the
   request id and the actions it allows. It sends the relay `notify(to: deviceID,
   collapseID, ciphertext)`.
3. The relay sends APNs an alert with a placeholder ("Drakar", "A session needs you"),
   `mutable-content: 1`, the collapse id, and the ciphertext in a custom key. APNs payloads
   are at most 4 KB, which bounds the body.
4. `DrakarNotifications` opens the ciphertext with the phone's key from the shared
   Keychain group and rewrites title ("drakar · Fix the build"), body ("Bash: `rm -rf .build` —
   Allow?"), `categoryIdentifier` and `threadIdentifier`. If it cannot (no key, a payload it
   does not know), the placeholder stays.
5. Categories: **Permission** (Allow, Deny; Allow is `authenticationRequired`, so it asks to
   unlock the phone), **Question** with free-form answers and **Ask** (Reply, a text input),
   **Other** (Open). Choosing an action wakes the app in the background
   (`beginBackgroundTask`), which connects, opens the channel, sends the answer and waits for
   `ok` before it ends. If it runs out of time, it posts a local notification: "Not sent:
   open Drakar to answer."

The APNs key (`.p8`, team 75QE9PRT3V) is a Worker secret (`APNS_KEY`, `APNS_KEY_ID`); the
Worker signs its ES256 JWT itself and reuses it for its 20 to 60 minutes of validity.

## §8 Gates, licence and trust

- **The licence gate is the Mac's.** Starting a session and sending work need a licence that
  allows work, as the composer does (`allowsWork()`, `LockedComposerCard.refusal`); the phone
  shows the refusal sentence and the `licence` event greys its composer. Reading and
  answering are never gated, as on the Mac. The phone app is free and names no price and no
  purchase link (App Review 3.1.1/3.1.3).
- **A device's switches** (Settings › iPhone, per device): **Send work** (start, send, stop,
  send now, end) and **Answer permission prompts**. Both on by default: a paired phone is
  the person. Off, the phone shows the Mac's sentence. MCP's three switches have nothing to
  do with the phone, and the phone's nothing to do with MCP.
- **Unlocking.** Allow from a notification asks to unlock the phone; inside the app the phone
  is already unlocked, and App Lock adds Face ID for those who want it.
- **A stolen phone** is a revoked device: Revoke on the Mac drops it at the relay at once.

## §9 The network claim and the audit

**The claim.** README, SECURITY, PLAN §5, `apps/website/src/pages/privacy.astro` (with its
date), the EULA's network section, `apps/website/public/llms.txt` and the website's network
wording change in one commit, adding, in the claim's own voice: once you pair an iPhone,
Drakar keeps one outgoing connection to Drakar's relay (or the one you name), which carries
only what it cannot read; the relay sees that your Mac and phone talk, when, how much, from
which addresses, and your phone's push token. The listening sentence ("one network socket,
on 127.0.0.1") does not change. The privacy page gains a "Drakar for iPhone" section for the
phone's side: the relay, APNs, and nothing else.

**`scripts/audit-network.sh`**, sources:

- `OUTGOING` is allowed in exactly two files, `Services/CLIUpdates.swift` and
  `Remote/RelayConnection.swift`; the relay file holds exactly one `webSocketTask(with:` and
  no `data(for:`/`dataTask`; its host comes from one constant (`RelaySettings.defaultHost`)
  or the person's setting, and nothing else builds a `URLRequest` there.
- `RelayConnection` is constructed only by `RemoteLink`, and `RemoteLink` only when a device
  is paired or a pairing runs: checked as the CLI check's callers are.
- The source scan covers the Mac app and the packages; `DrakarMobile/` and
  `DrakarNotifications/` are excluded by name, being the phone's.

Entitlements:

- `CODE_SIGN_ENTITLEMENTS` may appear in the project only with the values
  `DrakarMobile/DrakarMobile.entitlements` and
  `DrakarNotifications/DrakarNotifications.entitlements`; any other value, or one on the Mac
  target, fails.
- The `*.entitlements` files under `apps/apple` are exactly those two and
  `Drakar.entitlements`, each with its exact keys: the Mac's three as now; the app's
  `aps-environment` and `keychain-access-groups =
  [$(AppIdentifierPrefix)io.mgcrea.Drakar.mobile.shared]`; the extension's
  `keychain-access-groups` alone. `Makefile:210`'s check follows. Phase 1 has the app's file
  only; the extension's row arrives with it in phase 3.

Bundle: the symbol sweep re-measures Drakar's executable against a Release bundle with the
relay built in and writes its exact new row (the `URLSessionWebSocketTask` symbols); nothing
from the iPhone targets is inside `Drakar.app`, and the sweep already reads every Mach-O
there.

## §10 Distribution and versions

- The iPhone app ships through TestFlight, then the App Store, free, under the Magenta
  Creations account: Drakar's first App Store piece. `push-testflight-build` and
  `release-appstore-version` apply to it; the Mac keeps its own GitHub release path.
- Its own `MARKETING_VERSION`, starting at 1.0, since its releases go through review on
  their own schedule. The wire's major and minor, not the app versions, decide whether a
  phone and a Mac talk.
- App Store copy and the website say plainly that it needs Drakar on a Mac.
- **A demo mode for App Review** (guideline 2.1(a)): launched with `-DemoMode`, or chosen
  from the pairing screen's "Try without a Mac", the app runs against an in-process fake
  Mac with a fixed set of sessions, read and answered locally. It is the same fake the view
  models are tested and previewed with, and the one screenshots use. The review notes
  explain the Mac host and why 4.2.7 (remote desktop over a LAN) does not apply: nothing
  is mirrored, the phone shows Drakar's own data.
- **Both bundle ids are registered explicitly** under the prefix `75QE9PRT3V`
  (`io.mgcrea.Drakar.mobile`, NAUX2KQL7T, push on; `io.mgcrea.Drakar.mobile.notifications`,
  QY8TSF8QXS). The team also has a legacy App ID prefix, `CDV6DT8QF2`: left to automatic
  signing, an extension with no capability of its own is signed with the old
  "iOS Team Provisioning Profile: *" under that prefix, and lands in another Keychain group
  (`errSecMissingEntitlement`, -34018, in the spike).
- The Mac release that first carries Settings › iPhone and the relay ships with the claim
  commit (§9) and the relay deployed before it.

## §11 Documentation

- `docs/remote.md`: pairing, the relay, the channel, what notifies, offline, revoke,
  self-hosting the relay; the protocol table as built.
- `docs/mcp.md`: the new `SessionSource` fields where MCP shows them.
- `PLAN.md`: the phase line; the claim (§9).
- The website: an iPhone section, after a TestFlight beta has been used by the person.

## Phases

1. **Foundations and reading.** `SessionSource` additions (§5.1) and the launch-time
   `openWindow` (§5.3), useful to MCP on their own and landed first; `DrakarRender` split;
   `DrakarRemote`; the relay with pairing and data frames; `RelayConnection`, `RemoteLink`,
   Settings › iPhone; the iPhone app reading: Inbox (no buttons yet), Sessions, Session live;
   the audit and claim changes.
2. **Writing.** Composer, Stop, Send now, permission, question, plan and form answers,
   `takeIntoWindow`, New Session, the device switches, the licence event.
3. **Notifications.** APNs in the Worker, `AwayNotifier`, the extension, the categories and
   background actions.
4. **Later, each its own spec.** Live Activity for a followed turn, a "3 waiting" widget,
   iPad layout, photo attachments, Allow/Deny on the Watch, a second paired Mac.

A phase is usable on its own: after phase 1 the phone already answers "what is my Mac doing".

## Testing

- `DrakarRemote`: the channel round trip, a tampered frame, a replay into a new connection,
  pairing with a wrong secret, a relay swapping the phone's key (refused), version mismatch,
  every message's coding.
- `DrakarMCP`: the new fields, `stop` vs `interrupt`, `attention(includeBackground:)`,
  `changes()` and `follow` against the fake source the package already tests with.
- App, hosted (SupportKitTestHost, never on the person's screen): `RemoteLink` against an
  in-process relay stand-in, requests mapping to the window's calls, refusals carrying the
  window's sentences, items diffing, `AwayNotifier`'s away rule and collapsing,
  launch-time `openWindow`.
- Relay: Vitest with the Workers pool and Miniflare's Durable Objects: tokens, claim expiry
  and reuse, routing, offline, limits, revoke, hibernation round trip, APNs request shape
  against a stub.
- iPhone: unit tests for the view models on a fake connection; the extension's decrypt and
  rewrite; a Simulator pass through the Cupertino simulator lane for the screens.
- The audit's own tests (`scripts/`) for the new rows, both ways.
- By hand, with the person's phone, once per phase: pair, read, answer, notify on the lock
  screen, revoke.

## Risks to check first (spike, 2026-11-30)

Results first; the questions as they were asked follow.

| Risk | Result |
| --- | --- |
| 1. APNs from a Worker | **Passed.** A Worker's `fetch` reaches `api.sandbox.push.apple.com` over HTTP/2; an ES256 JWT signed with WebCrypto (`importKey("pkcs8")`, P-256, raw signature) is accepted; 200 in 0.5 to 1 s. No Container needed. |
| 2. The Mac's socket overnight | **No drops** in 2.5 h on 2026-11-30 (a scratch probe, since deleted); not run across a whole night or a sleep. Sets `RelayConnection`'s backoff, nothing else. |
| 3. Background action time | **Passed.** Lock-screen Allow (`authenticationRequired`) launched the app in the background, which connected, sent and got the echo in 111 ms; a tap opening the app, 162 ms. |
| 4. Extension and Keychain while locked | **Passed.** With the phone locked, the extension read an after-first-unlock item in the shared Keychain group in about 1 ms, its report reaching the relay about 130 ms after the push left it. |
| 5. Launch-time `openWindow` | Not run: it needs a Drakar launched with no window, which the person's live one forbids. A hosted test in phase 1, Task 3. |
| 6. App Review | Read 2026-11-30. No rule names this case; 4.2.3(i) ("work on its own") is the main risk, answered by the demo mode (§10); no price, purchase or licence UI (3.1.1, 3.1.3). |


1. **APNs from a Worker.** APNs speaks HTTP/2 only; whether a Worker's `fetch` reaches
   `api.push.apple.com` is not settled by documentation (a community package,
   `@fivesheepco/cloudflare-apns2`, claims it does). Send one push from a scratch Worker to a
   development build. If it fails, the fallback is a minimal sender in a Cloudflare Container
   called by the Durable Object; nothing else in the design moves.
2. **The Mac's socket across sleep, wake, network changes and a hibernated object.**
   `URLSessionWebSocketTask` to a scratch Durable Object over a night; how long the reconnect
   takes after wake.
3. **Background action time.** From a lock-screen Allow: wake, connect, open the channel,
   send, get `ok`, on cellular. Measure against the time the system gives.
4. **The extension and the Keychain while locked.** Decrypt in the extension after first
   unlock, phone locked; its memory and time limits with HPKE.
5. **Launch-time `openWindow`.** Whether the Commands view's environment provides it before
   any window exists.
6. **App Review** of a free companion to an app sold outside the store. Read 4.2 and 3.1.3's
   current text; a TestFlight external review is the first real answer.

## Left to the builder

- The exact `Item` fields per tool kind, and which `ToolOutput` previews fit a phone row.
- Backoff constants, coalescing intervals and page sizes, within the ranges above.
- The scanner (VisionKit's `DataScannerViewController` or the Camera app via the `drakar://`
  URL, or both).
- How the Mac's agent colours and project names travel (`hello` or the rows).
- The Worker's internal layout and its SQLite schema.

## Departures in the build (phase 1, 2026-11-30)

- **The handshake** (§4.1): a challenge each side echoes, added because HPKE alone lets a relay
  replay a recorded connection into a new one.
- **The relay says `online`, `claimed` and `offline`** of its own: each side starts a fresh
  channel when the other's socket opens, and a phone hears at once when the Mac goes or is not
  there.
- **`openWindow` at launch** is kept from the File menu's view body, which SwiftUI builds before
  any window (risk 5, proven by a hosted test that fails without it); no hidden scene.
- **`DrakarRender`** holds `Markdown`, `MarkdownSection`, `Syntax`, `Diff`, `ToolKind` and
  `JSONValue`; `Presentation` and `ToolOutput` stay in DrakarKit. `DiffTests` and
  `ToolKindTests` stay in DrakarKit's tests, which reach `ClaudeTools`.
- **`DrakarRemote` depends on nothing**: the wire has its own tool kinds and diff lines, so it
  does not link `DrakarRender`.
- **MCP's `mode`** refuses `acceptEdits`, `auto` and `bypassPermissions` unless Let agents answer
  permission prompts is on.
- **No App Group and no App Lock yet**: the Keychain group is the only shared store, and App
  Lock waits for phase 2, when the phone can act.
- **The phone's device name** is what iOS gives an app, "iPhone", without the user-assigned-name
  entitlement; renaming a phone on the Mac is a follow-up.
- **The transcript is a plain stack**, not a lazy one: a lazy stack blanked when its last item
  grew while scrolled to the end.
- **No `DrakarMobileTests` yet**: the phone was checked on a device through the live relay
  against a stand-in Mac; the model's item merging deserves a unit test in phase 2.

## Departures in the build (phase 2, 2026-11-30)

- **Intent, not decisions.** The phone sends the person's choice (`answerPermission` with
  suggestion indices, `answerQuestion` with labels, `answerForm` with typed values); the Mac
  builds the reply with the rules MCP uses, factored into DrakarMCP (`QuestionAnswers`,
  `FormAnswer`) so both callers share them. §4.3's `answerForm(answer)` became typed values.
- **A pending request rides on its attention item** (`WireAttention.pending`), so no `detail`
  request; `requestID` is now the fingerprinted `RequestID` MCP gives out.
- **`SessionError.hint`** keeps MCP's next step ("drakar_send_message resumes it.") apart from
  the refusal, which the phone shows alone.
- **The phone's logic tested in `DrakarRemote`** (`ItemList`, `QuestionDraft`, `FormDraft`), not
  in a `DrakarMobileTests` target.
- **The switches gate starting in a mode** that decides for the person behind Answer permission
  prompts; questions and forms are never switched off, and a reply to an ask, being a message,
  is work.
- **End keeps the Mac's tab** (`closingTab: false`).
- **Grok's folder trust and an MCP link** stay the Mac's, as for MCP.

## Departures in the build (phase 3, 2026-12-06)

- **A notification is sealed apart from the channel**, single-shot HPKE under
  `drakar-notify/1`, with its date; the extension shows anything over an hour old as the
  placeholder. The Mac picks each alert's actions per phone from that phone's switches.
- **A turn's end is read from activity**, not a state change: the row's `lastActivity` moving
  past its mark at the phone's prompt, so a sub-second turn the 1 s coalescing hides still
  counts. A phone turn whose session is not listed yet waits a minute for it.
- **Going away notifies what still waits**, one per session, after a 5 s settle.
- **No silent pushes, no Time Sensitive, no Live Activity.** A notification answered at the Mac
  leaves the phone when the app next hears the Inbox.
- **The relay reports each push** (`control push`), shown on the phone's row in Settings ›
  iPhone, and answers `unavailable` without the APNs secrets: a self-hosted relay sends none.
- **No wire minor bump**: `PushAlert` carries its own version.
- **One `AppModel` owned by the app delegate**, since a notification's action can launch the
  app in the background before any scene.
- **Still no `DrakarMobileTests`**: the action mapping and the removal rule are tested in
  `DrakarRemote` (`PushAnswer`).

## Settled with the person

- An iPhone companion reaching the Mac through a relay, end to end encrypted, rather than
  Tailscale or the local network only, or CloudKit (2026-11-29).
- The relay on Cloudflare, on the account that already runs `drakar-api`; the network claim
  changes to say so (2026-11-29).
- The iPhone app and its extension as targets in the existing `Drakar.xcodeproj`, with the
  audit narrowed to exact rows for them, not a separate project (2026-11-29).
- Answers to a review by Antigravity (2026-11-29), all three findings accepted: the
  `SessionSource` gaps (§5.1, §5.3), the audit and claim files (§9), DrakarKit not being
  portable by `#if` (§6.2).
