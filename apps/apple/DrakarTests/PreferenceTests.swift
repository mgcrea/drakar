import DrakarKit
import Foundation
import SupportKit
import SwiftUI
import Testing

@testable import Drakar

/// A preference redraws the views that show it, and no other: with `@AppStorage` every write
/// to the defaults, the app's own state included, redrew every window.
@MainActor
@Suite("Preferences in views")
struct PreferenceTests {
  @MainActor private final class Counter {
    var bodies = 0
    func count() { bodies += 1 }
  }

  private struct Reader: View {
    @Preference var isOn: Bool
    let counter: Counter
    var body: some View {
      let _ = counter.count()
      Text(isOn ? "on" : "off")
    }
  }

  private let suite = "drakar-preference-\(UUID().uuidString)"
  private let store: UserDefaults

  init() throws { store = try #require(UserDefaults(suiteName: suite)) }

  private func settle(_ view: NSView) async {
    for _ in 0..<5 {
      await Task.yield()
      view.layoutSubtreeIfNeeded()
    }
  }

  @Test("a view runs again for its own key's change alone")
  func ownKeyOnly() async throws {
    defer { store.removePersistentDomain(forName: suite) }
    let counter = Counter()
    let view = NSHostingView(
      rootView: Reader(
        isOn: Preference(wrappedValue: false, "drakar.test.isOn", store: store), counter: counter))
    view.frame = NSRect(x: 0, y: 0, width: 100, height: 40)
    view.layoutSubtreeIfNeeded()
    await settle(view)
    let opened = counter.bodies
    for step in 0..<5 {
      store.set(step, forKey: "drakar.test.other")
      await settle(view)
    }
    #expect(counter.bodies == opened)
    store.set(true, forKey: "drakar.test.isOn")
    await settle(view)
    #expect(counter.bodies == opened + 1)
    // The same value again is no change.
    store.set(true, forKey: "drakar.test.isOn")
    await settle(view)
    #expect(counter.bodies == opened + 1)
  }

  @Test("reads and writes as the defaults do")
  func values() {
    defer { store.removePersistentDomain(forName: suite) }
    let size = Preference(wrappedValue: 12.0, "drakar.test.size", store: store)
    #expect(size.wrappedValue == 12)
    size.projectedValue.wrappedValue = 14
    #expect(size.wrappedValue == 14 && store.double(forKey: "drakar.test.size") == 14)
    store.removeObject(forKey: "drakar.test.size")
    #expect(size.wrappedValue == 12)

    let data = Preference<Data?>("drakar.test.data", store: store)
    #expect(data.wrappedValue == nil)
    data.wrappedValue = Data([1])
    #expect(store.data(forKey: "drakar.test.data") == Data([1]))
    data.wrappedValue = nil
    #expect(store.object(forKey: "drakar.test.data") == nil)

    let scope = Preference(wrappedValue: EditorScope.openFolders, "drakar.test.scope", store: store)
    store.set("home", forKey: "drakar.test.scope")
    #expect(scope.wrappedValue == .home)
    store.set("nonsense", forKey: "drakar.test.scope")
    #expect(scope.wrappedValue == .openFolders)

    // A launch argument is a string whatever the type.
    let flag = Preference(wrappedValue: false, "drakar.test.flag", store: store)
    store.set("YES", forKey: "drakar.test.flag")
    #expect(flag.wrappedValue)
  }

  @Test("a write away from the main thread is heard")
  func otherThread() async throws {
    defer { store.removePersistentDomain(forName: suite) }
    let count = Preference(wrappedValue: 0, "drakar.test.count", store: store)
    #expect(count.wrappedValue == 0)
    let suite = suite
    await Task.detached { UserDefaults(suiteName: suite)?.set(3, forKey: "drakar.test.count") }
      .value
    for _ in 0..<40 where count.wrappedValue != 3 { try await Task.sleep(for: .milliseconds(25)) }
    #expect(count.wrappedValue == 3)
  }

  @Test("a test's scratch store is made once")
  func scratchStoreIsKept() {
    defer { store.removePersistentDomain(forName: suite) }
    ClaudeChoice.$testSuite.withValue(suite) {
      #expect(ClaudeChoice.defaults === ClaudeChoice.defaults)
      #expect(ClaudeChoice.defaults !== SupportDefaults.store)
    }
    #expect(ClaudeChoice.defaults === SupportDefaults.store)
  }

  @Test("no view uses @AppStorage")
  func noAppStorage() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Drakar", directoryHint: .isDirectory).path(percentEncoded: false)
    let walk = try #require(FileManager.default.enumerator(atPath: root))
    var found: [String] = []
    for case let path as String in walk where path.hasSuffix(".swift") {
      let text = try String(contentsOfFile: root + path, encoding: .utf8)
      for (index, line) in text.components(separatedBy: "\n").enumerated() {
        let code = line.trimmingCharacters(in: .whitespaces)
        guard !code.hasPrefix("//"), code.contains(#/@AppStorage\b|\bAppStorage\(/#) else {
          continue
        }
        found.append("\(path):\(index + 1)")
      }
    }
    #expect(found.isEmpty, "Use @Preference, which follows its own key alone: \(found)")
  }
}

/// A field of a session's status tells its own readers and no others.
@MainActor
@Suite("A session's status by field")
struct SessionStatusTests {
  private func isTold(_ read: () -> Void, by change: () -> Void) -> Bool {
    let told = ObservedFlag()
    withObservationTracking(read, onChange: { told.value = true })
    change()
    return told.value
  }

  @Test func aTokenCountIsNoNewsToWhoReadsTheID() {
    let status = SessionStatus()
    var next = status.unobserved
    next.session = SessionInfo(sessionID: "s1")
    let told = isTold({ _ = status.session?.sessionID }, by: { _ = status.take(next) })
    #expect(told)
    next.contextUsage = TokenUsage(input: 10, cacheCreation: 0, cacheRead: 0, output: 0)
    next.costUSD = 1
    next.editCount = 3
    #expect(!isTold({ _ = status.session?.sessionID }, by: { _ = status.take(next) }))
    next.contextUsage = TokenUsage(input: 20, cacheCreation: 0, cacheRead: 0, output: 0)
    #expect(isTold({ _ = status.contextUsage }, by: { _ = status.take(next) }))
    #expect(!status.take(next))
  }

  @Test func whatIsWorkedOutFromFieldsFollowsThem() {
    let status = SessionStatus()
    var next = status.unobserved
    next.isRunning = true
    #expect(isTold({ _ = status.isWorking }, by: { _ = status.take(next) }))
    #expect(status.isWorking)
    next.editCount = 1
    #expect(!isTold({ _ = status.isWorking }, by: { _ = status.take(next) }))
  }
}

private final class ObservedFlag: @unchecked Sendable {
  var value = false
}
