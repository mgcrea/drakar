# Drakar for iPhone, phase 3: notifications

> Implement inline in the main session, task by task, with one review pass over the full diff
> at the end (the person's standing rule). Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** the phone tells the person when a session wants them and they are away from the
Mac, with the real text on the lock screen and the relay reading none of it. Allow, Deny and
Reply work from the notification itself, without opening the app.

**Spec:** `docs/superpowers/specs/2026-11-29-iphone-companion-design.md`, §5.4 (what
notifies), §7 (notifications), §3 (the relay's `notify`), §9 (the extension's entitlements and
the audit). Phases 1 and 2's plans have the global constraints, all still in force.
`docs/remote.md` describes what was built.

**Architecture:** one new target, one new outgoing request from the relay, no new socket.
- `DrakarRemote`: `PushAlert` (what a notification says), `PushSeal` (single-shot HPKE to one
  device), `CollapseID`; `PhonePairing` and `PairingStore` move here from the app so the
  extension reads the same Keychain item without sharing files across targets.
- Relay (`apps/relay`): `apns.ts` (provider JWT, the APNs request); `MacRelay` takes `notify`
  frames from the Mac, sends them to APNs, and tells the Mac how each one went.
- Mac (`Drakar/Remote/`): `AwayNotifier` and `Presence` decide what notifies and when;
  `RemoteMapping` builds the alert and picks its actions per device; `RemoteLink` seals and
  sends it; Settings › iPhone gains Notify.
- Phone: registration and the categories in `DrakarMobile`; `NotificationResponder` answers
  an action in the background; the new `DrakarNotifications` extension opens the payload.

## Decisions taken here (the person corrects)

- **A notification is sealed apart from the channel.** Single-shot HPKE, authenticated by the
  Mac's static key, `info = "drakar-notify/1" ‖ macID ‖ deviceID`: a different label from the
  channel's `drakar-remote/1`, so neither kind of ciphertext opens as the other. Each alert
  carries its `sent` date. The extension shows an alert older than an hour as the placeholder,
  with Open only, so a relay replaying an old one cannot put a stale Allow on the lock screen.
  The Mac refuses a stale `requestID` anyway.
- **The `notify` frame's body is a small clear JSON** the relay reads,
  `{"collapse": "<id>", "sealed": "<base64url>"}`, as `control`'s is. The sealed part is capped
  so the APNs payload stays under 4 KB: `PushSeal` shortens the alert until the seal fits 2,800
  bytes (about 3,734 characters of base64url, room left for the placeholder).
- **The relay says how each push went:** `control {type: "push", peer, status}`, with
  `sent`, `noToken`, `limited`, `refused` or `unavailable` (a relay without the APNs key: a
  self-hosted one). Settings › iPhone shows it on the device's row ("Notifications not turned
  on on this phone", "Last notification 14:02"). Outgoing frames cost nothing, and the live
  check needs to see this.
- **The Mac picks each alert's actions, per device**, from what it would accept from that
  phone. Allow and Deny only for an answerable permission on a device with Answer permission
  prompts on, and never for folder trust. Reply for a question request that asks exactly one
  question with `allowsOther` true and `isSecret` false, read from
  `UserQuestion.list(request.input)` (`QuestionAnswers.validated` takes any text, so it
  cannot be the test). Also Reply for an ask or a turn end on a device with Send work
  on. Everything else gets Open. A background session's item gets Open only. The phone draws
  whatever actions the alert names and nothing else.
- **Every action asks to unlock the phone** (`authenticationRequired`), Deny and Reply too:
  a stranger holding a locked phone should not be able to steer a session.
- **Going away notifies what still waits.** In the default mode, an item that appeared while
  the person was at the Mac, and is still waiting when they become away, is notified then,
  one per session. Otherwise walking off with a permission prompt open would never notify.
- **Away** is no keyboard or mouse input for the delay
  (`CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType:
  CGEventType(rawValue: ~0)!)`, `kCGAnyInputEventType`), or the screen locked (`com.apple.screenIsLocked` / `screenIsUnlocked`). Idle is
  polled every 15 s, and only while an un-notified item waits.
- **Settings › iPhone › Notify:** When I'm away from this Mac (default) / Always / Never; the
  delay, 1 to 15 minutes, default 2; "When a session offers something" (offered-in-text), off.
  A turn's end notifies only for a session whose prompt the phone sent; that has no switch.
- **A turn's end is read from activity, not from a state change.** At the phone's `send` or
  `start`, the Mac records the row's `lastActivity`. The turn has ended when the row is not
  `working` and its `lastActivity` has moved past the recorded one. Seeing `working` is not
  required, because the 1 s coalescing can hide a sub-second turn. A turn that ends on an ask
  is not a turn end: `state(of:)` says `idle` for a closing ask
  (`isWaitingOnPerson` leaves `closingAsk` out), so the session's attention item is checked
  first. An ask notifies as an ask. An offer, with offers off, notifies as the turn's end
  with the offer's text.
- **The badge comes from the alert:** `PushAlert.inboxCount`, which the extension sets as
  the badge. The relay never sees a count.
- **No silent pushes, no Time Sensitive, no Live Activity.** Time Sensitive needs another
  entitlement and its own audit row; it goes to phase 4 if the person misses it. A
  notification answered at the Mac is removed from the phone when the app next hears the
  Inbox (`removeDeliveredNotifications`), not by a background push.
- **In the foreground, the app shows nothing** (`willPresent` returns `[]`). The Inbox and
  its badge already moved.
- **The push environment is read from the signed app:** `embedded.mobileprovision`'s
  `aps-environment` when the file exists (Xcode and ad hoc builds), `production` when it does
  not (TestFlight and the store). A `#if DEBUG` would be wrong for a Release build run from
  Xcode.
- **No wire minor bump.** The Mac sends `notify` to every paired device, and the relay drops
  it for a phone with no token. `PushAlert` has its own `version`. An extension that cannot
  read an alert leaves the placeholder.
- **The sample Mac sends no notifications.** Screenshots of a notification, if wanted, are a
  local notification posted by the demo, later.

## Global constraints (in addition to phases 1 and 2's)

- Work in `.claude/worktrees/iphone-phase-3` on branch `iphone-phase-3`; other sessions
  commit to `main` meanwhile. Rebase before the merge; land by fast-forward.
- **CI deploys the relay on every push to `main`** (`deploy-relay`, `.github/workflows/ci.yml`).
  The relay change must be safe live before the Mac or the phone uses it: until the APNs
  secrets exist it answers `unavailable`, and an old Mac never sends `notify`.
- Never relaunch the person's Drakar. Hosted tests only; the live check uses a Drakar built
  from the tree through the driving channel (`docs/driving.md`), with its own `remote-dev`
  pairing.
- Nothing logs alert text, collapse ids or push tokens: not the Mac, not the extension, not
  the Worker, which logs the APNs status code and counts only.
- The Mac's network audit does not move: `notify` rides the one relay socket. Only the
  iPhone side's entitlement rows change (Task 8).

## Task 0: Branch and the APNs key

- [x] `git worktree add .claude/worktrees/iphone-phase-3 -b iphone-phase-3 main` (check
      `.claude/worktrees` is ignored).
- [x] `make -C apps/apple build build-mobile` and `make relay-test` green before any change.
- [ ] **Needs the person:** an APNs auth key (`.p8`, team 75QE9PRT3V, both environments).
      Either the one the 2026-11-30 spike used, or a new one from Certificates, Identifiers &
      Profiles › Keys. Apple has no API that creates one, and Apple shows the file only once.
      Kept in the person's password store, never in the repo. Pushed later with
      `wrangler secret put APNS_KEY` / `APNS_KEY_ID` (Task 9), not now.

## Task 1: `DrakarRemote` — the alert, its seal, the pairing store

Files: new `Packages/DrakarRemote/Sources/DrakarRemote/{PushAlert,PushSeal,PhonePairing}.swift`;
`Frame.swift`; tests in `DrakarRemoteTests/PushTests.swift`.

- [x] `PushAlert: Codable`: `version` (1), `kind` (`permission`, `question`, `plan`, `form`,
      `ask`, `offer`, `turnEnd`, `unknown`), `sessionID`, `requestID?`, `question?` (the key
      a Reply answers, for a single question), `project`, `title`, `body` (at most 200
      characters), `actions: [PushAction]` (`allow`, `deny`, `reply`; Open is the tap),
      `inboxCount`, `sent: Date`. `category` derives from `actions`: `permission` (allow,
      deny), `reply`, `other`.
- [x] `PushSeal.seal(_:from: macKey, to: devicePublicKey, macID:, deviceID:) -> Data`:
      encapsulated key (length first, as the channel's first frame) and ciphertext;
      `PushSeal.open(_:at: deviceKey, from: macPublicKey, macID:, deviceID:) -> PushAlert`.
      `PushSeal.seal` fits the alert first: a question too long to carry whole loses its
      Reply, then the longest of body, title and project halves until the seal is at most
      2,800 bytes.
- [x] `CollapseID.make(sessionID:, macKey:)`: HMAC-SHA256 under
      `HKDF(macKey.rawRepresentation, "drakar-collapse")`, base64url, 32 characters (APNs
      takes at most 64 bytes). The relay cannot get the session id back from it.
- [x] `Control.push(peer:, status:)` decoded; `PushRequest` (`collapse`, `sealed`) as the
      `notify` frame's body.
- [x] Move `PhonePairing` and `PairingStore` from `DrakarMobile/Connection/PhonePairing.swift`
      (public, with their own `PairingStoreError`). `ConnectionError` stays in the app.
- [x] Tests: the round trip; another device's key, another Mac's id, a flipped byte all
      fail; a channel frame does not open as an alert and an alert does not open on a
      channel; the worst case (every field escaped by JSON) fits APNs's 4,096 bytes, a 4,000-character body is cut to 200, and keeps a short one whole; the
      collapse id is stable per session and differs per Mac; an unknown kind and version 2
      decode without failing; the new control and the request round-trip.

## Task 2: Relay — APNs

Files: new `apps/relay/src/apns.ts`; `src/relay.ts`, `src/index.ts` (`Env`), `wrangler.jsonc`
(`vars`: `APNS_TEAM_ID`, `APNS_TOPIC`), `worker-configuration.d.ts` (`wrangler types`),
`vitest.config.ts` (test bindings), `test/relay.test.ts`, new `test/apns.test.ts`.

- [x] `providerToken(env, now)`: ES256 JWT (`{alg, kid}`, `{iss: team, iat}`) signed with
      WebCrypto from the PEM's PKCS#8, as the spike did; cached at module scope for 50 minutes
      and dropped after an `ExpiredProviderToken`.
- [x] `sendAlert(env, {token, environment, collapse, sealed}, fetcher = fetch)`: `POST
      https://api.push.apple.com` or `api.sandbox.push.apple.com` `/3/device/<token>`,
      headers `apns-topic: io.mgcrea.Drakar.mobile`, `apns-push-type: alert`,
      `apns-priority: 10`, `apns-expiration: now + 3600`, `apns-collapse-id`; body
      `{"aps": {"alert": {"title": "Drakar", "body": "A session needs you."}, "sound":
      "default", "mutable-content": 1}, "d": sealed}`. Retries once after a 403
      `ExpiredProviderToken`.
- [x] `MacRelay`: `notify` from the Mac only, to a confirmed device; replaces the "later
      version" refusal. No token → `noToken`. 400 `BadDeviceToken`, 400
      `DeviceTokenNotForTopic` and 410 clear the stored token, then `noToken`. Over 2,000 a day
      per Mac (a `push_day (day, count)` table) → `limited`. 429 or another error →
      `refused`. No `APNS_KEY` → `unavailable`. Each answers the Mac
      `control {type: "push", peer, status}`.
- [x] `register` from a confirmed device only.
- [x] Logs: `push <status code>` and nothing else from the push.
- [x] Tests (`MacRelay.apnsFetch` stands in for APNs; `vitest.config.ts` makes a throwaway P-256 key per run in Node and binds it): the request's
      host per environment, headers and body, with nothing but the placeholder in clear; the
      JWT verifies with the test public key and is reused, then remade after 50 minutes
      (`now` passed in); 410 clears the token; a phone's `notify` is refused; an
      unconfirmed device's `register` is ignored; the day's cap; `unavailable` without the
      key; storage keeps the token, never a payload.

## Task 3: Mac — what notifies

Files: new `Drakar/Remote/{AwayNotifier,Presence}.swift`; `RemoteLink.swift`,
`RemoteMapping.swift`, `RemoteStore.swift`; tests in `DrakarTests/Remote/AwayNotifierTests.swift`
and `RemoteLinkTests`.

- [x] `Presence` (protocol): `isAway(after: Duration) -> Bool`, `changes` (screen locked and
      unlocked); `SystemPresence` from `CGEventSource` and `DistributedNotificationCenter`.
- [x] `AwayNotifier` (main actor) takes the `SessionSource`, a `Presence`, a clock and a
      `post(AttentionItem or turn end)` closure. It reads
      `Tools.ticks(on: source.changes(), every: .seconds(30), …)`, as `Peer.startEvents()`
      does (`RemoteLink.swift:669`). Nothing observes a host's background sessions, and
      `changes()` skips its first read, so the notifier takes its own look at start.
      Items already waiting then count as un-notified. Without this, a background session
      would only be seen while a phone's channel is open, which is exactly when
      notifications matter least. An item's key is
      session, kind, and request id or text. A new key arms that session's 5 s debounce, and
      when it fires, the session's newest waiting item is posted if the mode allows. Keys
      notified are kept until the item leaves the Inbox. Becoming away posts what still
      waits un-notified. On `.sessions`, a session in `phoneTurns` whose turn has ended (Decisions)
      posts a turn end unless it has an attention item, and leaves the set either way.
- [x] `RemoteLink`: records the session and its `lastActivity` in `phoneTurns` on a phone's
      `send` and `start`. It
      runs the notifier while a device is paired. `notify(_:)` maps the item to one
      `PushAlert` per device, seals each, and sends
      `Frame(kind: .notify, peer: device, body: PushRequest)`. Reads
      `control .push` into `devices[i].lastPush` (status, date), kept in memory only.
- [x] `RemoteMapping.alert(for:device:inboxCount:)`: the title "project · session title",
      the body per kind, and the actions by the rules in Decisions. A permission uses
      `RemoteMapping.text(of:)`, "Bash: rm -rf .build". A question uses
      `UserQuestion.list(request.input).first?.question`, plus "and N more" when there are
      several. `text(of:)` falls to `ToolKind.other.summary`, which reads no array and
      would give "AskUserQuestion", so fix it there too. Its other cases: "Plan ready to
      review", a form's message, the ask or offer's text, a turn end's last line. An item
      with no `pending` (a background or elsewhere session's, from `elsewhereItem`) uses
      `item.text ?? item.session.waitingFor`, else the kind's label ("Wants a permission"),
      with Open only.
- [x] Settings in `UserDefaults`: `drakar.remote.notify` (`away`, `always`, `never`),
      `drakar.remote.notifyDelay` (minutes), `drakar.remote.notifyOffers`.
- [x] Tests on a fake source, a fake presence and a test clock: nothing while present,
      then the waiting item on going away; Always and Never; one alert for a burst of three
      prompts in one session, the newest; a second session notifies on its own; an answered
      item that comes back notifies again; offers off and on; a turn end only for a
      phone-sent turn; actions per device switch and for a background item; a background permission
      with no `pending` gets a body and Open; a question's body is its text, not the tool's
      name; Reply only for one question with `allowsOther` and not secret; a sub-second
      phone-sent turn still ends; a turn ending on an ask notifies the ask only; seeded
      items at start and a background session found by the 30 s look notify; the frame
      `RemoteLink` sends opens with the device's key on the other side; a `push` control
      lands on the device's row.

## Task 4: Mac — Settings › iPhone › Notify

File: `Drakar/Remote/PhoneSettingsPane.swift`.

- [x] A Notify section: the mode picker, the delay stepper (shown in the away mode), the
      offers toggle. The footer says what always notifies and that a relay other than
      Drakar's sends none.
- [x] Each device's row: its last push status in a sentence ("Notifications are off on this
      phone." for `noToken`, "Last notification at 14:02.", "Drakar's relay sends
      notifications; this one doesn't." for `unavailable`).
- [x] A new hosted test for the pane's Notify section and the device row's sentence.
      `SettingsPaneTests` only lists the panes and has nothing for `PhoneSettingsPane`'s
      contents to extend.

## Task 5: Phone — registration and categories

Files: `DrakarMobile/DrakarMobileApp.swift` (`@UIApplicationDelegateAdaptor`), new
`DrakarMobile/Model/Notifications.swift`, `Connection/RelayMacConnection.swift`,
`Views/MobileSettingsView.swift`, `DrakarMobile.entitlements` (`aps-environment:
development`; Xcode writes `production` on export).

- [x] At launch when paired, and after pairing, read `notificationSettings()`. If
      `.notDetermined`, ask for alerts, sounds and badges. If authorized (now or before),
      call `registerForRemoteNotifications` on every launch, since the token can change.
      The token is sent in hex, with the environment from `embedded.mobileprovision`
      (Decisions), as `register` once the relay's socket is up and whenever the token
      changes. The relay takes `register` on the device's own socket, so a phone registers
      while its Mac is offline. Waiting for the channel's `.open`, which needs the Mac's
      handshake, would not.
- [x] Categories at launch: `permission` (Allow, Deny `.destructive`), `reply`
      (`UNTextInputNotificationAction` "Reply"), `other`. Every action
      `authenticationRequired`, none `foreground`.
- [x] Settings: a Notifications section with the system's state, Open Settings when denied,
      and the footer "What notifies is set on your Mac, in Settings › iPhone."
- [x] The demo never asks and never registers.

## Task 6: Phone — the notification extension

Files: new `apps/apple/DrakarNotifications/{NotificationService.swift,Info.plist,
DrakarNotifications.entitlements}`; `Drakar.xcodeproj`.

- [x] Create the target with Xcode's Notification Service Extension template (the Xcode MCP's
      `XcodeNewTarget`, or by hand in Xcode), then read the pbxproj diff: iOS 26, Swift 6,
      `io.mgcrea.Drakar.mobile.notifications`, team 75QE9PRT3V, automatic signing, links
      `DrakarRemote` only, embedded in DrakarMobile. `MARKETING_VERSION` and
      `CURRENT_PROJECT_VERSION` are the app's (App Store validation refuses an extension
      whose versions differ); `archive-ios` already passes the build number on the command
      line, which reaches both.
- [x] Entitlements: `keychain-access-groups` = the shared group, alone.
- [x] `NotificationService`: reads `d`, then `PairingStore.load()` and `PushSeal.open`. An
      alert sent within the hour sets the title, body, `categoryIdentifier`,
      `threadIdentifier` (the session), `badge` and `userInfo` (session, request, question,
      kind). Anything else (no pairing, no key, unreadable, old, unknown version) keeps the
      placeholder, category `other`. `serviceExtensionTimeWillExpire` delivers the
      placeholder. No logging of content.
- [x] A signed device build: `codesign -d --entitlements :-` on the `.appex` shows
      `application-identifier` starting `75QE9PRT3V.` (the legacy-prefix trap,
      `docs/remote.md`).

## Task 7: Phone — answering from the notification

Files: new `DrakarMobile/Model/NotificationResponder.swift`; `Model/AppModel.swift`,
`Connection/RelayMacConnection.swift` (a one-shot open), views for routing.

- [x] One `AppModel` for the app and its delegate. A background action cold-launches the app
      through `@UIApplicationDelegateAdaptor` before SwiftUI builds the `WindowGroup`, so
      the delegate makes the model and the scene reads it, instead of owning it as
      `@State`.
- [x] Routing: `AppModel.route`, a `TabView(selection:)` and a `NavigationStack(path:)` in
      the Inbox and Sessions tabs, so a tap opens the session, or the Inbox when the session
      is gone.
- [x] An action takes `beginBackgroundTask` with one deadline for everything, 25 s, inside
      the time the system gives. It reuses the model's connection when it is open, or starts
      one. It fails at once on `.macOffline` or `.unpaired`, and otherwise waits for the
      handshake, then sends the request with the time left (`request` gains a `timeout`,
      default 20 s). The expiration handler posts the "Not sent" notification and ends the
      task. The requests:
      Allow → `answerPermission(verdict: .allow, always: [], message: nil, interrupt: false)`;
      Deny → `.deny`; Reply on a question → `answerQuestion([question: text])`; Reply on an
      ask or turn end → `send(sessionID, text)`.
- [x] A refusal posts a local notification with the Mac's sentence, in the same thread. Out
      of time or offline posts "Not sent: open Drakar to answer." The completion handler is
      called only after that.
- [x] `willPresent` → `[]`. On each `attentionChanged`, delivered notifications whose
      session and request left the Inbox are removed.
- [x] Logic that can live in `DrakarRemote` does (the action → request mapping, the
      "which delivered ones go" rule), with package tests.

## Task 8: Audit, Makefile, CI

Files: `scripts/audit-network.sh`, the root `Makefile`, `apps/apple/Makefile`.

- [x] Root `Makefile`: `sign` refuses any `.entitlements` other than `ENTITLEMENTS` and
      `MOBILE_ENTITLEMENTS` (`Makefile:214`), so the extension's file would stop
      `make sign`, `bundle`, `build-release` and CI's `release-app`. Add
      `NOTIFICATIONS_ENTITLEMENTS := apps/apple/DrakarNotifications/DrakarNotifications.entitlements`
      beside `MOBILE_ENTITLEMENTS` (`Makefile:152`), let the `find` skip it, and run
      `make build-release sign` in the worktree before the merge.

- [x] Entitlements: the project names exactly two files, `DrakarMobile/DrakarMobile.entitlements`
      on `io.mgcrea.Drakar.mobile` and `DrakarNotifications/DrakarNotifications.entitlements` on
      `io.mgcrea.Drakar.mobile.notifications`, both `iphoneos`. The app holds
      `aps-environment=development` and its Keychain group, the extension its Keychain group
      alone. Any other file or key fails. The audit has no tests of its own, so this is
      checked by hand both ways: a stray key, and a third file, each make it fail.
- [x] The source scan leaves out `DrakarNotifications/` by name, as `DrakarMobile/`.
- [x] `SWIFT_SRC` gains `DrakarNotifications`. `generate-version.mjs` still reads only the Mac
      targets: check it skips the new one.
- [x] `build-mobile` builds the scheme, which embeds the extension: CI covers it unchanged.

## Task 9: Docs, checks, review, ship

- [x] `docs/remote.md`: What notifies (the rules, away, the settings), the `notify` and
      `push` rows of the protocol table, the APNs secrets, and that a self-hosted relay sends
      no notifications. `SECURITY.md:48` loses "(once notifications come)". The spec's
      "Departures in the build (phase 3)". `PLAN.md`'s phase line. The CHANGELOG's Unreleased.
      The privacy page already describes the placeholder: check it still matches.
- [x] `swift test` in DrakarRemote, `make relay-test`, the hosted Remote tests,
      `make -C apps/apple build build-mobile`, `make audit`. Then the full suites once,
      comparing failures with the known flakes.
- [x] One review pass over the full diff, `model: opus`, `effort: high`; fix findings inline.
- [ ] **Needs the person:** the APNs secrets on the Worker (`wrangler secret put APNS_KEY`,
      `APNS_KEY_ID`), before the merge so the relay CI deploys can send.
- [ ] Rebase on `main`, land by fast-forward, push: CI deploys the relay. Check `/health`,
      and that an old Mac still pairs and reads.
- [ ] By hand, with the person's phone, a device build (sandbox APNs) against a Drakar built
      from the tree through the driving channel. Lock the phone and raise a permission:
      it notifies after the delay with the real text, Allow from the lock screen asks Face
      ID, and the session goes on. Deny. Reply to an ask and to a phone-sent turn's end.
      Three prompts in a burst make one notification. Nothing arrives while at the Mac in
      the away mode. Answering at the Mac removes it from the phone on the next open. A
      revoked phone gets nothing. The device row shows the last push.
- [ ] Then `make -C apps/apple testflight-ios`, and the same Allow on the TestFlight build
      (production APNs).
- [ ] Memory: the phase's landing and its live check.

## Risks

- **Provider token churn.** One Durable Object per Mac means one JWT per object, not one per
  Worker. APNs answers `TooManyProviderTokenUpdates` when a key is refreshed too often. The
  module-scope cache shares a token within an isolate, and the counts in the logs show
  whether more is needed (a token minted by a cron and kept in KV).
- **Background time** is the spike's 111 ms on Wi-Fi. Cellular and a cold launch are not
  measured; the "Not sent" fallback covers them.
- **The extension's 24 MB.** HPKE and a JSON decode are small, but the extension links
  `DrakarRemote` whole: its memory is measured once on the device.
