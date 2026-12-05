import DrakarRemote
import Foundation
import Testing

@testable import Drakar

/// Settings › iPhone's Notify section and each phone's row (phase 3 plan, Task 4).
@MainActor
@Suite("Settings › iPhone, notifications")
struct PhoneSettingsPaneTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test("Each push status reads as a sentence on the phone's row")
  func pushSentences() {
    #expect(PhoneSettingsPane.pushSentence(nil) == nil)
    let today = now.addingTimeInterval(-60)
    let time = today.formatted(date: .omitted, time: .shortened)
    #expect(
      PhoneSettingsPane.pushSentence(.init(status: .sent, date: today), now: now)
        == "Last notification at \(time).")
    let lastWeek = now.addingTimeInterval(-7 * 86_400)
    let sentence = PhoneSettingsPane.pushSentence(.init(status: .sent, date: lastWeek), now: now)
    #expect(sentence?.contains(lastWeek.formatted(date: .abbreviated, time: .omitted)) == true)
    #expect(
      PhoneSettingsPane.pushSentence(.init(status: .noToken, date: now))
        == "Notifications are off on this phone.")
    #expect(
      PhoneSettingsPane.pushSentence(.init(status: .unavailable, date: now))
        == "Drakar's relay sends notifications; this one doesn't.")
    #expect(PhoneSettingsPane.pushSentence(.init(status: .limited, date: now)) != nil)
    #expect(PhoneSettingsPane.pushSentence(.init(status: .refused, date: now)) != nil)
    #expect(PhoneSettingsPane.pushSentence(.init(status: .unknown("queued"), date: now)) == nil)
  }

  @Test("What the section writes is what the notifier reads, the delay kept to 1–15 minutes")
  func settingsRoundTrip() {
    let defaults = UserDefaults(suiteName: ScratchDefaults.name())!
    #expect(NotifySettings(defaults: defaults) == NotifySettings())
    // As `@AppStorage` stores them: the mode's raw value, the minutes as an integer.
    defaults.set(NotifySettings.Mode.always.rawValue, forKey: NotifySettings.modeKey)
    defaults.set(7, forKey: NotifySettings.delayKey)
    defaults.set(true, forKey: NotifySettings.offersKey)
    #expect(
      NotifySettings(defaults: defaults)
        == NotifySettings(mode: .always, delay: 7 * 60, offers: true))
    defaults.set(90, forKey: NotifySettings.delayKey)
    #expect(NotifySettings(defaults: defaults).delay == 15 * 60)
    defaults.set(0, forKey: NotifySettings.delayKey)
    #expect(NotifySettings(defaults: defaults).delay == 60)
    defaults.set("sometimes", forKey: NotifySettings.modeKey)
    #expect(NotifySettings(defaults: defaults).mode == .away)
  }

  @Test("The delay reads in minutes; the footer says what notifies and the relay's part")
  func sentences() {
    #expect(PhoneSettingsPane.delaySentence(minutes: 1).contains("1 minute "))
    #expect(PhoneSettingsPane.delaySentence(minutes: 5).contains("5 minutes"))
    #expect(PhoneSettingsPane.notifyFooter.contains("relay other than Drakar's"))
  }
}
