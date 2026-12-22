// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "swift-render-kit",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "RenderKitScroll", targets: ["RenderKitScroll"]),
    .library(name: "RenderKitList", targets: ["RenderKitList"]),
    .library(name: "RenderKitTable", targets: ["RenderKitTable"]),
    .library(name: "RenderKitText", targets: ["RenderKitText"]),
    .library(name: "RenderKitDiagnostics", targets: ["RenderKitDiagnostics"]),
    .library(name: "RenderKitMetal", targets: ["RenderKitMetal"]),
  ],
  targets: [
    .target(name: "RenderKitList"),
    .testTarget(name: "RenderKitListTests", dependencies: ["RenderKitList"]),
    .target(name: "RenderKitScroll", dependencies: ["RenderKitDiagnostics", "RenderKitList", "RenderKitMetal", "RenderKitText"]),
    .testTarget(
      name: "RenderKitScrollTests",
      dependencies: ["RenderKitList", "RenderKitMetal", "RenderKitScroll", "RenderKitText"]),
    .target(name: "RenderKitTable", dependencies: ["RenderKitText", "RenderKitMetal"]),
    .testTarget(name: "RenderKitTableTests", dependencies: ["RenderKitTable"]),
    .target(name: "RenderKitText"),
    .target(name: "RenderKitDiagnostics"),
    .target(name: "RenderKitMetal", dependencies: ["RenderKitDiagnostics", "RenderKitText"]),
    .testTarget(name: "RenderKitTests", dependencies: ["RenderKitDiagnostics", "RenderKitText", "RenderKitMetal"]),
  ])
