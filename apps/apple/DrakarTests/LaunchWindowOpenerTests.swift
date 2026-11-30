import Testing

@testable import Drakar

/// The test host launches Drakar with no window (SupportKitTestHost), as a Drakar reopened
/// with every window closed: the scene's way to open one must already be at hand, so that an
/// agent or a paired phone can open a project's window (spec 2026-11-29 §5.3, risk 5).
@MainActor
@Suite("Opening a window at launch")
struct LaunchWindowOpenerTests {
  @Test func theScenesOpenerIsKeptBeforeAnyWindow() {
    #expect(WindowTabs.openWindow != nil)
    #expect(MCPWindows.openWindow != nil)
  }
}
