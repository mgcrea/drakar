import SwiftUI

/// "5 minutes ago", kept true by a clock of its own.
///
/// An age written in a row's body is as old as the row's last redraw, and a row is redrawn only
/// when something it shows changed: an idle one would say "1 minute ago" for an hour.
struct AgeText: View {
  let date: Date
  /// The whole line, given the age: what goes before and after it.
  var line: (String) -> String = { $0 }

  var body: some View {
    TimelineView(.everyMinute) { _ in
      Text(line(date.formatted(.relative(presentation: .named))))
    }
  }
}
