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

The phone waits 30 s for that answer, and Cancel ends the wait. Either closes the socket, which
is what frees it: a WebSocket's `receive` pays no attention to its task being cancelled. The
relay saying the Mac is away ends it at once.

Revoke (Settings › iPhone) or Unpair (the phone) forgets the phone at the relay and closes its
socket. Forget All also gives the Mac a new identity.

## The channel and the handshake

Each connection opens two HPKE contexts (Curve25519, SHA-256, ChaChaPoly, authenticated mode),
one per direction, their `info` naming the Mac, the phone and the direction. A frame that does
not open ends the channel, and each side then starts it again: the Mac with a fresh hello at
most once a second per phone (`RemoteLink.restartPeer`), the phone with a new socket. Only a
phone of another major version is dropped, after a goodbye. Because a context starts from whatever key its first frame
brings, each side's hello carries a challenge the other must echo:

    Mac → phone   hello(challenge: m)
    phone → Mac   hello(challenge: p, echo: m)
    Mac → phone   ready(echo: p)

The phone says nothing before the Mac's hello. A recorded connection replayed into a new one
carries an old echo and is refused.

Nothing else tells a phone that a hello was lost: the relay goes on answering its pings, and
it says nothing to a phone that connects while the Mac is online (see below). So the phone
gives the channel 35 s to open after it connects and 15 s after the relay's `online`, then
reconnects with its backoff. Both sides also give their pings a deadline, since a socket that
died with a network change may report no error for minutes: the phone 10 s every 25 s, the Mac
15 s every 30 s, 5 s on a wake or a path change, and 30 s for the first ping that proves a
new socket.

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
connects and `offline` when it goes. A phone that connects hears `offline` if the Mac is away
and nothing if it is there: the Mac's hello is its next word. Eight phones per Mac, 50 frames
a second sustained.

A new socket replaces the one its side had. The replaced socket stays in the Durable Object's
`getWebSockets()` in the CLOSING state until its peer answers the close, which a peer that
changed network never does, and a `send` to it throws. The relay therefore picks and counts
only sockets whose `readyState` is open (`openSockets`, `newestSocket`), and a send to another
peer's socket never throws into the caller. `test/relay.test.ts` models the half-closed
socket in workerd.
A `notify` from the Mac (`{"collapse", "id", "sealed"}`, the alert sealed for one phone) goes to APNs
under the placeholder "Drakar / A session needs you.", and the Mac hears
`push(peer, status, id, retry)`: `sent`, `noToken`, `limited` (2,000 a day per Mac),
`refused`, with `retry` when APNs was busy, failing or out of reach (429, 5xx, no answer), or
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

**One that did not get through** is sent again to the phones it missed (`NotifyCore.missed`,
`retries`), as long as what it says holds: the item, or another of its session's that it stood for,
still waits, or the session still rests where its turn ended. It goes as the item is now: a session
gone to the background since offers no Reply. The person must be away, as for any other; once they
are back, a turn's end is dropped, and an item waits for them to leave. One the relay could not take
goes when the relay is back. So does one whose socket went before the relay said how it did, which
may have left: its double shares its collapse id and replaces it, so the worst is a second buzz. One
the relay says to `retry` goes again after 15 s, 1 min and 5 min, then no more. Each sending has an
id of its own that the relay repeats, since a session's next alert can leave before word of the
last. A relay from before that id names no alert, and none of its refusals are retried.

**The alert** (`PushAlert`) is sealed for each phone apart (`PushSeal`: HPKE with the label
`drakar-notify/1`, so it never opens as channel traffic), with its kind, the session, the text,
the Inbox count as the badge, its date, and the actions the Mac would take from that phone:
Allow and Deny for an answerable permission on a phone with Answer permission prompts on (never
folder trust or a plan, nor a request whose command, path or arguments the alert had to cut:
nobody allows the end of a command they have not seen. An edit's alert names its files, not its
diff); Reply for a question asking exactly one free-text, non-secret question;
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

What a follow sends:

- The Mac follows the session's `transcript`, never `displayedTranscript`: that copy is for
  drawing and stays as it was while the session's pane is out of sight, which is when a phone
  reads it. A test hides a pane with `session.setComposerOnScreen(false)`.
- `items` events upsert only items from the oldest one the phone holds (`Peer.oldestHeld`:
  the first item of the page, moved up by each `earlier` page, never a queued prompt). The
  phone adds an item it does not know at the bottom, so a change above its page would land
  there. It gets that item, as it is then, with the earlier page.
