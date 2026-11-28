import DrakarKit
import SwiftUI

/// A subagent's tab: its conversation as a transcript of its own, read from its file and
/// followed while the tab is shown.
///
/// Read only: its prompt is no prompt of the session's, so nothing here rewinds, forks, stops
/// a task or answers a question.
struct SubagentTabView: View {
  @Bindable var tab: SubagentTab
  let workspace: Workspace
  /// The first read is done: until then, a missing transcript is not yet news.
  @State private var hasRead = false

  var body: some View {
    Group {
      if let transcript = tab.feed.transcript {
        TranscriptView(transcript: transcript, anchor: $tab.anchor)
      } else if hasRead {
        ContentUnavailableView(
          "No Steps Yet", systemImage: "person.2",
          description: Text("The subagent’s steps show here once its transcript has any."))
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .environment(\.taskControls, nil)
    .environment(\.rewindAction, nil)
    .environment(\.rewindOffer, nil)
    .environment(\.askedQuestion, nil)
    .environment(\.askedElicitation, nil)
    .opensFileLinks()
    .environment(\.sessionFolder, tab.source.folder)
    .environment(\.openInEditor, OpenInEditorAction(workspace: workspace))
    .accessibilityIdentifier("subagentTab")
    // Each read takes only what was appended since the last, so a finished subagent costs
    // one empty read a second while its tab is up.
    .task(id: tab.id) {
      await tab.feed.refresh()
      hasRead = true
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        await tab.feed.refresh()
      }
    }
  }
}
