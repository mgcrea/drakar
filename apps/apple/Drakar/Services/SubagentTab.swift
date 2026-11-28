import Foundation
import Observation

/// A subagent's conversation in an editor tab: the whole of it, drawn by a transcript view of
/// its own, where the card in the session's transcript shows only its last steps.
///
/// Its own scroll view keeps a long subagent off the session's: drawn inside the card, every
/// step was one row of the session's lazy stack, built and measured at once on opening.
///
/// Not kept across launches: a tab names a call of a session, which a relaunch may not hold.
@Observable final class SubagentTab: Identifiable {
  /// What names the subagent's file.
  struct Source: Equatable {
    /// The call that started it.
    var toolUseID: String
    /// Its id, when the task or its report named it; else found from `toolUseID`.
    var agentID: String?
    /// The call's description, for the tab.
    var title: String
    /// The session's transcript, beside which the subagent's file is.
    var transcriptFile: URL
    /// The folder the session works in, for showing paths relative to it.
    var folder: URL?

    func isSame(as other: Source) -> Bool {
      toolUseID == other.toolUseID && transcriptFile == other.transcriptFile
    }
  }

  let id = UUID()
  let source: Source
  let feed: SubagentFeed
  /// The entry at the top when the tab was last shown; nil while following its end.
  var anchor: String?

  init(_ source: Source) {
    self.source = source
    feed = SubagentFeed(
      agentID: source.agentID, toolUseID: source.toolUseID,
      transcriptFile: source.transcriptFile)
  }
}
