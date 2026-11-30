# Drakar for iPhone

Drakar for iPhone sees what the Mac's Drakar holds, from anywhere: what the sessions ask the
person, every session, and a session's transcript as it streams. Phase 1 reads; answering,
sending and notifications follow. The design is
`docs/superpowers/specs/2026-11-29-iphone-companion-design.md`; this is what was built.

## The pieces

| Where | What |
| --- | --- |
| `apps/apple/Packages/DrakarRemote` | The wire (messages, frames, control words), the end to end channel, the handshake, pairing. macOS and iOS, no dependency beyond Foundation and CryptoKit, no socket. |
| `apps/apple/Drakar/Remote/` | The Mac: `RemoteLink` (pairing, one channel per phone, answers from `SessionMCPSource`), `RelayConnection` (the one socket), `RemoteStore` (identity in the login Keychain, phones in a 0600 file), `RemoteMapping`, Settings › iPhone. |
| `apps/apple/DrakarMobile` | The iPhone app: `RelayMacConnection`, `DemoMacConnection`, `AppModel`, the screens. |
| `apps/relay` | The Worker at `relay.drakar.mgcrea.io`: one Durable Object per Mac. `make relay-deploy`, `make relay-test`. |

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
`notify` is answered `limited` until phase 3.

## What the phone asks

`sessions`, `attention` (background sessions included, marked not answerable), `projects`,
`follow` (a page of the last 60 items, then `items` events as the transcript moves, each
under 512 KB), `earlier`, `unfollow`, `unpair`. The Mac also sends `sessionsChanged`,
`attentionChanged` and `licence` when they move. Anything else is answered `refused`.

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
- `make -C apps/apple build-mobile` builds the phone app for the Simulator; a device build signs
  automatically with the team's account.
- The phone against the live relay without a second Drakar: the spike's stand-in Mac
  (`.claude/spikes/iphone/standin`, not in the repo) connects as a Mac with sample sessions and
  writes a pairing link to open on the phone.
