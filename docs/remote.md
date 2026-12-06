# Drakar for iPhone

Drakar for iPhone sees what the Mac's Drakar holds, from anywhere: what the sessions ask the
person, every session, and a session's transcript as it streams, and it answers and steers
them: permission prompts, questions, plans, MCP forms, the composer, a new session. It is
notified when a session needs the person away from the Mac, and answers from the notification
(phase 3). The design is
`docs/superpowers/specs/2026-11-29-iphone-companion-design.md`; this is what was built.

## The pieces

| Where | What |
| --- | --- |
| `apps/apple/Packages/DrakarRemote` | The wire (messages, frames, control words), the end to end channel, the handshake, pairing. macOS and iOS, no dependency beyond Foundation and CryptoKit, no socket. |
| `apps/apple/Drakar/Remote/` | The Mac: `RemoteLink` (pairing, one channel per phone, answers from `SessionMCPSource`), `RelayConnection` (the one socket), `RemoteStore` (identity in the login Keychain, phones in a 0600 file), `RemoteMapping`, `AwayNotifier` and `Presence` (what notifies), Settings › iPhone. |
| `apps/apple/DrakarMobile` | The iPhone app: `RelayMacConnection`, `DemoMacConnection`, `AppModel`, `Notifications` (permission, APNs token, categories), `NotificationResponder` (a notification's tap and buttons), the screens. |
| `apps/apple/DrakarNotifications` | The notification service extension (`io.mgcrea.Drakar.mobile.notifications`): opens the Mac's sealed alert with the pairing from the shared Keychain group. |
| `apps/relay` | The Worker at `relay.drakar.mgcrea.io`: one Durable Object per Mac. `make relay-deploy`, `make relay-test`. CI deploys it on every push to `main`, so a relay change goes live when it lands, before any app that uses it ships. |

## Pairing

Settings › iPhone › Pair iPhone makes a one-time secret and shows a QR code of
`drakar://pair?relay=<host>&mac=<macID>&key=<Mac's public key>&s=<secret>`, good for ten
minutes. The Mac tells the relay to expect the SHA-256 of a claim token derived from the
secret. The phone, from the scanner or the Camera opening the link, makes its key pair, id
and relay token, claims at `/v1/claim/<mac>/<device>` with the claim token, and sends its
public key and name sealed with a second key derived from the secret, which the relay cannot
derive. The Mac opens it, keeps the phone, answers `PairAccepted` the same way, and the
phone keeps the pairing in the Keychain group `75QE9PRT3V.io.mgcrea.Drakar.mobile.shared`.

Revoke (Settings › iPhone) or Unpair (the phone) forgets the phone at the relay and closes its
socket. Forget All also gives the Mac a new identity.

## The channel and the handshake

Each connection opens two HPKE contexts (Curve25519, SHA-256, ChaChaPoly, authenticated mode),
one per direction, their `info` naming the Mac, the phone and the direction. A frame that does
not open closes the channel. Because a context starts from whatever key its first frame
brings, each side's hello carries a challenge the other must echo:

    Mac → phone   hello(challenge: m)
    phone → Mac   hello(challenge: p, echo: m)
    Mac → phone   ready(echo: p)

The phone says nothing before the Mac's hello. A recorded connection replayed into a new one
carries an old echo and is refused.

## The relay

| Path | Who |
| --- | --- |
| `/v1/mac/<macID>` | The Mac, `Authorization: Bearer <token>`; the first token is kept (its hash). |
| `/v1/device/<macID>/<deviceID>` | A paired phone, with its own token. |
| `/v1/claim/<macID>/<deviceID>` | A phone pairing: the claim token as bearer, its own token in `X-Drakar-Device-Token`. |
| `/health` | `{"ok":true}` |

A frame is a version byte, a kind (`data`, `notify`, `control`), a 16-byte peer, then the
body; 1 MiB at most. The relay reads the header and `control` bodies only. It routes `data`,
answers `offline` when the addressee is not connected, and queues nothing. It tells the Mac
`claimed` and `online` when a phone pairs or connects, each phone `online` when the Mac
connects and `offline` when it goes. Eight phones per Mac, 50 frames a second sustained.
A `notify` from the Mac (`{"collapse", "sealed"}`, the alert sealed for one phone) goes to APNs
under the placeholder "Drakar / A session needs you.", and the Mac hears
`push(peer, status)`: `sent`, `noToken`, `limited` (2,000 a day per Mac), `refused`, or
`unavailable` when the Worker has no `APNS_KEY` / `APNS_KEY_ID` secret, as a self-hosted relay
has not: only Drakar's relay sends notifications. The two secrets are the team's APNs key, set
from `apps/relay` with `wrangler secret put APNS_KEY` (the `.p8`'s PEM) and
`wrangler secret put APNS_KEY_ID`; never in the repository. A phone's `register` counts only once the Mac confirmed it. Apple takes 4,096 bytes of
payload, so a sealed alert is capped at 2,800 bytes before base64url (`PushSeal.maximumSize`).

## Notifications

**What notifies** is the Mac's choice, in Settings › iPhone › Notifications: When I'm away from
this Mac (the default), Always, or Never; the away delay, 1 to 15 minutes (2); and When a
session offers something (off). Away is no keyboard or mouse input for the delay, or the screen
locked. A session's newest waiting item notifies once its 5 s settle is over, one per session,
and not again until it leaves the Inbox. An item that came while the person was at the Mac, and
still waits when they leave, notifies then. A turn the phone sent (`send` or `start`) notifies
when it ends: the row rests and its `lastActivity` moved past where it stood when the prompt
went. A turn that ends on a prompt or an ask notifies as that item. Background sessions'
items notify too, with Open only. `AwayNotifier` drives `NotifyCore`, a value state machine the
tests step through.

**The alert** (`PushAlert`) is sealed for each phone apart (`PushSeal`: HPKE with the label
`drakar-notify/1`, so it never opens as channel traffic), with its kind, the session, the text,
the Inbox count as the badge, its date, and the actions the Mac would take from that phone:
Allow and Deny for an answerable permission on a phone with Answer permission prompts on (never
folder trust or a plan); Reply for a question asking exactly one free-text, non-secret question;
Reply for an ask or a turn's end on a phone with Send work on. One collapse id per session, so a
newer alert replaces the older one.

**On the phone**, the extension opens the alert and shows its text, buttons, thread and badge; one
it cannot open, or older than an hour, stays the placeholder with Open only. Every action asks
to unlock the phone. A tap opens the session (the Inbox once it has gone). Allow, Deny and Reply
answer without opening the app: `NotificationResponder` wakes the connection (pinging one that
says open), waits for the handshake, and sends within 25 s; a refusal, or no answer in time,
comes back as a notification in the same thread. In the foreground nothing shows. When the app
hears the Inbox, delivered notifications whose item left it are removed and the badge is set.
The phone registers its token with the relay on its own socket after each connection, with the
push environment read from its `embedded.mobileprovision`. The sample Mac sends no
notifications.

## What the phone asks

`sessions`, `attention` (background sessions included, marked not answerable), `projects`,
`follow` (a page of the last 60 items, then `items` events as the transcript moves, each
under 512 KB), `earlier`, `unfollow`, `unpair`. The Mac also sends `sessionsChanged`,
`attentionChanged` and `licence` when they move. Anything else is answered `refused`.

Wire minor 1 adds the writes, each answered `ok`, `sent(queued:)`, `started(sessionID:)` or
`refused` in the Mac's own sentence (`SessionError.message`, without MCP's `hint`, which names
its tools): `send`, `stop`, `sendNow`, `takeIntoWindow`, `end` (the tab stays), `answerPermission`
(verdict, suggestions by index, reason, interrupt), `answerQuestion` (each question's text to its
answer), `answerForm` (action and typed values), `start`. Each attention item carries its
request whole (`WirePending`: tool, target, diff, the session-long suggestions with the Mac's
labels, the questions, the plan, the form's fields), so the Inbox and the session screen draw
from one list, cut to fit one event (512 KB): past it, the diffs go first, then the plans'
text; a plan is cut at 16 KB in any case. A phone talking to a minor-0 Mac hides what it can't
send.

**The phone sends intent, never a decision.** The Mac builds the reply from the request it
holds, with the code MCP's tools use (`PermissionAnswer`, `QuestionAnswers`, `FormAnswer` in
DrakarMCP): a phone can't send an `updatedInput` of its own. A deny without a reason says what
the window's Deny says. Grok's folder trust and an MCP server's link are the Mac's to answer.

**Each phone's switches** (Settings › iPhone, both on by default, kept in `devices.json`, a
phase-1 list reading as both on): **Send work** (start, send, stop, send now, end) and **Answer
permission prompts** (permissions and plans, and a start in Accept Edits, Auto or Bypass).
Questions and forms are never switched off; a reply to an ask is a message, so it is work. `RemoteLink` checks them before
`SessionSource`, then the window's own call refuses what it refuses (licence, read-only,
elsewhere). MCP's switches play no part.

