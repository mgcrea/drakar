// swift-tools-version: 6.3
import PackageDescription

// Drakar's voice: dictation on the speech kit Cadence shares (swift-audio-models'
// SpeechTranscription, AppleSpeech, FluidAudioEngines, AudioModels and VoiceIO), behind a
// small API of Foundation types. The app adapts it to DrakarKit's `VoiceEngineProvider`
// (Drakar/Voice/SpeechKitProvider.swift); this package does not depend on DrakarKit, which the
// app links statically and which a framework of its own would carry a second copy of.
//
// **A dynamic library on purpose**, as Armada's ArmadaSpeech is. The kit loads URLs: its
// hardened fetcher downloads Parakeet when Settings › Voice › Download is pressed, and
// FluidAudio carries a downloader of its own, linked though never asked to download. Linked
// statically, those symbols would land in Drakar's own executable, whose exact symbol list
// `scripts/audit-network.sh` asserts. As a framework they sit in one Mach-O,
// `Contents/Frameworks/DrakarVoice.framework`, and the audit allowlists that binary alone,
// the way it names Sparkle's.
let package = Package(
  name: "DrakarVoice",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "DrakarVoice", type: .dynamic, targets: ["DrakarVoice"])
  ],
  dependencies: [
    // TEMP: until swift-audio-models 0.12.0 is tagged
    .package(path: "/Users/olivier/Projects/swift-audio-models/.claude/worktrees/voice-dictation")
  ],
  targets: [
    .target(
      name: "DrakarVoice",
      dependencies: [
        .product(name: "AudioModels", package: "voice-dictation"),
        .product(name: "SpeechTranscription", package: "voice-dictation"),
        .product(name: "AppleSpeech", package: "voice-dictation"),
        .product(name: "FluidAudioEngines", package: "voice-dictation"),
        .product(name: "VoiceIO", package: "voice-dictation"),
      ]),
    .testTarget(
      name: "DrakarVoiceTests",
      dependencies: ["DrakarVoice", .product(name: "VoiceIO", package: "voice-dictation")]),
  ]
)
