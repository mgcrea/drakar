# Voice

A plan, not yet code. Drakar gains dictation into a session first and speech out later, on
the same shared kit Cadence and Armada move onto. Decided 2026-12-18: offer both Parakeet and
Apple's dictation, share installed models with Cadence, and let Drakar download Parakeet
itself. This replaces the "skip: macOS Dictation works in any text view" rows for
`start_speech_to_text` / `stop_speech_to_text` in [extension-parity.md](extension-parity.md).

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
| `AppleDictationRecognizer`, plus contextual strings | `AppleSpeech` | Cadence, hints from Armada |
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
  Cadence, Pochette and Pupitre already share (`ModelLocations.appGroup`). A Parakeet either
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

The app group is a restricted entitlement for a Developer ID app, so it goes through the
provisioning profile, like the iCloud key-value store did.

## What it costs in signing and the network claim

- **Entitlements go from three to five,** of two kinds. `com.apple.security.application-groups`
  is restricted: the profile must grant it, and `scripts/profile-check.sh` checks that.
  `com.apple.security.device.audio-input` is a hardened-runtime capability no profile grants, so
  `profile-check.sh` must stop requiring every signed key in the profile and check only the
  restricted ones, while `SIGNED_ENTITLEMENTS` and the post-sign "exactly the three" check keep
  asserting the whole signed set, now five. `scripts/audit-network.sh` and
  `docs/icloud-sync.md` change with them. `NSMicrophoneUsageDescription` goes in
  `Drakar-Info.plist`.
- **A build with no profile has no voice.** Without a Developer ID certificate `make sign` signs
  with Apple Development and strips every entitlement (`Makefile:255-264`), so the hardened
  runtime would refuse the microphone. Settings › Voice says so and turns the switch off, rather
  than offering a microphone that never opens. The release profile is regenerated with the app
  group and CI's copy replaced; both signing paths are tried, and `make audit-release` runs on
  the notarized, stapled build.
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
  checked against a short list of Hugging Face hosts measured on a real download, and the
  result written in FluidAudio's layout so `ParakeetEngine` loads it as before. There is no
  process-wide switch left to restore. Tests in swift-audio-models serve the files from memory
  and check the hosts, the headers and a refused redirect. Cadence gets the same downloader.
  The claim gains a clause in README.md, SECURITY.md, PLAN.md and the website's privacy page in
  one commit, naming the hosts, and the Trust heading changes. Apple's models are downloaded by
  macOS, which takes a sentence but no connection, as iCloud sync did.
- **The bundle audit:** link the voice kit as one dynamic framework, a façade in Drakar's tree
  over every product it needs (`SpeechTranscription`, `AppleSpeech`, `FluidAudioEngines`,
  `AudioModels`, `VoiceIO`), as Armada does for its `make audit`, so `audit-network.sh`
  allowlists the kit's URL loading (and FluidAudio's, linked though never asked to download) in
  that Mach-O alone, and the Drakar executable's exact symbol list stays as it is. `make sign` signs inside out,
  so the framework is signed after Sparkle and before the app, with the hardened runtime and a
  timestamp, and the post-sign checks assert its team as they do Sparkle's: library validation
  refuses a framework signed by another team at launch, not at build.
- **Package weight:** swift-audio-models makes SwiftPM fetch mlx-swift, FluidAudio and WhisperKit
  even though Drakar links none of them. That is checkout time on CI (30-minute limit, about ten
  minutes green today), not app size; the framework's own size and its audit rows are measured
  on the first build.

## In Drakar

- **Settings › Voice:** on/off, the engine, Parakeet's state (found in FluidAudio's folder,
  installed, or Download with progress, and Remove), the language for Apple, and the key.
- **Push-to-talk** in the composer: hold to talk, release to insert at the caret
  (`ReplyQuote.insert` is the template); a second key sends. The live words show in the
  composer as they are heard, Esc cancels.
- **Talk to the one that needs you:** the same key with nothing focused, or a menu item, goes
  to ⌘J's pick.
- **The microphone's lifetime.** It runs only while a dictation does, and the orange dot says
  so. A dictation is cancelled, and the microphone stopped, when Drakar stops being the active
  app, when its target session or window goes away, and when a sheet opens over it. Capture
  stops before the final recognition is awaited, never after. Cadence's start generation is
  kept (`DictationCapture.swift:49-53`): a microphone permission answered after the start was
  cancelled starts nothing. A dictation started from the menu, with no key held, ends at a
  pause, on the same item again, or at a 60-second limit.
- **Question cards:** voice fills the card, it never answers it. The words are matched to the
  options ("option two", or an option's label), and otherwise go in Other's field when the
  question offers one (`allowsOther`); with no Other, unmatched words change nothing. Sending
  stays the card's own button or key, after the person has seen the pick, and the card's checks
  for several questions and multi-select apply as typed. A secret question (`isSecret`) takes no
  voice at all. The words are bound to the session, request and question shown when talking
  began, and dropped if that card was answered or replaced; an earlier question, which
  takes the session over to answer (`project.takeOver`), is filled the same way and never sent
  by voice.
- **Permission prompts take "deny" only.** A decision is allow or deny (`PermissionDecision`),
  `AgentSession.answer(_:_:)` sends it at once, and Return already presses Allow on the sheet
  (`PermissionSheet.swift:98-101`), so any voice path to Allow would let a late recognition or a
  Return meant for the composer run a tool. Voice can say "deny", which runs nothing, bound to
  the request shown when talking began; anything else leaves the prompt as it is. Allow,
  always allow, Trust and plan approval stay clicks or keys, as today. While a dictation runs
  and until its words are placed, a permission sheet that appears does not take Return.

## Speech out, next

Read a turn's end aloud, or a question card. `VoiceAudio` matters once Drakar speaks while
listening: a reply rose 27 dB above the room through `AVSpeechSynthesizer.speak`, 5.5 dB
through the shared engine (`VoiceAudio.swift:7-10`). Kokoro is 95 MB, English, one voice, and is
skipped on macOS 26.4–26.5 for a BNNS crash; the system voice covers the rest.

## Open

- Which hosts a Parakeet download really reaches (Hugging Face's own, and the storage hosts it
  redirects to): measure on a real download before writing the allow list and the claim.
- Listing every file of the Parakeet repository at the pinned commit in its entry: generated
  once when the pin moves, by a script in swift-audio-models.

- Should the composer's live words be the draft itself, or an overlay until release?
- Does the app group's Group Containers prompt appear for a Developer ID app with the profile?
  Check on a signed build before committing to the managed store.
- The size of Apple's asset per language is unpublished.
