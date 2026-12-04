import Foundation

/// When a message was sent, worded for the transcript and its rail: the day above the first
/// message of each, and the time beside a turn, with its day when that is not today.
public enum MessageTime {
  /// "Today", "Yesterday", a weekday within the last week, otherwise the date, its year
  /// only when it is not this one.
  public static func day(
    _ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current
  ) -> String {
    if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
      ).day ?? .max
    if days == 1 { return String(localized: "Yesterday") }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    if (2..<7).contains(days) { return date.formatted(style.weekday(.wide)) }
    style = style.weekday(.wide).day().month(.wide)
    if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
    return date.formatted(style)
  }

  /// "14:32" today; "Yesterday 14:32", a weekday or a short date before it.
  public static func stamp(
    _ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current
  ) -> String {
    let time = date.formatted(
      Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        .hour().minute())
    if calendar.isDate(date, inSameDayAs: now) { return time }
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
      ).day ?? .max
    let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    let day: String =
      switch days {
      case 1: String(localized: "Yesterday")
      case 2..<7: date.formatted(style.weekday(.abbreviated))
      default:
        calendar.isDate(date, equalTo: now, toGranularity: .year)
          ? date.formatted(style.day().month(.abbreviated))
          : date.formatted(style.day().month(.abbreviated).year())
      }
    return "\(day) \(time)"
  }

  /// The clock under a prompt. With `launch` set, the same offset from 14:00 UTC, so a
  /// capture's golden does not follow the wall clock or the Mac's time zone. Nil uses the
  /// message's own time.
  public static func clock(_ date: Date, launch: Date? = nil) -> String {
    guard let launch else { return date.formatted(.dateTime.hour().minute()) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_US")
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let base = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14))!
    let shown = base.addingTimeInterval(date.timeIntervalSince(launch))
    return shown.formatted(
      Date.FormatStyle(locale: calendar.locale!, calendar: calendar, timeZone: calendar.timeZone)
        .hour().minute())
  }

  /// How long a turn took, rounded for a glance: "40 s", "6 min", "2 h 5 min". Nil under a
  /// second, which says nothing.
  public static func span(_ seconds: TimeInterval) -> String? {
    guard seconds >= 1 else { return nil }
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .short
    formatter.maximumUnitCount = 2
    formatter.allowedUnits =
      seconds < 60 ? [.second] : seconds < 3600 ? [.minute] : [.hour, .minute]
    return formatter.string(from: seconds)
  }
}
