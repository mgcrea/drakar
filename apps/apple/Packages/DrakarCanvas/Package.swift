// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "DrakarCanvas",
  platforms: [.macOS(.v26)],
  products: [.library(name: "DrakarCanvas", targets: ["DrakarCanvas"])],
  dependencies: [.package(path: "../swift-render-kit")],
  targets: [
    .target(name: "DrakarCanvas", dependencies: [
      .product(name: "RenderKitText", package: "swift-render-kit"),
      .product(name: "RenderKitDiagnostics", package: "swift-render-kit"),
      .product(name: "RenderKitMetal", package: "swift-render-kit"),
    ]),
    .testTarget(name: "DrakarCanvasTests", dependencies: ["DrakarCanvas"]),
  ])
