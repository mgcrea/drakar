// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "AgentKit",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [.library(name: "AgentKit", targets: ["AgentKit"])],
  targets: [
    .target(name: "AgentKit"),
  ]
)
