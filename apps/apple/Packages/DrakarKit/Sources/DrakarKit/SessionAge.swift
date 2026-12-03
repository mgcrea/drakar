import Foundation

/// How long ago a session began, in the two largest units that matter: `5d 3h`, `3h 12m`,
/// `12m`, or `<1m` for one just started.
public enum SessionAge {
  public static func compact(_ interval: TimeInterval) -> String {
    let minutes = max(0, Int(interval / 60))
    let (days, hours) = (minutes / 1440, minutes % 1440 / 60)
    if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
    if hours > 0 {
      let rest = minutes % 60
      return rest > 0 ? "\(hours)h \(rest)m" : "\(hours)h"
    }
    return minutes > 0 ? "\(minutes)m" : "<1m"
  }
}
