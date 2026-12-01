import SwiftUI

/// Session › Next Session Needing You in the toolbar: how many sessions besides the shown one
/// want the person, in any project window, and a click to go to the next. Greyed out when
/// nothing does, unread included.
struct NextNeedingYouToolbarItem: View {
  let project: Project

  var body: some View {
    let (next, waiting) = project.attentionInAnyProject()
    Button {
      next?.show()
    } label: {
      HStack(spacing: 3) {
        Image(systemName: "arrow.down.circle")
        if waiting > 0 {
          Text(waiting, format: .number)
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .background(Capsule().fill(Theme.accent))
        }
      }
      .fixedSize()
    }
    .disabled(next == nil)
    .help(Self.help(waiting: waiting))
    .accessibilityLabel("Next Session Needing You")
    .accessibilityValue(waiting == 0 ? "" : Self.help(waiting: waiting))
    .accessibilityIdentifier("window.nextNeedingYou")
  }

  static func help(waiting: Int) -> String {
    switch waiting {
    case 0: String(localized: "Next session needing you (⇧⌥⌘↓)")
    case 1: String(localized: "1 other session needs you, in any project (⇧⌥⌘↓)")
    default: String(localized: "\(waiting) other sessions need you, in any project (⇧⌥⌘↓)")
    }
  }
}
