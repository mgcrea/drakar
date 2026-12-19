import DrakarKit
import Foundation
import Testing

/// The app's side as the controller sees it: drafts by session, the card and the prompt
/// still shown, what was filled, denied and sent.
@MainActor
private final class FakeSink: DictationSink {
  var drafts: [UUID: String] = [:]
  var carets: [UUID: Int] = [:]
  /// The card or prompt each session shows now, by its request or call id.
  var shown: [UUID: String] = [:]
  var filled: [(DictationTarget, String)] = []
  var denied: [DictationTarget] = []
  var submitted: [UUID] = []
  /// The final placements, as (placed, original), one Undo each.
  var placements: [(String, String)] = []

  func isAlive(_ target: DictationTarget) -> Bool {
    guard drafts[target.session] != nil else { return false }
    switch target.destination {
    case .composer: return true
    case .question(let requestID, let callID): return shown[target.session] == (requestID ?? callID)
    case .permission(let requestID): return shown[target.session] == requestID
    }
  }

  func draft(of session: UUID) -> String? { drafts[session] }

  func setDraft(_ text: String, caret: Int, of session: UUID) {
    drafts[session] = text
    carets[session] = caret
  }

  func submit(_ session: UUID) { submitted.append(session) }

  func fillCard(_ target: DictationTarget, words: String) -> Bool {
    guard isAlive(target) else { return false }
    filled.append((target, words))
    return true
  }

  func deny(_ target: DictationTarget) -> Bool {
    guard isAlive(target) else { return false }
    denied.append(target)
    return true
  }

  func didPlace(_ placed: String, replacing original: String, of session: UUID) {
    placements.append((placed, original))
  }
}

@MainActor
@Suite("Dictation: one at a time, bound to its target, the microphone's lifetime")
struct DictationControllerTests {
  private let session = UUID()
  private let provider: FakeVoiceEngineProvider
  private let sink = FakeSink()
  private let controller: DictationController

  init() {
    provider = FakeVoiceEngineProvider(
      parakeet: .installed,
      script: FakeDictationScript(partials: [], final: nil, pausesAfterSpeech: false))
    controller = DictationController(
      provider: provider, menuLimit: .milliseconds(300), watchInterval: .milliseconds(20))
    controller.sink = sink
    sink.drafts[session] = "Fix the bug"
  }

  private var handle: FakeDictationHandle { provider.handles.last! }

  private func composer(caret: Int? = nil) -> DictationTarget {
    DictationTarget(session: session, destination: .composer(caret: caret))
  }