**App Lock** (the phone's Settings, off by default): Face ID or the passcode at launch and after
5 minutes away; a cover hides the app while it is not in front, so the switcher's snapshot shows
nothing.

## Signing the iPhone targets

Both bundle ids are registered explicitly under the team's prefix `75QE9PRT3V`:
`io.mgcrea.Drakar.mobile` (push on) and `io.mgcrea.Drakar.mobile.notifications`. Keep it that
way for any target added later. The team also has a legacy App ID prefix, `CDV6DT8QF2`, and
automatic signing gives a target with no capability of its own the old "iOS Team Provisioning
Profile: *" under that prefix. The target then lands in another Keychain group, and its
Keychain reads fail with `errSecMissingEntitlement` (-34018). Seen on 2026-11-30 with the
spike's notification extension. Check a signed build with
`codesign -d --entitlements :- <app or appex>`: `application-identifier` must start with
`75QE9PRT3V.`.

A device build signs from the command line with the App Store Connect key, no Xcode account
needed: `xcodebuild build -scheme DrakarMobile -destination 'id=<udid>'
-allowProvisioningUpdates -authenticationKeyPath <AuthKey_….p8> -authenticationKeyID <id>
-authenticationKeyIssuerID <issuer>`.

## TestFlight

`make -C apps/apple testflight-ios` archives, exports, validates and uploads Drakar for iPhone.
The app record is "Drakar" (App Store Connect id 6841173958, SKU `drakar-ios`), created by hand
on 2026-11-30: Apple has no API that creates one. Its internal group, "Internal", gets every
build without review. The build number is the repository's commit count, passed at archive
time as the Mac app's is, so the pbxproj keeps 1 and a second upload needs a new commit. The
iPhone app's `MARKETING_VERSION` (1.0) is its own, apart from the Mac's.

## Trying it

- The phone without a Mac: launch with `-DemoMode`, or Try Without a Mac on the pairing screen.
  The sample Mac answers every write, so each card and the composer can be tried (App Review
  uses it).
- `make -C apps/apple build-mobile` builds the phone app for the Simulator; a device build signs
  automatically with the team's account.
- The phone against a real Mac: a Drakar built from this tree (not the one in use, whose
  sessions a relaunch would end), paired from Settings › iPhone. The spike's stand-in Mac that
  phase 1 was checked with was deleted on 2026-11-30.
- The Mac's side without a phone: `DrakarTests/Remote/RemoteLinkTests` plays the phone with
  `DrakarRemote`'s own channel against a relay stand-in, hosted.
