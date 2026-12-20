import Foundation
import Testing

@testable import Drakar

@MainActor
@Suite("What a prompt's menu offers")
struct RewindOfferTests {
  /// A prompt with no message uuid (Codex history) has nothing to fork or rewind to.
  @Test func noUUIDNoFork() {
    let offer = RewindOffer.of(canFork: true, canRewindCode: true).at(nil)
    #expect(!offer.fork)
    #expect(!offer.rewindCode)
    #expect(!offer.offersAnything)
    // Whatever the session offers, during a turn too.
    #expect(
      RewindOffer.of(canFork: true, canRewindCode: true, takenDuringTurn: ["u-a"]).at(nil)
        == .nothing)
  }

  @Test func forkWithoutCode() {
    let offer = RewindOffer.of(canFork: true, canRewindCode: false).at("u-a")
    #expect(offer.fork)
    #expect(!offer.rewindCode)
    #expect(offer.offersAnything)
  }

  /// No driven process: neither "Rewind code to here" nor "Fork conversation and rewind code".
  @Test func codeNeedsTheProcess() {
    #expect(!RewindOffer.of(canFork: true, canRewindCode: false).at("u-a").rewindCode)
    #expect(!RewindOffer.of(canFork: false, canRewindCode: false).at("u-a").offersAnything)
  }

  @Test func bothWhenBoth() {
    let offer = RewindOffer.of(canFork: true, canRewindCode: true).at("u-a")
    #expect(offer.fork)
    #expect(offer.rewindCode)
    #expect(offer.forkEnabled && offer.rewindEnabled)
  }

  /// While a turn runs the items stay in the menu: the fork enabled on every prompt but one
  /// the turn took after it opened, the code rewinds disabled. Nothing is queued.
  @Test func aTurnDisablesTheRewindsAndForksFromSettledPrompts() {
    let offer = RewindOffer.of(canFork: true, canRewindCode: true, takenDuringTurn: ["u-b"])
    let earlier = offer.at("u-a")
    #expect(earlier.fork && earlier.rewindCode)
    #expect(earlier.forkEnabled)
    #expect(!earlier.rewindEnabled)
    let taken = offer.at("u-b")
    #expect(taken.fork)
    #expect(!taken.forkEnabled)
    #expect(!taken.rewindEnabled)
    // A turn that took none: every prompt forks, the rewinds still wait.
    let none = RewindOffer.of(canFork: true, canRewindCode: true, takenDuringTurn: []).at("u-a")
    #expect(none.forkEnabled && !none.rewindEnabled)
    // Resolved per prompt: two prompts alike compare equal, whatever the turn's set.
    #expect(earlier.takenDuringTurn == nil)
    #expect(
      RewindOffer.of(canFork: true, canRewindCode: true, takenDuringTurn: ["u-b", "u-c"])
        .at("u-a") == earlier)
  }

  /// Made afresh on each session view update, the action is equal for the same row: the
  /// prompts reading it don't redraw.
  @Test func theActionIsEqualPerRow() {
    // Not the temporary folder itself, whose many files a project would list.
    let project = Project(
      folder: FileManager.default.temporaryDirectory.appending(
        path: "drakar-rewind-\(UUID().uuidString)", directoryHint: .isDirectory))
    let a = project.newSession()
    let b = project.newSession()
    #expect(
      RewindMenuAction(item: a, project: project) == RewindMenuAction(item: a, project: project))
    #expect(
      RewindMenuAction(item: a, project: project) != RewindMenuAction(item: b, project: project))
  }
}
