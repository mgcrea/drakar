import AppKit
import SwiftUI

extension View {
  /// Tells `session` whether its composer is in sight: its tab is the window's shown one,
  /// and the window is not covered, minimised or hidden with the app. The agent guesses the
  /// next prompt only then (`AgentSession.setComposerOnScreen`).
  func composerOnScreen(of session: AgentSession, isSelected: Bool) -> some View {
    modifier(ComposerOnScreen(session: session, isSelected: isSelected))
  }
}

private struct ComposerOnScreen: ViewModifier {
  let session: AgentSession
  let isSelected: Bool

  @State private var window: ObjectIdentifier?
  @State private var isWindowVisible = false

  func body(content: Content) -> some View {
    content
      .background(
        WindowReader { found in
          // Not during the update that put the view in its window.
          Task { @MainActor in
            window = ObjectIdentifier(found)
            isWindowVisible = found.isInSight
          }
        }
      )
      .onReceive(
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
      ) { notification in
        guard let changed = notification.object as? NSWindow, ObjectIdentifier(changed) == window
        else { return }
        isWindowVisible = changed.isInSight
      }
      .onChange(of: isSelected && isWindowVisible, initial: true) { _, shown in
        session.setComposerOnScreen(shown)
      }
      // A tab let go of by the deck, or closed; and put back.
      .onDisappear { session.setComposerOnScreen(false) }
      .onAppear {
        // The shown tab draws its whole transcript from its first layout, not a stale copy.
        if isSelected { session.catchUpDisplay() }
        session.setComposerOnScreen(isSelected && isWindowVisible)
      }
  }
}

extension NSWindow {
  /// Whether the window is where the person can see it: not covered, minimised or hidden.
  /// A second copy's always is. A driven copy and a screenshot capture both sit under the
  /// person's own windows on purpose, and something reads what they draw: a check, or
  /// ScreenCaptureKit. A covered capture would otherwise pause the transcript
  /// (`isDisplayPaused`) and photograph an empty one.
  var isInSight: Bool { AppEnvironment.isSecondCopy || occlusionState.contains(.visible) }
}
