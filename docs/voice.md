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
  (`UserQuestion.answer(picked:other:)`); "deny" on a permission prompt, and "allow" selected
  for Return to confirm (see below).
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
| Model | 483 MB, pinned to a Hugging Face commit, checked by SHA-256 | macOS downloads and shares it; no Drakar network use |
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
behaviour unchanged; move Armada's Parakeet onto the pinned entries (it runs FluidAudio
0.15.6+11 with no model pin; swift-audio-models pins 0.18.4); then Drakar.

## Where models live

Two layouts, and Drakar uses both, the way each is safe to:

- **Installs go to the managed store** in the `group.io.mgcrea.audio-models` app group, which
  Cadence, Pochette and Pupitre already share (`ModelLocations.appGroup`). A Parakeet either
  app downloaded is the other's once the store reads the disk again: `ModelStore.state(of:)`
  answers from memory, so Drakar calls `refresh()` when it becomes active and before each
  dictation, and a model another app removed falls back to Apple rather than failing to load.
  Each app writes a claim (`Models/.claims/<bundle id>.json`) so no sweep takes what another app
  still pins; weights are checked by size and SHA-256. Remove asks first, naming the other apps
  (`removalWarning(for:)`), because removal takes every revision.
- **FluidAudio's own folder is read, never written:** `~/Library/Application
  Support/FluidAudio/Models`, where Armada and other FluidAudio tools put Parakeet. Drakar is not
  sandboxed, so it can read it directly and use a copy found there. It never sweeps or deletes
  it: that layout has no claims, and a managed store must never be pointed at it
  (`CadenceModelLocations.swift:11-14`).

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
- **A new connection, started only by a button:** Settings › Voice › Download Parakeet, to
  `huggingface.co` at the pinned commit. Pinning the commit is all `FluidAudioFetcher` does
  today: FluidAudio itself takes its host from `REGISTRY_URL` / `MODEL_REGISTRY_URL` and sends
  `HF_TOKEN` (and two other token variables) when the environment has them
  (`ModelRegistry.swift`, `HFClient.swift`), and a Drakar started from a terminal by the
  `drakar` command inherits that shell's environment. Armada's safeguards move into the shared
  fetcher, where Cadence gets them too: the host forced to `huggingface.co`, the token variables
  removed for the download, FluidAudio's offline mode put back whatever happens
  (`ParakeetRecognizer.swift:83-99`), and only one download at a time, since those switches are
  process-wide. Tests in swift-audio-models check each one. The claim gains a clause in
  README.md, SECURITY.md, PLAN.md and the website's privacy page in one commit, and the Trust
  heading changes. Apple's models are downloaded by macOS, which takes a sentence but no
  connection, as iCloud sync did.
- **The bundle audit:** link the voice kit as a dynamic framework, as Armada does for its
  `make audit`, so `audit-network.sh` allowlists FluidAudio's URL loading in that Mach-O alone
  and the Drakar executable's exact symbol list stays as it is. `make sign` signs inside out,
  so the framework is signed after Sparkle and before the app, with the hardened runtime and a
  timestamp, and the post-sign checks assert its team as they do Sparkle's: library validation
  refuses a framework signed by another team at launch, not at build.
- **Package weight:** swift-audio-models makes SwiftPM fetch mlx-swift, FluidAudio and WhisperKit
  even though Drakar links two products. That is checkout time on CI (30-minute limit, about ten
  minutes green today), not app size. Watch it on the first tagged run.

## In Drakar

- **Settings › Voice:** on/off, the engine, Parakeet's state (found in FluidAudio's folder,
  installed, or Download with progress, and Remove), the language for Apple, and the key.
- **Push-to-talk** in the composer: hold to talk, release to insert at the caret
  (`ReplyQuote.insert` is the template); a second key sends. The live words show in the
  composer as they are heard, Esc cancels.
- **Talk to the one that needs you:** the same key with nothing focused, or a menu item, goes
  to ⌘J's pick.
- **Question cards:** while one is up, the words are matched to its options ("option two", or an
  option's label) and otherwise go in as Other's text. Nothing is sent until the person
  releases the key, and the card shows the pick first.
- **Permission prompts are not cards.** A decision is only allow or deny
  (`PermissionDecision`), and `AgentSession.answer(_:_:)` writes it to the agent at once, so
  a misheard word would run a tool. Voice never allows by itself: "allow" selects Allow on
  the prompt, and Return confirms it. "Deny" may go straight through, since it runs nothing.
  The words are bound to the request shown when talking began (its `requestID`): if that prompt
  was answered or replaced in the meantime, they are dropped. Anything that is not clearly one
  of the two words leaves the prompt as it is, with no Other and no fallback. "Always allow"
  and plan approval are not offered by voice.

## Speech out, next

Read a turn's end aloud, or a question card. `VoiceAudio` matters once Drakar speaks while
listening: a reply rose 27 dB above the room through `AVSpeechSynthesizer.speak`, 5.5 dB
through the shared engine (`VoiceAudio.swift:7-10`). Kokoro is 95 MB, English, one voice, and is
skipped on macOS 26.4–26.5 for a BNNS crash; the system voice covers the rest.

## Open

- Should the composer's live words be the draft itself, or an overlay until release?
- Does the app group's Group Containers prompt appear for a Developer ID app with the profile?
  Check on a signed build before committing to the managed store.
- The size of Apple's asset per language is unpublished.
