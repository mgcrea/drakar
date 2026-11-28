import DrakarKit
import Foundation
import Testing

@Suite("Settings sync: what goes up to iCloud and what comes down")
struct SettingsSyncTests {
  private let a = "drakar.accentColor"
  private let b = "drakar.defaultAgent"

  // MARK: first pass

  /// The first Mac to switch on sends everything it has.
  @Test func firstMacSendsEverything() {
    let plan = SettingsSyncPlan(
      local: [a: .string("FF0000FF"), b: .string("codex")], cloud: [:], agreed: nil)
    #expect(plan.push == [a: .string("FF0000FF"), b: .string("codex")])
    #expect(plan.apply.isEmpty)
    #expect(plan.agreed == [a: .string("FF0000FF"), b: .string("codex")])
  }

  /// The second takes what is up there rather than overwriting it, and fills in the rest.
  @Test func secondMacTakesTheCloudsAndFillsTheRest() {
    let plan = SettingsSyncPlan(
      local: [a: .string("00FF00FF"), b: .string("claude")],
      cloud: [a: .string("FF0000FF")], agreed: nil)
    #expect(plan.apply == [a: .string("FF0000FF")])
    #expect(plan.push == [b: .string("claude")])
    #expect(plan.agreed == [a: .string("FF0000FF"), b: .string("claude")])
  }

  /// A first pass removes nothing, from either side.
  @Test func firstPassRemovesNothing() {
    let plan = SettingsSyncPlan(local: [a: .bool(true)], cloud: [b: .bool(false)], agreed: nil)
    #expect(plan.pushRemovals.isEmpty)
    #expect(plan.applyRemovals.isEmpty)
    #expect(plan.agreed == [a: .bool(true), b: .bool(false)])
  }

  // MARK: later passes

  @Test func nothingChangedDoesNothing() {
    let both: [String: PreferenceValue] = [a: .string("x"), b: .integer(3)]
    let plan = SettingsSyncPlan(local: both, cloud: both, agreed: both)
    #expect(plan.isEmpty)
    #expect(plan.agreed == both)
  }

  @Test func aChangeHereGoesUp() {
    let plan = SettingsSyncPlan(
      local: [a: .string("new")], cloud: [a: .string("old")], agreed: [a: .string("old")])
    #expect(plan.push == [a: .string("new")])
    #expect(plan.apply.isEmpty)
    #expect(plan.agreed == [a: .string("new")])
  }

  /// A setting put back to its default here forgets its key, and so does every other Mac.
  @Test func aRemovalHereGoesUp() {
    let plan = SettingsSyncPlan(local: [:], cloud: [a: .string("x")], agreed: [a: .string("x")])
    #expect(plan.pushRemovals == [a])
    #expect(plan.agreed.isEmpty)
  }

  @Test func aChangeElsewhereComesDown() {
    let plan = SettingsSyncPlan(
      local: [a: .string("old")], cloud: [a: .string("new")], agreed: [a: .string("old")])
    #expect(plan.apply == [a: .string("new")])
    #expect(plan.push.isEmpty)
    #expect(plan.appliedCount == 1)
  }

  @Test func aRemovalElsewhereComesDown() {
    let plan = SettingsSyncPlan(local: [a: .double(13)], cloud: [:], agreed: [a: .double(13)])
    #expect(plan.applyRemovals == [a])
    #expect(plan.agreed.isEmpty)
  }

  /// Both changed: this Mac's goes up. The store keeps one write, and the Mac whose write lost
  /// takes the winner on the pass after (`theLoserTakesTheWinner`).
  @Test func bothChangedThisMacsGoesUp() {
    let plan = SettingsSyncPlan(
      local: [a: .string("here")], cloud: [a: .string("there")], agreed: [a: .string("old")])
    #expect(plan.push == [a: .string("here")])
    #expect(plan.apply.isEmpty)
  }

  @Test func theLoserTakesTheWinner() {
    let plan = SettingsSyncPlan(
      local: [a: .string("here")], cloud: [a: .string("there")], agreed: [a: .string("here")])
    #expect(plan.apply == [a: .string("there")])
    #expect(plan.agreed == [a: .string("there")])
  }

  /// The same change made on both Macs sends nothing.
  @Test func theSameChangeOnBothSendsNothing() {
    let plan = SettingsSyncPlan(
      local: [a: .string("same")], cloud: [a: .string("same")], agreed: [a: .string("old")])
    #expect(plan.isEmpty)
    #expect(plan.agreed == [a: .string("same")])
  }

  /// What was applied is agreed, so the defaults write it causes sends nothing back.
  @Test func applyingNeverEchoes() {
    let first = SettingsSyncPlan(
      local: [a: .string("old")], cloud: [a: .string("new")], agreed: [a: .string("old")])
    let after = SettingsSyncPlan(
      local: [a: .string("new")], cloud: [a: .string("new")], agreed: first.agreed)
    #expect(after.isEmpty)
  }

  // MARK: values

  /// `true` and `1` both arrive as `NSNumber`; a Boolean has to come back a Boolean.
  @Test func booleansStayBooleans() {
    #expect(PreferenceValue(NSNumber(value: true)) == .bool(true))
    #expect(PreferenceValue(NSNumber(value: 1)) == .integer(1))
    #expect(PreferenceValue(NSNumber(value: 13.5)) == .double(13.5))
    #expect(PreferenceValue(true as Any) == .bool(true))
    #expect(PreferenceValue(Data([1, 2])) == .data(Data([1, 2])))
  }

  @Test func collectionsDoNotTravel() {
    #expect(PreferenceValue(["a"] as Any) == nil)
    #expect(PreferenceValue(["a": 1] as Any) == nil)
  }
}
