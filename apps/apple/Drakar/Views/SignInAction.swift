import DrakarKit
import SwiftUI

extension EnvironmentValues {
  /// Signs a Claude account in again in this window's terminal (`SignInStore.signIn`); nil
  /// where the window has no terminal of this Mac's: Home, or a runner's project.
  @Entry var signInToClaude: SignInAction? = nil
}

struct SignInAction {
  let run: (ClaudeAccount) -> Void
  func callAsFunction(_ account: ClaudeAccount) { run(account) }
}
