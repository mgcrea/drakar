import DrakarKit
import Foundation

extension Array where Element == Transcript.Entry {
  /// The entries with their dates taken off. A replay dates a line by the host's log and the
  /// live session by its own clock, a moment apart: equal otherwise, they compare equal so.
  var undated: [Transcript.Entry] {
    map { entry in
      var entry = entry
      entry.at = nil
      return entry
    }
  }

  /// Every entry dated where `other`'s is and undated where it is, each date within `run`, the
  /// time the live session took, and none before the one above it. Not compared to the second:
  /// a prompt is dated when it is sent live and when it is written in the log, which a busy
  /// main actor sets seconds apart. A replay dating its entries itself would fall after `run`.
  func datesAgree(with other: [Transcript.Entry], during run: ClosedRange<Date>) -> Bool {
    let dates = compactMap(\.at)
    return
      count == other.count && dates == dates.sorted() && dates.allSatisfy(run.contains)
      && zip(self, other).allSatisfy { a, b in
        (a.at == nil) == (b.at == nil)
      }
  }
}
