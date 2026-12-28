import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("What macOS restores at a launch")
struct LaunchRestorationTests {
  /// Nothing restored: AppKit has said so before the first window asks, which waits for
  /// nothing.
  @Test func nothingRestoredHoldsNothingBack() async {
    let restoration = LaunchRestoration(finishLimit: .seconds(30), routeLimit: .seconds(30))
    restoration.finish(restoring: 0)
    let start = ContinuousClock.now
    #expect(await restoration.finished() == 0)
    await restoration.settled()
    #expect(ContinuousClock.now - start < .seconds(5))
  }

  /// A window asking while macOS restores waits for the count, the first one standing.
  @Test func aWindowAskingEarlyWaitsForTheCount() async {
    let restoration = LaunchRestoration(finishLimit: .seconds(30))
    let asked = Task { await restoration.finished() }
    await Task.yield()
    #expect(restoration.restored == nil)
    restoration.finish(restoring: 6)
    restoration.finish(restoring: 9)
    #expect(await asked.value == 6)
  }

  /// A window gone while macOS restores says nothing of the launch: the count is still
  /// AppKit's to give.
  @Test func aWindowGoneMeanwhileRecordsNoCount() async {
    let restoration = LaunchRestoration(finishLimit: .seconds(30))
    let asked = Task { await restoration.finished() }
    asked.cancel()
    #expect(await asked.value == nil)
    #expect(restoration.restored == nil)
    restoration.finish(restoring: 6)
    #expect(await restoration.finished() == 6)
  }

  /// The restored windows' routes come after the notification: settled once all have one, a
  /// window that says so twice counted once.
  @Test func settledOnceEveryRestoredWindowHasItsRoute() async {
    let restoration = LaunchRestoration(routeLimit: .seconds(30))
    restoration.finish(restoring: 2)
    let first = UUID()
    restoration.gotRoute(first)
    restoration.gotRoute(first)
    var isSettled = false
    let settling = Task {
      await restoration.settled()
      isSettled = true
    }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(!isSettled)
    restoration.gotRoute(UUID())
    await settling.value
    #expect(isSettled)
  }

  /// A window restored on Home without a route, or one that never finishes: the launch goes on.
  @Test func theWaitsAreBounded() async {
    let restoration = LaunchRestoration(
      finishLimit: .milliseconds(50), routeLimit: .milliseconds(50))
    #expect(await restoration.finished() == 0)
    let missing = LaunchRestoration(routeLimit: .milliseconds(50))
    missing.finish(restoring: 3)
    await missing.settled()
  }

  /// As SwiftUI names them (macOS 27.3); Settings is restored too and is none of them.
  @Test func onlyDrakarsOwnWindowsCount() {
    #expect(
      LaunchRestoration.isDrakarWindow(
        "SwiftUI.WindowGroup<SwiftUI.PresentedWindowContent<Drakar.WindowRoute, "
          + "SwiftUI.ModifiedContent<Drakar.ContentView>>>-1-AppWindow-1"))
    #expect(!LaunchRestoration.isDrakarWindow("com_apple_SwiftUI_Settings_window"))
    #expect(!LaunchRestoration.isDrakarWindow(nil))
  }
}
