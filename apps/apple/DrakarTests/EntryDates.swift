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

  /// Every entry dated as `other`'s is, to within `tolerance`, and undated where it is.
  func datesAgree(with other: [Transcript.Entry], within tolerance: TimeInterval = 1) -> Bool {
    count == other.count
      && zip(self, other).allSatisfy { a, b in
        switch (a.at, b.at) {
        case (nil, nil): true
        case (let x?, let y?): abs(x.timeIntervalSince(y)) <= tolerance
        default: false
        }
      }
  }
}
