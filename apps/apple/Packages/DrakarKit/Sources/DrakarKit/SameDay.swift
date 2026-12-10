import Foundation

/// Whether two dates fall on the same calendar day, asking the calendar once per day met
/// rather than once per pair. `Calendar.isDate(_:inSameDayAs:)` costs about a microsecond,
/// and the transcript's day dividers and rail asked it for every prompt on every update they
/// drew: 640 µs an update for 500 prompts.
struct SameDay: Sendable, Equatable {
  let calendar: Calendar
  /// The day of the last date asked about first.
  private var day: Range<Date>?

  init(calendar: Calendar = .current) {
    self.calendar = calendar
  }

  /// Whether `date` is on the same day as `earlier`. Fast when `earlier` is on the day the
  /// last call's was, as consecutive prompts' dates mostly are.
  mutating func check(_ date: Date, as earlier: Date) -> Bool {
    if let day, day.contains(earlier) { return day.contains(date) }
    guard let interval = calendar.dateInterval(of: .day, for: earlier) else {
      return calendar.isDate(earlier, inSameDayAs: date)
    }
    let range = interval.start..<interval.end
    day = range
    return range.contains(date)
  }
}
