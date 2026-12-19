// swift-tools-version: 6.4
import PackageDescription

// AgentKit is a local Foundation-only package so tests still run offline.
let package = Package(
  name: "DrakarKit",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "DrakarKit", targets: ["DrakarKit"]),
    .library(name: "DrakarRender", targets: ["DrakarRender"]),
  ],
  dependencies: [.package(path: "../AgentKit")],
  targets: [
    .target(name: "DrakarRender"),
    .target(name: "DrakarKit", dependencies: ["DrakarRender", "AgentKit"]),
    .testTarget(name: "DrakarRenderTests", dependencies: ["DrakarRender"]),
    .testTarget(
      name: "DrakarKitTests", dependencies: ["DrakarKit"],
      // Goldens are read from the source tree by path, not bundled.
      exclude: ["Goldens"],
      // Lines captured from the real CLI; docs/claude-stream-json.md says how.
      resources: [.copy("Fixtures")]),
  ]
)
