// swift-tools-version: 6.3
import PackageDescription

// DrakarKit deliberately has ZERO dependencies and imports nothing above Foundation. Its one
// dependency is this package's own DrakarRender: what drawing a transcript needs (markdown,
// syntax, diffs, tool kinds, JSON values) and nothing that runs a process, so that it also
// builds for iOS, where Drakar for iPhone draws with it (spec 2026-11-29 §6.2).
// `swift test --package-path apps/apple/Packages/DrakarKit` must resolve nothing, run
// offline, and finish in well under a second.
//
// Everything that can be argued about in a unit test lives here, where a test never waits
// on a simulator or on a framework's build health. The UI frameworks stay in the app
// target, which is why a test that needs a device is the exception rather than the rule.
let package = Package(
  name: "DrakarKit",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "DrakarKit", targets: ["DrakarKit"]),
    .library(name: "DrakarRender", targets: ["DrakarRender"]),
  ],
  targets: [
    .target(name: "DrakarRender"),
    .target(name: "DrakarKit", dependencies: ["DrakarRender"]),
    .testTarget(name: "DrakarRenderTests", dependencies: ["DrakarRender"]),
    .testTarget(
      name: "DrakarKitTests", dependencies: ["DrakarKit"],
      // Goldens are read from the source tree by path, not bundled.
      exclude: ["Goldens"],
      // Lines captured from the real CLI; docs/claude-stream-json.md says how.
      resources: [.copy("Fixtures")]),
  ]
)
