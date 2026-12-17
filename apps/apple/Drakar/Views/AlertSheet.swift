import AppKit

extension NSAlert {
  /// Asks over `window`, as its sheet: `then` runs once answered, with whether it was the
  /// first button.
  ///
  /// Never `runModal()` from a SwiftUI button, menu or command: the modal's run loop turns
  /// inside the button's action, and SwiftUI holds every `List`'s row changes until that
  /// action returns. The sidebar went on changing behind the alert, the answer took a session
  /// out, and the rows held were then compared with a list already shorter: "Index out of
  /// range", in SwiftUI (2026-12-16 and 17, closing a tab with a draft).
  func ask(over window: NSWindow?, then: @escaping @MainActor (Bool) -> Void) {
    if let window {
      beginSheetModal(for: window) { then($0 == .alertFirstButtonReturn) }
    } else {
      // No window to ask over: modal, but on a turn of the run loop of its own, after the
      // action. Not a `Task`, which would hold every other one back until it is answered.
      RunLoop.main.perform {
        MainActor.assumeIsolated { then(self.runModal() == .alertFirstButtonReturn) }
      }
    }
  }
}