- An `items` event with nothing upserted or removed tells a turn's start or end: the phone's
  "Working…" and Stop follow `isRunning` alone.
- A session can be open in the phone's two tabs. `AppModel` counts its viewers, by screen: the
  first one follows, the last one to leave unfollows. The tab that comes to the front appears
  before the other disappears, so one flag would end the follow under it.
- The phone follows again after each reconnect, asking for as many items as it held (up to
  500, the Mac's cap) and replacing its list. Keeping the earlier items instead would leave
  them stale, since the Mac sends changes from the new page's first item only.

Wire minor 1 adds the writes, each answered `ok`, `sent(queued:)`, `started(sessionID:)` or
`refused` in the Mac's own sentence (`SessionError.message`, without MCP's `hint`, which names
its tools): `send`, `stop`, `sendNow`, `takeIntoWindow`, `end` (the tab stays), `answerPermission`
(verdict, suggestions by index, reason, interrupt), `answerQuestion` (each question's text to its
answer), `answerForm` (action and typed values), `start`. Each attention item carries its
request whole (`WirePending`: tool, target, diff, the session-long suggestions with the Mac's
labels, the questions, the plan, the form's fields), so the Inbox and the session screen draw
from one list, cut to fit one event (512 KB): past it, the diffs go first, then the plans'
text, then what a permission would act on, to 500 characters; a plan is cut at 16 KB in any
case, and so is that target. The target is what the call acts on by its kind
(`RemoteMapping.target`: the command, the files, the URL), and all the arguments of an MCP tool
or one Drakar does not know. A target cut either way says so (`targetCut`), and the phone shows
it. It folds one over 8 lines or 320 characters, and enables Allow once it was unfolded. A phone
talking to a minor-0 Mac hides what it can't send.

**A write is done once** (wire minor 3). The phone can lose an answer: the connection drops, or the
Mac takes longer than the phone waits. It then gives the same write the same `Request.writeID` when
the person tries again, and the Mac answers what it answered the first time, or waits for the write
if it still runs (`WriteLedger`: per phone, over its reconnections, an hour or 200 writes, in
memory). A refusal is replayed too, Send work off among them: the phone, answered, gives the next
try a new id. The same write means the same body under the same key, within 10 minutes, its field
untouched since it was sent (`AppModel.unheard`): a "Yes" typed again answers something else, and so
does a start from another New Session sheet. A message whose session shows it since it was sent
went, answer or not: its draft is cleared (`settleSeen`).

- `RequestBody.happensOnce` says which have an id: messages, starts, notes and answers. Stop,
  Send Now and End have none. Asked for again they must act again, on the turn that runs then.
- An answer from a notification has 25 s. A connection lost under it is tried again under the same
  id, with a Mac of minor 3 only. If no answer comes once it was sent, the phone says the Mac did not
  confirm it, not that it wasn't sent.

**A reply names its ask** (wire minor 3). An ask or offer in text carries an id
(`WireAttention.askID`, `PushAlert.askID`), and the reply gives it back (`send`'s `askID`). It is
the id of the message the ask ends for Claude Code; the other agents number their messages again
when a history is loaded, so theirs is a hash of the ask's words. The Mac refuses it when that is no
longer the session's newest ask, or the person wrote since (`ProjectSession.stillAsks`), checked in
the same turn of the main actor as the send. The ask stands through a dismissal on the Mac, a turn a
background task's report started, and an idle compaction. A reply to the notification of a turn that
ended on no ask names none, and is an ordinary message.

**The phone sends intent, never a decision.** The Mac builds the reply from the request it
holds, with the code MCP's tools use (`PermissionAnswer`, `QuestionAnswers`, `FormAnswer` in
DrakarMCP): a phone can't send an `updatedInput` of its own. A deny without a reason says what
the window's Deny says. Grok's folder trust and an MCP server's link are the Mac's to answer.

**Each phone's switches** (Settings › iPhone, both on by default, kept in `devices.json`, a
phase-1 list reading as both on): **Send work** (start, send, stop, send now, end) and **Answer
permission prompts** (permissions and plans, and a start in Accept Edits, Auto or Bypass). With it
off, a start that names no mode and whose default would act unasked starts in Ask
(`PromptAuthor.person(asksFirst:)`), passed outright so that Claude Code's own `defaultMode` does not apply;
so does a message that launches again a session with no mode of its own. A session the person put
in Accept Edits stays in it, running or ended.
Questions and forms are never switched off; a reply to an ask is a message, so it is work. `RemoteLink` checks them before
`SessionSource`, then the window's own call refuses what it refuses (licence, read-only,
elsewhere). MCP's switches play no part.

