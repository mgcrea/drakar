#if DEBUG
  import Foundation
  import Testing

  @testable import Drakar

  /// What a check puts in the seed folder is in the driven home once the copy starts.
  @Suite("Driven home")
  struct DrivenHomeTests {
    private func scratch() throws -> URL {
      let url = FileManager.default.temporaryDirectory
        .appending(path: "drakar-driven-home-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }

    @Test("the seed is laid over the home, a file over the fixture's of the same path")
    func overlay() throws {
      let root = try scratch()
      defer { try? FileManager.default.removeItem(at: root) }
      let seed = root.appending(path: "seed")
      let home = root.appending(path: "home")
      let files = FileManager.default
      try files.createDirectory(
        at: seed.appending(path: ".claude/projects/-p"), withIntermediateDirectories: true)
      try Data("seeded".utf8).write(to: seed.appending(path: ".claude/projects/-p/s.jsonl"))
      try Data("over".utf8).write(to: seed.appending(path: "kept.txt"))
      try files.createDirectory(
        at: home.appending(path: ".claude/projects/-q"), withIntermediateDirectories: true)
      try Data("fixture".utf8).write(to: home.appending(path: ".claude/projects/-q/f.jsonl"))
      try Data("fixture".utf8).write(to: home.appending(path: "kept.txt"))

      try DrivenHome.overlay(seed, onto: home)

      let read = { (path: String) in
        try String(contentsOf: home.appending(path: path), encoding: .utf8)
      }
      #expect(try read(".claude/projects/-p/s.jsonl") == "seeded")
      #expect(try read(".claude/projects/-q/f.jsonl") == "fixture")
      #expect(try read("kept.txt") == "over")
    }

    @Test("no seed folder leaves the home as the fixture wrote it")
    func noSeed() throws {
      let root = try scratch()
      defer { try? FileManager.default.removeItem(at: root) }
      let home = root.appending(path: "home")
      try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
      try DrivenHome.overlay(root.appending(path: "missing"), onto: home)
      #expect(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }
  }
#endif
