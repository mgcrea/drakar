import DrakarKit
import Foundation
import Observation

/// The agents whose command-line tool this Mac has, found as a session's launch finds it:
/// what Review with All Agents asks, and the Review menu offers. Looked for again each time a
/// Review menu appears, an install since then counted.
@MainActor @Observable final class InstalledAgents {
  static let shared = InstalledAgents()

  /// Nil until first looked for.
  private(set) var kinds: Set<AgentKind>?

  /// Whether `agent` can be started here; true while not yet known, as a launch would try.
  func has(_ agent: AgentKind) -> Bool { kinds?.contains(agent) ?? true }

  func refresh() async {
    let path = await AgentSession.environment.value["PATH"]
    var found = Set<AgentKind>()
    for agent in AgentKind.allCases {
      let located =
        switch agent {
        case .claude: ClaudeLocator.locate(preferred: ClaudeChoice.executable, path: path)
        case .codex: CodexLaunch.locate(path: path)
        case .agy, .grok: AgyLaunch.locate(path: path, binary: agent.rawValue)
        }
      if located != nil { found.insert(agent) }
    }
    if kinds != found { kinds = found }
  }
}
