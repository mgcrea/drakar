import SwiftUI

/// What the composer's Fork button needs of the window.
struct ForkControl {
  /// Why the session can't be forked now (`Project.forkRefusal`); nil when it can.
  let refusal: String?
  /// A turn runs: the fork copies the session as it was before it.
  var beforeTurn = false
  let fork: () -> Void
}

/// Fork, on the composer's toolbar after Review, as Session > Fork Session (⇧⌘D): continues
/// a copy of the session under a new id, leaving the original as it is. Disabled until the
/// first turn ends, its tooltip saying so; during a turn it copies the session as it was
/// before that turn, or waits for it to end where it can't (Codex).
struct ForkButton: View {
  let control: ForkControl

  var body: some View {
    Button("Fork", systemImage: "arrow.triangle.branch", action: control.fork)
      .labelStyle(.iconOnly)
      .buttonStyle(PillButtonStyle(horizontalPadding: 4))
      .disabled(control.refusal != nil)
      .help(control.refusal ?? help)
      .accessibilityIdentifier("composer.fork")
  }

  private var help: String {
    control.beforeTurn
      ? String(localized: "Fork: continue a copy of the session as it was before this turn (⇧⌘D)")
      : String(
        localized: "Fork: continue a copy under a new id, leaving the original as it is (⇧⌘D)")
  }
}
