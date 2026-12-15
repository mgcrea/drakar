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
    Button(action: control.fork) {
      Label {
        Text("Fork")
      } icon: {
        GitForkIcon()
          .stroke(lineWidth: 1.4)
          .frame(width: 14, height: 14)
      }
    }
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

nonisolated struct GitForkIcon: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for center in [CGPoint(x: 3, y: 2), CGPoint(x: 11, y: 2), CGPoint(x: 7, y: 12)] {
      path.addEllipse(in: CGRect(x: center.x - 1.4, y: center.y - 1.4, width: 2.8, height: 2.8))
    }
    path.move(to: CGPoint(x: 3, y: 3.4))
    path.addLine(to: CGPoint(x: 3, y: 5))
    path.addQuadCurve(to: CGPoint(x: 5, y: 7), control: CGPoint(x: 3, y: 7))
    path.addLine(to: CGPoint(x: 9, y: 7))
    path.addQuadCurve(to: CGPoint(x: 11, y: 5), control: CGPoint(x: 11, y: 7))
    path.addLine(to: CGPoint(x: 11, y: 3.4))
    path.move(to: CGPoint(x: 7, y: 7))
    path.addLine(to: CGPoint(x: 7, y: 10.6))
    return path.applying(CGAffineTransform(scaleX: rect.width / 14, y: rect.height / 14))
  }
}
