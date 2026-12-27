# Voice

The design of Drakar's voice, built on branch `voice` (2026-12-18/19): dictation into a
session, with speech out to come, on the same shared kit Cadence and Armada move onto. Decided
2026-12-18: offer both Parakeet and Apple's dictation, share installed models with Cadence, and
let Drakar download Parakeet itself. This replaces the "skip: macOS Dictation works in any text
view" rows for `start_speech_to_text` / `stop_speech_to_text` in
[extension-parity.md](extension-parity.md).

Where it lives: `apps/apple/Drakar/Voice/` (the coordinator, Settings › Voice, the signing
check, `SpeechKitProvider`), DrakarKit's `Voice/` (the engine protocol and
`DictationController`, testable with a stand-in engine), and
`apps/apple/Packages/DrakarVoice`, the dynamic framework over swift-audio-models.

## Decisions

- **Push-to-talk is ⌥⇧Space by default**, changeable in Settings › Voice. Taken: Cadence's
  global ⌥Space, Armada's ⌃⌥Space, and macOS's own ⌃⌥Space (next input source).
- **The live words are the composer's draft, at the caret,** not an overlay: each partial is
  written over the last one's range in the draft, where the caret was, and the final words
  over the last partial. A cancel (Esc, Drakar losing focus, the session going away) puts the
  draft back as it was. A question card or a permission prompt sees only the final words.
