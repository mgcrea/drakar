import Foundation

/// What a reply to the shown session does next, kept with the window (Session › After
/// Replying, and the sidebar's sort menu): stay on it, or show the next session that wants
/// the person, of this window's or of any project window's.
enum AfterReply: String, CaseIterable, Identifiable {
  case stays
  case nextInWindow
  case nextInAnyProject

  var id: Self { self }

  var label: String {
    switch self {
    case .stays: String(localized: "Stay on the Session")
    case .nextInWindow: String(localized: "Next in This Window")
    case .nextInAnyProject: String(localized: "Next in Any Project")
    }
  }

  /// As `StoredProject` keeps it: off for a window stored before it.
  init(stored: StoredProject?) {
    self =
      switch (stored?.movesOnAfterReply, stored?.movesOnAfterReplyAcrossProjects) {
      case (true?, true?): .nextInAnyProject
      case (true?, _): .nextInWindow
      default: .stays
      }
  }
}