**Teams** (wire minor 2). The row of a session that can lead a team carries a mark
(`WireSession.team`: the team's name, nil for Solo, its open workers, the questions waiting, a
revision). The whole of it (`team`: members, waiting notes, the 30 latest others) is asked for when
its sheet opens, and again each time the mark moves; how each member is doing is read from the
phone's own session list. The revision is a hash with no order, only compared. Teams are set up on
the Mac alone. The phone picks one (`teams`, `setTeam`, `WireStart.teamID`) and writes in its notes
(`postNote`, `answerNote`, `dismissNote`), all four under Send work.

- A worker starts in the mode Settings give its agent, which may act unasked. When its lead's
  prompt came from a phone with Answer permission prompts off, what the lead starts asks before it
  edits (`ProjectSession.startsAskFirst`, inherited, and kept over a relaunch), until the person's
  next prompt that doesn't queue behind that one. Limiting which teams such a phone may pick
  would not do: it can write to a lead whose team was picked, or edited, on the Mac.
- An ask in the Inbox or a notification may be a teammate's: it then carries `noteID`, and its
  answer is `answerNote`. A plain message would go to the lead, whose teammate would wait on. A
  phone from before minor 2 does send that message.
- What the phone sends or starts is the person's own prompt (`PromptAuthor.person`), unlike an
  agent's over MCP: it carries the team's instructions as the composer's does, names no other
  session as its origin, and makes a worker written to the person's, no longer closed with its
  lead. The Mac's window stays on the tab it shows (`Project.fromPhone`).

**Reconnecting**: the phone tries again by itself, with a backoff of up to a minute, and at once
when it comes to the front, when the network changes (`NWPathMonitor`), on Retry and on a pull to
refresh. A connection that says open is pinged first; one on its way is left alone, unless the
network it started on is gone.

**Drafts** are the model's, one per session, in memory: leaving a session keeps what was being
written. A draft goes once the Mac answered `sent`, less what was typed meanwhile. The field stays
enabled whatever the connection does; only Send waits. Stop and Send Now go under a key of their
own, so a message on its way never holds them back. Answers in the Inbox and notes to a team
are kept the same way (`AppModel.replies`), each under what it answers: an ask in text by its
message (its words, from an older Mac), so that a reply left unsent does not show under the next one. A note keeps its recipient with it
(`noteTargets`).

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

Archive from a clean worktree of `main` (`git worktree add --detach .claude/worktrees/testflight
main`), not from the main checkout: whatever is uncommitted there is compiled into the build,
and the number would still name the commit.

## Trying it

- The phone without a Mac: launch with `-DemoMode`, or Try Without a Mac on the pairing screen.
  The sample Mac answers every write, so each card and the composer can be tried (App Review
  uses it).
  Every sample session carries a pending ask, so what differs without one cannot be seen there
  (the transcript keeping its end when the keyboard comes up under an idle session). Settings ›
  Appearance is kept in the app's defaults across launches: once set, `xcrun simctl ui <device>
  appearance dark` no longer changes what the app draws.
- `-DemoMode -DemoStress` (Debug) makes the sample write without end in "Write the migration
  guide", over a long transcript, and gives the permission card a command too long to show
  folded, and puts a teammate's question in the Inbox. Try the scrolling with it: the suite below checks the rule (`Viewport.readsEnd`), not
  what SwiftUI reports to it.
- `make -C apps/apple test-mobile` runs the phone's own suite on a Simulator
  (`MOBILE_DESTINATION`), with a stand-in for the Mac: following, drafts, retry, pairing, and the views' rules. It is in
  `test-all` and not in CI.
- `make -C apps/apple build-mobile` builds the phone app for the Simulator; a device build signs
  automatically with the team's account.
- The phone against a real Mac: a Drakar built from this tree (not the one in use, whose
  sessions a relaunch would end), paired from Settings › iPhone. The spike's stand-in Mac that
  phase 1 was checked with was deleted on 2026-11-30.
- The Mac's side without a phone: `DrakarTests/Remote/RemoteLinkTests` plays the phone with
  `DrakarRemote`'s own channel against a relay stand-in, hosted.