  /// Waits for `condition`, up to a second.
  private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
  }

  @Test func liveWordsAreTheDraftAndReleasePlacesTheFinalOnes() async {
    provider.script.final = "all of"
    #expect(await controller.start(composer(caret: 3), origin: .pushToTalk))
    #expect(controller.phase == .listening)
    handle.hear("all")
    await eventually { sink.drafts[session] == "Fix all the bug" }
    #expect(sink.drafts[session] == "Fix all the bug")
    handle.hear("all of")
    await eventually { sink.drafts[session] == "Fix all of the bug" }
    await controller.finish()
    #expect(sink.drafts[session] == "Fix all of the bug")
    #expect(sink.carets[session] == 10)
    #expect(controller.lastEnd == .placed)
    #expect(controller.phase == .idle)
    #expect(sink.submitted.isEmpty)
    // One change for Undo: from the draft as it was to the placed words.
    #expect(sink.placements.map(\.0) == ["Fix all of the bug"])
    #expect(sink.placements.map(\.1) == ["Fix the bug"])
  }

  @Test func wordsReplaceTheSelection() async {
    provider.script.final = "this"
    await controller.start(
      DictationTarget(session: session, destination: .composer(caret: 4, selected: 3)),
      origin: .pushToTalk)
    await controller.finish()
    #expect(sink.drafts[session] == "Fix this bug")
    #expect(sink.carets[session] == 8)
  }

  @Test func theMicrophoneStopsBeforeTheFinalRecognition() async {
    provider.script.final = "done"
    await controller.start(composer(), origin: .pushToTalk)
    await controller.finish()
    let ending = provider.events.filter { $0 == .captureStopped || $0 == .finished }
    #expect(ending == [.captureStopped, .finished])
  }

  @Test func escapePutsTheDraftBackAndStopsTheMicrophone() async {
    await controller.start(composer(caret: 3), origin: .pushToTalk)
    handle.hear("all")
    await eventually { sink.drafts[session] == "Fix all the bug" }
    controller.cancel(.escape)
    await controller.settle()
    #expect(sink.drafts[session] == "Fix the bug")
    #expect(handle.isCaptureStopped)
    #expect(provider.events.last == .cancelled)
    #expect(controller.lastEnd == .cancelled(.escape))
  }

  @Test func returnHeldSendsOnRelease() async {
    provider.script.final = "ship it"
    sink.drafts[session] = ""
    await controller.start(composer(), origin: .pushToTalk)
    controller.markSendOnRelease()
    controller.release()
    await eventually { controller.phase == .idle }
    #expect(sink.drafts[session] == "ship it")
    #expect(sink.submitted == [session])
  }

  @Test func nothingHeardLeavesTheDraftAndSendsNothing() async {
    provider.script.final = "   "
    await controller.start(composer(), origin: .pushToTalk)
    controller.markSendOnRelease()
    await controller.finish(send: true)
    #expect(sink.drafts[session] == "Fix the bug")
    #expect(sink.submitted.isEmpty)
    #expect(controller.lastEnd == .nothingHeard)
  }

  @Test func typingUnderTheLiveWordsDropsTheDictationKeepingWhatWasTyped() async {
    await controller.start(composer(caret: 3), origin: .pushToTalk)
    sink.drafts[session] = "Fix the bug!"
    handle.hear("all")
    await eventually { controller.phase == .idle }
    #expect(controller.lastEnd == .cancelled(.draftEdited))
    #expect(sink.drafts[session] == "Fix the bug!")
  }

  @Test func aStartCancelledWhileTheMicrophoneOpensStartsNothing() async {
    provider.startDelay = .milliseconds(100)
    let starting = Task { await controller.start(composer(), origin: .pushToTalk) }
    await eventually { controller.phase == .starting }
    controller.cancel(.appResignedActive)
    #expect(provider.events.contains(.pendingStartCancelled))
    #expect(await starting.value == false)
    await controller.settle()
    #expect(controller.phase == .idle)
    #expect(handle.isCaptureStopped)
    #expect(handle.isEnded)
    #expect(controller.lastEnd == .cancelled(.appResignedActive))
  }

  @Test func aFinishBeforeTheMicrophoneOpenedOpensNothing() async {
    provider.startDelay = .milliseconds(50)
    provider.script.final = "quick"
    sink.drafts[session] = ""
    let starting = Task { await controller.start(composer(), origin: .pushToTalk) }
    await eventually { controller.phase == .starting }
    await controller.finish()
    #expect(controller.phase == .idle)
    #expect(controller.lastEnd == .nothingHeard)
    #expect(provider.events.contains(.pendingStartCancelled))
    #expect(await starting.value == false)
    await controller.settle()
    #expect(provider.handles.allSatisfy { $0.isCaptureStopped && $0.isEnded })
    #expect(sink.drafts[session] == "")
  }

  // MARK: - A start ended while Parakeet loads

  @Test func aCancelledParakeetStartThatFailsOpensNoAppleMicrophone() async {
    provider.holdsNextParakeetStart = true
    let starting = Task { await controller.start(composer(), origin: .pushToTalk) }
    await eventually { provider.isHoldingStart }
    #expect(controller.engine == .parakeet)
    controller.cancel(.escape)
    provider.releaseHeldStart(failing: true)
    #expect(await starting.value == false)
    await controller.settle()
    #expect(!provider.events.contains { if case .started = $0 { true } else { false } })
    #expect(provider.handles.isEmpty)
    #expect(controller.phase == .idle)
    #expect(controller.lastEnd == .cancelled(.escape))
    #expect(controller.lastError == nil)
  }

  @Test func aKeyUpWhileParakeetLoadsOpensNoAppleMicrophone() async {
    provider.holdsNextParakeetStart = true
    let starting = Task { await controller.start(composer(), origin: .pushToTalk) }
    await eventually { provider.isHoldingStart }
    controller.release()
    #expect(controller.phase == .idle)
    provider.releaseHeldStart(failing: true)
    #expect(await starting.value == false)
    await controller.settle()
    #expect(!provider.events.contains { if case .started = $0 { true } else { false } })
    #expect(provider.handles.isEmpty)
    #expect(controller.lastEnd == .nothingHeard)
  }

  @Test func aStaleParakeetStartLeavesTheNewerDictationAlone() async {
    provider.holdsNextParakeetStart = true
    let stale = Task { await controller.start(composer(), origin: .pushToTalk) }
    await eventually { provider.isHoldingStart }
    controller.cancel(.escape)
    // A newer dictation, started while the first one's Parakeet still loads.
    #expect(await controller.start(composer(), origin: .pushToTalk))
    #expect(controller.phase == .listening)
    provider.releaseHeldStart(failing: true)
    #expect(await stale.value == false)
    #expect(controller.phase == .listening)
    #expect(controller.engine == .parakeet)
    #expect(provider.events.filter { if case .started = $0 { true } else { false } }.count == 1)
    #expect(provider.handles.count == 1)
    #expect(!handle.isCaptureStopped)
  }

  // MARK: - Begun from a key: starting at once

  @Test func aBegunDictationIsStartingBeforeBeginReturns() async {
    let opening = controller.begin(composer(), origin: .pushToTalk)
    #expect(opening != nil)
    #expect(controller.phase == .starting)
    #expect(controller.target == composer())
    #expect(await opening?.value == true)
    #expect(controller.phase == .listening)
  }

  @Test func aKeyUpBeforeTheOpeningRunsOpensNothing() async {
    provider.script.final = "quick"
    sink.drafts[session] = ""
    let opening = controller.begin(composer(), origin: .pushToTalk)
    // The key-up arrives before the task opening the microphone has run at all.
    controller.release()
    #expect(controller.phase == .idle)
    #expect(await opening?.value == false)
    await controller.settle()
    #expect(provider.handles.allSatisfy { $0.isCaptureStopped })
    #expect(sink.drafts[session] == "")
    #expect(controller.lastEnd == .nothingHeard)
  }

  @Test func aKeyUpsFinishLeavesTheNextDictationAlone() async {
    await controller.start(composer(), origin: .pushToTalk)
    let first = handle
    // The key-up's finish is queued; the dictation is cancelled and another begun before it runs.
    controller.release()
    controller.cancel(.escape)
    #expect(await controller.start(composer(), origin: .pushToTalk))
    try? await Task.sleep(for: .milliseconds(50))
    #expect(first !== handle)
    #expect(controller.phase == .listening)
    #expect(!handle.isCaptureStopped)
  }

  @Test func aCancelBeforeTheOpeningRunsOpensNothing() async {
    let opening = controller.begin(composer(), origin: .pushToTalk)
    controller.cancel(.appResignedActive)
    #expect(await opening?.value == false)
    await controller.settle()
    #expect(provider.handles.allSatisfy { $0.isCaptureStopped })
    #expect(controller.phase == .idle)
    #expect(controller.lastEnd == .cancelled(.appResignedActive))
  }

  @Test func theEndIsToldHoweverItEnds() async {
    var ends: [DictationEnd] = []
    controller.onEnd = { ends.append($0) }
    await controller.start(composer(), origin: .pushToTalk)
    controller.cancel(.voiceTurnedOff)
    #expect(ends == [.cancelled(.voiceTurnedOff)])
  }

  @Test func microphonesClosedInTheBackgroundAreNotKept() async {
    for _ in 0..<3 {
      await controller.start(composer(), origin: .pushToTalk)
      controller.cancel(.escape)
    }
    await eventually { controller.closingInBackground == 0 }
    #expect(controller.closingInBackground == 0)
    #expect(provider.handles.allSatisfy { $0.isEnded })
  }

  @Test func oneDictationAtATime() async {
    #expect(await controller.start(composer(), origin: .pushToTalk))
    #expect(await controller.start(composer(), origin: .menu) == false)
    #expect(controller.origin == .pushToTalk)
  }

  @Test func theTargetGoingAwayCancels() async {
    await controller.start(composer(caret: 0), origin: .pushToTalk)
    sink.drafts[session] = nil
    await eventually { controller.phase == .idle }
    await controller.settle()
    #expect(controller.lastEnd == .cancelled(.targetGone))
    #expect(handle.isCaptureStopped)
  }

  @Test func voiceOffOrUnavailableStartsNothing() async {
    controller.preferences = { VoicePreferences(isEnabled: false) }
    #expect(await controller.start(composer(), origin: .pushToTalk) == false)
    controller.preferences = { VoicePreferences() }
    provider.availability = .unavailable(reason: "This build has no microphone entitlement.")
    #expect(await controller.start(composer(), origin: .pushToTalk) == false)
    #expect(controller.lastError == "This build has no microphone entitlement.")
    #expect(provider.handles.isEmpty)
  }

  // MARK: - Engines

  @Test func parakeetWhenInstalledWithoutHints() async {
    await controller.start(
      composer(), origin: .pushToTalk,
      context: DictationContext(hints: ["code review"], knownCommands: ["code-review"]))
    #expect(controller.engine == .parakeet)
    #expect(provider.events.contains(.started(.parakeet, hints: [])))
  }

  @Test func appleWhenPreferredOrParakeetMissing() async {
    controller.preferences = { VoicePreferences(prefersApple: true) }
    await controller.start(
      composer(), origin: .pushToTalk, context: DictationContext(hints: ["code review"]))
    #expect(controller.engine == .apple)
    #expect(provider.events.contains(.started(.apple, hints: ["code review"])))
    controller.cancel(.escape)

    controller.preferences = { VoicePreferences() }
    provider.parakeet = .notInstalled
    await controller.start(composer(), origin: .pushToTalk)
    #expect(controller.engine == .apple)
  }

  @Test func parakeetFailingToLoadFallsBackToAppleForThatDictation() async {
    provider.parakeetFailsToLoad = true
    #expect(await controller.start(composer(), origin: .pushToTalk))
    #expect(controller.engine == .apple)
    #expect(controller.lastError == nil)
  }

  @Test func noRecognizerSaysWhy() async {
    provider.parakeet = .notInstalled
    provider.apple = AppleSpeechState(languages: [], unavailableReason: "No language")
    #expect(await controller.start(composer(), origin: .pushToTalk) == false)
    #expect(controller.lastError == DictationController.noEngineMessage)
  }

  @Test func refreshesTheModelsBeforeEachDictation() async {
    await controller.start(composer(), origin: .pushToTalk)
    #expect(provider.events.first == .refreshed)
  }

  @Test func spokenCommandsAreWrittenAsCommands() async {
    provider.script.final = "slash code review the parser"
    sink.drafts[session] = ""
    await controller.start(
      composer(), origin: .pushToTalk, context: DictationContext(knownCommands: ["code-review"]))
    await controller.finish()
    #expect(sink.drafts[session] == "/code-review the parser")
  }

  // MARK: - Menu

  @Test func aMenuDictationEndsAtAPause() async {
    provider.script.final = "go on"
    sink.drafts[session] = ""
    await controller.start(composer(), origin: .menu)
    handle.hear("go on")
    await eventually { controller.heard == "go on" }
    handle.pause()
    await eventually { controller.phase == .idle }
    #expect(sink.drafts[session] == "go on")
  }

  @Test func aPauseBeforeTheFirstPartialStillEndsIt() async {
    // The kit hears the pause before the recognizer's next pass has turned the words into a
    // partial; it yields that pause once, so waiting for a second one would run to the limit.
    provider.script.final = "go on"
    sink.drafts[session] = ""
    await controller.start(composer(), origin: .menu)
    handle.pause()
    await eventually { controller.phase == .idle }
    #expect(controller.lastEnd == .placed)
    #expect(sink.drafts[session] == "go on")
  }

  @Test func aPauseOverNothingSaidEndsWithNothingHeard() async {
    provider.script.final = ""
    await controller.start(composer(), origin: .menu)
    handle.pause()
    await eventually { controller.phase == .idle }
    #expect(controller.lastEnd == .nothingHeard)
    #expect(sink.drafts[session] == "Fix the bug")
  }

  @Test func aMenuDictationEndsAtItsLimit() async {
    provider.script.final = "long"
    sink.drafts[session] = ""
    await controller.start(composer(), origin: .menu)
    await eventually { controller.phase == .idle }
    #expect(controller.lastEnd == .placed)
    #expect(sink.drafts[session] == "long")
  }

  @Test func theMenuItemAgainStopsIt() async {
    provider.script.final = "stop here"
    sink.drafts[session] = ""
    await controller.start(composer(), origin: .menu)
    controller.release()  // a key release is no menu stop
    #expect(controller.phase == .listening)
    controller.stopFromMenu()
    await eventually { controller.phase == .idle }
    #expect(sink.drafts[session] == "stop here")
  }

  @Test func pushToTalkHasNoTimeLimit() async {
    await controller.start(composer(), origin: .pushToTalk)
    try? await Task.sleep(for: .milliseconds(400))
    #expect(controller.phase == .listening)
  }

  // MARK: - Cards and prompts

  @Test func aCardIsFilledNeverSent() async {
    sink.shown[session] = "req-1"
    let card = DictationTarget(
      session: session, destination: .question(requestID: "req-1", callID: "call-1"))
    provider.script.final = "option two"
    await controller.start(card, origin: .pushToTalk)
    controller.markSendOnRelease()  // only a composer sends
    await controller.finish(send: true)
    #expect(sink.filled.map(\.1) == ["option two"])
    #expect(sink.submitted.isEmpty)
    #expect(sink.drafts[session] == "Fix the bug")
  }

  @Test func wordsForACardAnsweredOrReplacedSinceAreDropped() async {
    sink.shown[session] = "req-1"
    let card = DictationTarget(
      session: session, destination: .question(requestID: "req-1", callID: "call-1"))
    provider.script.final = "option two"
    await controller.start(card, origin: .pushToTalk)
    sink.shown[session] = "req-2"
    await controller.finish()
    #expect(sink.filled.isEmpty)
    #expect(controller.lastEnd == .cancelled(.targetGone) || controller.lastEnd == .dropped)
  }

  @Test func anEarlierQuestionIsBoundByItsCall() async {
    sink.shown[session] = "call-9"
    let card = DictationTarget(
      session: session, destination: .question(requestID: nil, callID: "call-9"))
    provider.script.final = "the first one"
    await controller.start(card, origin: .pushToTalk)
    await controller.finish()
    #expect(sink.filled.map(\.1) == ["the first one"])
  }

  @Test func aPromptIsDeniedOnDeny() async {
    sink.shown[session] = "perm-1"
    let prompt = DictationTarget(session: session, destination: .permission(requestID: "perm-1"))
    provider.script.final = "Deny."
    await controller.start(prompt, origin: .pushToTalk)
    await controller.finish()
    #expect(sink.denied == [prompt])
    #expect(controller.lastEnd == .placed)
  }

  @Test func anythingButDenyLeavesThePrompt() async {
    sink.shown[session] = "perm-1"
    let prompt = DictationTarget(session: session, destination: .permission(requestID: "perm-1"))
    for words in ["allow", "yes go ahead", "always allow", "cancel", "stop", "no"] {
      provider.script.final = words
      await controller.start(prompt, origin: .pushToTalk)
      await controller.finish()
      #expect(controller.lastEnd == .dropped)
    }
    #expect(sink.denied.isEmpty)
  }

  @Test func aDenyIsTheWordsAsHeardNotRewritten() async {
    sink.shown[session] = "perm-1"
    let prompt = DictationTarget(session: session, destination: .permission(requestID: "perm-1"))
    // A filler dropped or "slash deny" read as /deny must not make a denial.
    for words in ["slash deny", "um, deny", "uh deny"] {
      provider.script.final = words
      await controller.start(prompt, origin: .pushToTalk)
      await controller.finish()
      #expect(controller.lastEnd == .dropped)
    }
    #expect(sink.denied.isEmpty)
  }

  @Test func aDenyForAPromptReplacedSinceIsDropped() async {
    sink.shown[session] = "perm-1"
    let prompt = DictationTarget(session: session, destination: .permission(requestID: "perm-1"))
    provider.script.final = "deny"
    await controller.start(prompt, origin: .pushToTalk)
    sink.shown[session] = "perm-2"
    await controller.finish()
    #expect(sink.denied.isEmpty)
  }
}
