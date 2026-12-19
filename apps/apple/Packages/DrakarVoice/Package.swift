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
    .package(
      url: "https://github.com/mgcrea/swift-audio-models.git", .upToNextMinor(from: "0.12.0"))
  ],
  targets: [
    .target(
      name: "DrakarVoice",
      dependencies: [
        .product(name: "AudioModels", package: "swift-audio-models"),
        .product(name: "SpeechTranscription", package: "swift-audio-models"),
        .product(name: "AppleSpeech", package: "swift-audio-models"),
        .product(name: "FluidAudioEngines", package: "swift-audio-models"),
        .product(name: "VoiceIO", package: "swift-audio-models"),
      ]),
    .testTarget(
      name: "DrakarVoiceTests",
      dependencies: ["DrakarVoice", .product(name: "VoiceIO", package: "swift-audio-models")]),
  ]
)
