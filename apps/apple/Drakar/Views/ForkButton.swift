import SwiftUI

/// What the composer's Fork button needs of the window.
struct ForkControl {
  /// Why the session can't be forked now (`Project.forkRefusal`); nil when it can.
  let refusal: String?
  let fork: () -> Void
}

/// Fork, on the composer's toolbar after Review, as Session > Fork Session (⇧⌘D): continues
/// a copy of the session under a new id, leaving the original as it is. Disabled until the
/// first turn ends and while one runs, its tooltip saying which.
struct ForkButton: View {
  let control: ForkControl

  var body: some View {
    Button("Fork", systemImage: "arrow.triangle.branch", action: control.fork)
      .labelStyle(.iconOnly)
      .buttonStyle(PillButtonStyle(horizontalPadding: 4))
      .disabled(control.refusal != nil)
      .help(
        control.refusal
          ?? String(
            localized: "Fork: continue a copy under a new id, leaving the original as it is (⇧⌘D)")
      )
      .accessibilityIdentifier("composer.fork")
  }
}
