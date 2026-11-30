// swift-tools-version: 6.3
import PackageDescription

// What Drakar on the Mac and Drakar for iPhone say to each other through the relay
// (docs/superpowers/specs/2026-11-29-iphone-companion-design.md §2, §4): the messages, the
// frame the relay routes, the end to end channel, and pairing. No dependency beyond
// Foundation and CryptoKit, and no socket: each app owns its own, so that the Mac's stays in
// the one file the network audit allows.
let package = Package(
  name: "DrakarRemote",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .library(name: "DrakarRemote", targets: ["DrakarRemote"])
  ],
  targets: [
    .target(name: "DrakarRemote"),
    .testTarget(name: "DrakarRemoteTests", dependencies: ["DrakarRemote"]),
  ]
)