- **Hosts, measured 2026-12-18 on a real Parakeet download:** `huggingface.co` answers a file
  Git keeps itself with a relative 307 (to `/api/resolve-cache/…`, same host), and an LFS file
  (the weights) with a 302 to a signed URL on `us.aws.cdn.hf.co`. The fetcher
  (swift-audio-models' `HardenedFetcher`, `HostAllowlist.huggingFace`) allows `huggingface.co`
  exactly and any subdomain of `hf.co`, HTTPS only, every redirect checked before it is asked,
  an ephemeral session with no cookies, cache, credentials or proxy, and no `Authorization`,
  `Proxy-Authorization` or `Cookie` header (`HF_TOKEN` is never read). Every file of the entry
  is checked by size and SHA-256 before use.
- **Debug gets the microphone and nothing else.** `apps/apple/Drakar-Debug.entitlements`
  (`com.apple.security.device.audio-input` alone) is the Drakar target's Debug
  `CODE_SIGN_ENTITLEMENTS`, so a Debug build can dictate under the hardened runtime. Without
  the release profile it cannot be authorized for the app group, and on macOS 15 and later
  touching a group container the app is not authorized for prompts the person, so Debug (and
  any build without the group in its signature and an embedded profile, `VoiceSigning`) keeps
  its models in a folder of Drakar's own in Application Support and never asks for the group's
  container.
- **The release profile must be regenerated with the app group before the next release.** The
  committed `apps/apple/Drakar.provisionprofile` grants the sync keys but not
  `group.io.mgcrea.audio-models` (checked 2026-12-18), so `scripts/profile-check.sh` refuses a
  Developer ID signature until the App ID has the group and the profile is made again
  ([icloud-sync.md](icloud-sync.md), "The provisioning profile").

## Why Drakar, when Cadence already dictates into any app

Cadence 1.4.0 already types into Drakar's composer, sends with Return, and turns "slash commit"
into `/commit`. Drakar's own dictation is worth building only for what Cadence cannot see:

- **Where the words go.** Talk to the session that needs you (⌘J's pick,
  `NextNeedingYouCommand`) without clicking into its composer first; queued when it is mid-turn.
- **Cards by voice.** "Option two" or a spoken option label on a question card
  (`UserQuestion.answer(picked:other:)`) fills the card for the person to send; "deny" on a
  permission prompt. Voice never allows a tool (see below).
- **The project's words.** Slash commands and skills (`Project.slashCommands(for:)`), the files
  the session touched, and session titles, given to Apple's recognizer as contextual strings.
  Armada already does this (`VoiceCapture.swift:218-222`, at most 100 strings of 60 characters).
  Parakeet takes no hints, so Drakar fixes command names after recognition, as Cadence's
  "slash" matching does.

Cadence's shortcut is a global `RegisterEventHotKey`, which takes the key before Drakar sees
it. Give the two apps different keys; no code in either. Drakar's key is a local one, active
only while a Drakar window is in front: Drakar has no global hotkey today and does not need
one for this.

## Engines

| | Parakeet TDT v3 | Apple `DictationTranscriber` |
|---|---|---|
| Quality | Better in practice (Armada measured French found on 4 of 4 questions where Apple heard "Hermana" for "Armada") | Weaker, one language per dictation |
| Languages | 25 European, detected per dictation | One, chosen up front |
| Hints | None | Contextual strings |
| Model | 483 MB, pinned to a Hugging Face commit, weights checked by SHA-256 | macOS downloads and shares it; no Drakar network use |
| First use | 12.8 s Neural Engine compile, 0.13 s after | Asset download if missing; fails offline |
| Permissions | Microphone | Microphone only (no Speech Recognition prompt for `SpeechAnalyzer`) |

Parakeet when installed, Apple otherwise, and a setting to prefer Apple (for the hints). The
live loop is the one Armada and Cadence already share: transcribe the whole buffer again every
half second, and once more at the end (at most 0.125 s a pass on a 16 s question).

## The shared kit

The pieces move into **swift-audio-models**, not swift-audio-kit (file formats). Today they are
copied: Cadence ported its capture from Armada, and `TapPipe`, `Flag`, the live loop and
`SilenceDetector` have since drifted between the two.

| Piece | Goes to | From |
|---|---|---|
| `LiveDictation` (public init), `DictationRecognizer`, `DictationError` with no app name in it | `SpeechTranscription` | Cadence `CadenceEngines/Dictation` |
| `AppleDictationRecognizer`, plus contextual strings and the reserved-locale release `AppleSpeechEngine` already does (`localesToRelease`; Cadence's recognizer releases none, and a sixth language fails at about 5 per app, observed on macOS 26.5) | `AppleSpeech` | Cadence, hints from Armada |
| `ParakeetDictationRecognizer(engine: ParakeetEngine, expectedLanguages:)` | `FluidAudioEngines` | Cadence; catalog lookup (`EngineEntry`, `CatalogModels`) stays in Cadence |
| Microphone capture, `TapPipe`, `SilenceDetector` | new product, `VoiceIO` | Cadence's `DictationCapture` (public API, app-supplied wording), Cadence's `SilenceDetector` |
| `VoiceAudio` (one engine for mic and speaker, echo cancellation) | `VoiceIO`, with speech out | Armada |
| Kokoro entry and `KokoroSynthesizer`, system-voice rendering, sentence queue | `SpeechSynthesis` or a lighter sibling, with speech out | Armada |

Parakeet errors are surfaced, not turned into empty text as `ParakeetDictationRecognizer` does
today (`:161-171`).

Order: release swift-audio-models with dictation and `VoiceIO`; move Cadence onto it with
behaviour unchanged; then Drakar. Armada comes last and is not on Drakar's path: its one
FluidAudio pin (revision `6428e29`, 0.15.6+11, `ArmadaSpeech/Package.swift:21-29`) serves both
Parakeet and Kokoro, while swift-audio-models pins exactly 0.18.4, so Armada moves both at once
and is tested on both, Kokoro's lexicon download included.

## Where models live

Two layouts, and Drakar uses both, the way each is safe to:

- **Installs go to the managed store** in the `group.io.mgcrea.audio-models` app group, which
  Cadence, Pochette and Pupitre already share (`ModelLocations.appGroup`), on a build signed
  with the group and an embedded profile that grants it. Any other build (Debug, a build
  signed without the Developer ID profile) installs into a store of Drakar's own in
  Application Support instead, and says so in Settings › Voice ("this build can't share models
  with Cadence"). A Parakeet either
  app downloaded is the other's once the store reads the disk again: `ModelStore.state(of:)`
  answers from memory, so Drakar calls `refresh()` when it becomes active and before each
  dictation. Refresh is not enough on its own (it skips an install in progress, and another
  app can remove a revision just after), so the folder is checked again when Parakeet loads, a
  loaded engine is dropped when the revision it came from changes, and a model that is gone or
  fails to load falls back to Apple for that dictation. Only `.ready`, the pinned revision, is
  used; an `.outdated` one another app still claims is not. Each app writes a claim
  (`Models/.claims/<bundle id>.json`) so no sweep takes what another app still pins; weights are
  checked by size and SHA-256. Remove asks first, naming the other apps
  (`removalWarning(for:)`), because removal takes every revision.
- **FluidAudio's own folder is read, never written:** `~/Library/Application
  Support/FluidAudio/Models`, where Armada and other FluidAudio tools put Parakeet. Drakar is not
  sandboxed, so it can read it directly. It never sweeps or deletes it: that layout has no
  claims, and a managed store must never be pointed at it (`CadenceModelLocations.swift:11-14`).
  Nothing there is checked (`FluidAudioFolder` looks for completeness only), so a copy found
  there is used only after its weights match the pinned entry's sizes and SHA-256, checked once
  and remembered by file size and modification date; a copy that does not match is ignored and
  Settings offers Download. It loads through `ParakeetEngine`'s local-only path, which never
  downloads.

The app group goes through the provisioning profile, like the iCloud key-value store did. It
is validated rather than restricted: a Developer ID app signed with a `group.` id its profile
does not grant still launches, but macOS 15 and later ask the person before every use of the
group's container, which is why Drakar touches it only when the profile grants it.

## What it costs in signing and the network claim

- **Entitlements went from three to five,** of two kinds. `com.apple.security.application-groups`
  is validated against the profile, and `scripts/profile-check.sh` checks the profile grants
  it. `com.apple.security.device.audio-input` is a hardened-runtime capability no profile
  grants, so `profile-check.sh` no longer requires every signed key in the profile: it sorts
  each key into profile-backed (the three sync keys and the app group, which the profile must
  grant) or runtime (the microphone, skipped), and refuses a key in neither list.
  `SIGNED_ENTITLEMENTS` and the post-sign check assert the whole signed set, now five.
  `scripts/audit-network.sh` holds the file's values exact, and `Drakar-Debug.entitlements`
  (the microphone alone) as the one file the project names for the Mac, on Debug.
  The shared store is used only when the embedded profile, decoded (CMS), grants the group
  (patterns read as `profile-check.sh` reads them) and has not expired; anything else keeps
  Drakar's own folder (`VoiceSigning`).
  `NSMicrophoneUsageDescription` in `Drakar-Info.plist`: "Drakar listens only while you dictate
  to a session, and transcribes on this Mac."
- **A build with no profile has no voice.** Without a Developer ID certificate `make sign` signs
  with Apple Development and strips every entitlement, so the hardened runtime would hand it
  silence. Settings › Voice says so ("This build of Drakar isn't signed for the microphone.")
  rather than offering a microphone that never opens, and `make sign`'s warning names it. The
  release profile has to be regenerated with the app group and the committed copy replaced
  before the next release (see Decisions); then both signing paths are tried, and
  `make audit-release` runs on the notarized, stapled build.
- **A new connection, started only by a button:** Settings › Voice › Download Parakeet, to
  Hugging Face at the pinned commit. FluidAudio's own downloader cannot be kept to that:
  it takes its host from `REGISTRY_URL` / `MODEL_REGISTRY_URL`, sends `HF_TOKEN` (and two other
  token variables) from the environment (`ModelRegistry.swift`, `HFClient.swift`), follows the
  `Link` header's next page wherever it points (`HFClient.nextPageURL`, `HFTreeLister.swift:123`),
  and builds a default session with proxies from `https_proxy` / `http_proxy`. A Drakar started
  by the `drakar` command inherits that shell's environment. Armada works around it by
  changing process-wide state (`unsetenv`, `ModelHub.offlineMode`, `ParakeetRecognizer.swift:92-95`),
  which races any other load in the process and leaves offline mode on even if it was off.
  So Parakeet is not fetched through FluidAudio at all. swift-audio-models already downloads
  pinned files itself for its Hugging Face entries (`AudioModels/FileFetcher.swift`,
  `URLSessionFetcher(configuration:)`): Parakeet's entry lists every file at the pinned commit,
  not only the weights, and the kit fetches them with an ephemeral session (no cookies, no
  cache, no credentials, no proxy taken from the environment), HTTPS only, every redirect
  checked against the Hugging Face hosts measured on a real download (Decisions), and the
  result written in FluidAudio's layout so `ParakeetEngine` loads it as before. There is no
  process-wide switch left to restore. Tests in swift-audio-models serve the files from memory
  and check the hosts, the headers and a refused redirect. Cadence gets the same downloader.
  The claim gained one clause, in README.md, SECURITY.md, PLAN.md, the audit script's header
  and the website's privacy page alike: "and, when you press Download in Settings › Voice, the
  Parakeet speech model from Hugging Face (huggingface.co and its download hosts under
  hf.co), at a pinned commit, with every file checked". Apple's model is downloaded by macOS,
  which takes a sentence but no connection, as iCloud sync did: "and, when you dictate with
  Apple's recognizer, macOS downloading Apple's speech model if this Mac lacks it". The
  website's Trust section gained a card and a heading clause ("and a speech model you
  download"), and the privacy page a Dictation section.
- **The bundle audit:** the voice kit is one dynamic framework, `DrakarVoice`, a façade in
  Drakar's tree over every product it needs (`SpeechTranscription`, `AppleSpeech`,
  `FluidAudioEngines`, `AudioModels`, `VoiceIO`), as Armada's ArmadaSpeech is, so
  `audit-network.sh` allowlists the kit's URL loading (and FluidAudio's, linked though never
  asked to download) in that Mach-O alone, and the Drakar executable's exact symbol list
  stayed as it was. The row, `Contents/Frameworks/DrakarVoice.framework/Versions/A/DrakarVoice`,
  measured 2026-12-18 on an unsigned Release build, exact both ways: `_OBJC_CLASS_$_NSURLSession`,
  `_OBJC_CLASS_$_NSURLSessionConfiguration`, `_getaddrinfo` (FluidAudio's, as in Armada) and
  the CFNetwork link. A bundle without the framework fails rather than keeping the pardon.
  `make sign` signs inside out, so the framework is signed after Sparkle and before the
  session host and the app, with the hardened runtime and a timestamp and no entitlements, and
  the post-sign checks assert it carries none and its team, as they do Sparkle's: library
  validation refuses a framework signed by another team at launch, not at build.
- **Package weight:** swift-audio-models makes SwiftPM fetch mlx-swift, FluidAudio and WhisperKit
  even though Drakar links none of them. That is checkout time on CI (30-minute limit, about ten
  minutes green today), not app size; the framework's own size and its audit rows are measured
  on the first build.

## In Drakar

- **Settings › Voice:** on/off, the engine, Parakeet's state (found in FluidAudio's folder,
  installed, or Download with progress, and Remove), the language for Apple, and the key.
- **Push-to-talk** in the composer: hold to talk, release to insert at the caret, or in place
  of the selection as typing would (`ReplyQuote.insert` is the template); a second key sends.
  The live words show in the composer as they are heard, Esc cancels. The placed words are one
  change for Undo (the window's undo manager, "Undo Dictation"). While voice is on, every press
  of the key is voice's, even one that starts nothing (a dictation already running): typed
  into the composer it would edit the draft under the live words.
- **Talk to the one that needs you:** the same key with nothing focused, or a menu item, goes
  to ⌘J's pick, when it is a tab of a window; a session listed elsewhere starts nothing. A key
  pressed in a sheet goes to the sheet's window's project; under a sheet only that window's own
  permission prompt takes voice, and nothing goes on to another project's session.
- **The microphone's lifetime.** It runs only while a dictation does, and the orange dot says
  so. A dictation is cancelled, and the microphone stopped, when Drakar stops being the active
  app, when its target session or window goes away, when a sheet opens over it, when the
  window the key went down in stops being key (its key-up goes elsewhere), and when voice is
  turned off. A start is `.starting` before the key's handler returns, so a key-up or a cancel
  that comes before the microphone opens ends it there, and the microphone never opens after
  the key is up. A finish queued by a key-up, a pause or the time limit is tied to its own
  dictation and leaves a later one alone. Parakeet failing to load falls back to
  Apple only for a start nobody ended meanwhile. Capture
  stops before the final recognition is awaited, never after. Cadence's start generation is
  kept (`DictationCapture.swift:49-53`): a microphone permission answered after the start was
  cancelled starts nothing. A dictation started from the menu, with no key held, ends at the
  first pause after speech (the kit says it once, and the recognizer can be a pass behind it,
  so the final recognition decides what was said), on the same item again, or at a 60-second
  limit.
- **Keeping a recognizer ready** while voice is on: Parakeet is loaded in the background; Apple's
  only when `AssetInventory` already reports its assets installed for the language, read
  without asking for them, so no asset is downloaded before a dictation asks for one.
- **Question cards:** voice fills the card, it never answers it. The words are matched to the
  options ("option two", or an option's label), and otherwise go in Other's field when the
  question offers one (`allowsOther`); with no Other, unmatched words change nothing. Sending
  stays the card's own button or key, after the person has seen the pick, and the card's checks
  for several questions and multi-select apply as typed. A secret question (`isSecret`) takes no
  voice at all. The words are bound to the session, request and question shown when talking
  began (the request, the call, and the question's place and text in the panel), and dropped
  if that card was answered or replaced or another of its questions is shown; the dictation
  says it placed them only once a panel took them. An earlier question, which
  takes the session over to answer (`project.takeOver`), is filled the same way and never sent
  by voice.
- **Permission prompts take "deny" only.** A decision is allow or deny (`PermissionDecision`),
  `AgentSession.answer(_:_:)` sends it at once, and Return already presses Allow on the sheet
  (`PermissionSheet.swift:98-101`), so any voice path to Allow would let a late recognition or a
  Return meant for the composer run a tool. Voice can say "deny", which runs nothing, bound to
  the request shown when talking began (its session's and its id: two sessions' requests can
  share one); anything else leaves the prompt as it is. The whole utterance as heard, before
  fillers are dropped or "slash …" is read as a command, must be "deny", "deny it", "refuse" or
  "refuser" (case and punctuation aside), so
  "cancel", "stop" or "no" said to abandon the dictation deny nothing. Allow, always allow,
  Trust and plan approval stay clicks or keys, as today. While a dictation runs, while its key
  is held, and for 1.5 s after either ends, Return presses no default button: the permission
  sheet's Allow, Review's Accept, or a card's Answer. Only the prompt's own sheet, already up
  or the one ⌘J brings up, leaves a permission dictation running; any other sheet cancels it.

## Speech out, next

Read a turn's end aloud, or a question card. `VoiceAudio` matters once Drakar speaks while
listening: a reply rose 27 dB above the room through `AVSpeechSynthesizer.speak`, 5.5 dB
through the shared engine (`VoiceAudio.swift:7-10`). Kokoro is 95 MB, English, one voice, and is
skipped on macOS 26.4–26.5 for a BNNS crash; the system voice covers the rest.

## Open

- **Before the next release:** regenerate the Developer ID profile with the app group (App ID
  › App Groups › `group.io.mgcrea.audio-models`, then a new profile over
  `apps/apple/Drakar.provisionprofile`); until then `make sign` refuses a Developer ID
  signature.
- Does the app group's Group Containers prompt stay away for a Developer ID app whose profile
  grants the group? Check on the first signed build, with Cadence's store already present.
- `make audit-release` on a signed, notarized build: the DrakarVoice row was measured on an
  unsigned Release build, and CI's Swift could mangle or link differently.
- Listing every file of the Parakeet repository at the pinned commit in its entry: generated
  once when the pin moves, by a script in swift-audio-models.
- The size of Apple's asset per language is unpublished.

Resolved 2026-12-18: the hosts a Parakeet download reaches (measured, see Decisions), and the
composer's live words (the draft itself). Resolved 2026-12-19: DrakarVoice takes
swift-audio-models from its 0.12.0 tag.

Resolved 2026-12-20: swift-audio-models is public, so CI builds Drakar.
