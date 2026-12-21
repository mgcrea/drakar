// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "swift-render-kit",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "RenderKitText", targets: ["RenderKitText"]),
    .library(name: "RenderKitDiagnostics", targets: ["RenderKitDiagnostics"]),
    .library(name: "RenderKitMetal", targets: ["RenderKitMetal"]),
  ],
  targets: [
    .target(name: "RenderKitText"),
    .target(name: "RenderKitDiagnostics"),
    .target(name: "RenderKitMetal", dependencies: ["RenderKitDiagnostics", "RenderKitText"]),
    .testTarget(name: "RenderKitTests", dependencies: ["RenderKitDiagnostics", "RenderKitText", "RenderKitMetal"]),
  ])
