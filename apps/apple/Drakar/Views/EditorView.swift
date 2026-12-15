import AppKit
import DrakarKit
import SwiftUI

/// The open files as tabs over a plain-text editor, and subagents' conversations, commits and
/// changed files' diffs beside them.
struct EditorView: View {
  let workspace: Workspace

  var body: some View {
    VStack(spacing: 0) {
      TabStrip(workspace: workspace) { tab in
        workspace.requestClose(tab)
      }
      Divider()
      if let tab = workspace.activeTab?.subagent {
        SubagentTabView(tab: tab, workspace: workspace)
          .id(tab.id)
      } else if let tab = workspace.activeTab?.commit {
        CommitTabView(tab: tab, workspace: workspace)
          .id(tab.id)
      } else if let tab = workspace.activeTab?.changes {
        ChangesTabView(tab: tab, workspace: workspace)
          .id(tab.id)
      } else if let document = workspace.active, document.showsRendered {
        DiskBanner(document: document)
        RenderedMarkdownView(document: document, workspace: workspace)
          .id(document.id)
      } else if let document = workspace.active, document.showsHTMLPreview {
        DiskBanner(document: document)
        HTMLPreviewView(document: document, workspace: workspace)
          .id(document.id)
      } else if let document = workspace.active {
        DiskBanner(document: document)
        CodeTextView(
          document: document, pin: { workspace.pinSelection() },
          takesFocus: !workspace.holdsEditorFocus,
          focused: { workspace.focusedPane = .editor },
          find: workspace.editorFind
        ) {
          workspace.selectionMoved()
        }
        .id(document.id)
        .overlay(alignment: .topTrailing) { EditorFindOverlay(find: workspace.editorFind) }
      } else {
        Spacer()
      }
    }
    .confirmationDialog(
      "Save changes to \(workspace.closing?.name ?? "")?", isPresented: isClosing,
      presenting: workspace.closing
    ) { document in
      Button("Save") {
        workspace.save(document)
        if !document.isDirty { workspace.close(document) }
      }
      Button("Don’t Save", role: .destructive) { workspace.close(document) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Your changes will be lost if you don’t save them.")
    }
  }

  private var isClosing: Binding<Bool> {
    Binding(get: { workspace.closing != nil }, set: { if !$0 { workspace.closing = nil } })
  }
}

/// The find box over the editor's top-right corner, clear of the scroller, and its matches'
/// ticks down the edge.
private struct EditorFindOverlay: View {
  let find: EditorFind

  var body: some View {
    if find.state.isPresented {
      ZStack(alignment: .topTrailing) {
        FindMarkStrip(marks: find.marks, current: find.currentMark)
          .frame(maxHeight: .infinity)
          .padding(.bottom, 14)
        FindBar(controller: find)
          .padding(.top, 4)
          .padding(.trailing, 18)
      }
    }
  }
}

private struct TabStrip: View {
  let workspace: Workspace
  let close: (WorkspaceTab) -> Void
  @AppStorage(PreferenceKey.editorLeads) private var editorLeads = false

  var body: some View {
    HStack(spacing: 0) {
      tabs
      if let document = workspace.active, document.preview != .none {
        Divider()
        PreviewModePicker(document: document, workspace: workspace)
          .padding(.horizontal, 6)
      }
    }
    .frame(height: 30)
    .background(.background.secondary)
  }

  private var tabs: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 0) {
        ForEach(workspace.tabs) { tab in
          let isActive = tab.id == workspace.activeID
          switch tab {
          case .file(let document):
            Tab(
              document: document, folder: workspace.folder, isActive: isActive,
              select: { workspace.choose(tab) }, close: { close(tab) })
          case .subagent(let subagent):
            ReadOnlyTabLabel(
              title: subagent.source.title, systemImage: "person.2",
              help: String(localized: "Subagent: \(subagent.source.title)"), kind: "subagent",
              isActive: isActive, select: { workspace.choose(tab) }, close: { close(tab) })
          case .commit(let commit):
            ReadOnlyTabLabel(
              title: commit.title, systemImage: "smallcircle.filled.circle",
              help: String(localized: "Commit \(commit.source.hash.prefix(7))"), kind: "commit",
              isActive: isActive, select: { workspace.choose(tab) }, close: { close(tab) })
          case .changes(let changes):
            ReadOnlyTabLabel(
              title: changes.title, systemImage: "plus.forwardslash.minus",
              help: "\(changes.source.path) (\(changes.source.side.title))",
              kind: "changes",
              isActive: isActive, select: { workspace.choose(tab) }, close: { close(tab) })
          }
          Divider()
        }
      }
    }
    .contextMenu {
      Button(editorLeads ? "Move Editor to the Right" : "Move Editor to the Left") {
        editorLeads.toggle()
      }
    }
  }
}

/// Preview or Source, for the active Markdown or HTML file (⇧⌘V). Held on the source while the
/// file is in conflict with the disk.
private struct PreviewModePicker: View {
  let document: EditorDocument
  let workspace: Workspace

  var body: some View {
    Picker(
      document.isHTML ? "HTML" : "Markdown",
      selection: Binding(
        get: { document.showsSource },
        set: { if $0 != document.showsSource { workspace.toggleSource() } })
    ) {
      Image(systemName: document.isHTML ? "globe" : "doc.richtext")
        .accessibilityLabel(document.isHTML ? "Preview" : "Rendered")
        .tag(false)
      Image(systemName: "chevron.left.forwardslash.chevron.right")
        .accessibilityLabel("Source")
        .tag(true)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .controlSize(.small)
    .fixedSize()
    .disabled(document.conflict != nil)
    .help(
      document.conflict != nil
        ? Text("The file changed on disk: choose a version first")
        : document.isHTML ? Text("Preview or source (⇧⌘V)") : Text("Rendered or source (⇧⌘V)"))
  }
}

private struct Tab: View {
  let document: EditorDocument
  /// The workspace's folder, which Copy Relative Path counts from.
  let folder: URL
  let isActive: Bool
  let select: () -> Void
  let close: () -> Void
  @State private var isHovering = false

  var body: some View {
    HStack(spacing: 6) {
      Text(document.name)
        .lineLimit(1)
        .foregroundStyle(isActive ? .primary : .secondary)
      Button(action: close) {
        // A dot while unsaved, a cross to close on hover, as in Xcode and VS Code.
        Image(systemName: document.isDirty && !isHovering ? "circle.fill" : "xmark")
          .font(.system(size: document.isDirty && !isHovering ? 7 : 9, weight: .bold))
          .frame(width: 14, height: 14)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .help("Close")
      .accessibilityLabel("Close \(document.name)")
      .accessibilityIdentifier("editor.close.\(document.name)")
    }
    .font(.callout)
    .padding(.horizontal, 10)
    .frame(maxHeight: .infinity)
    .background(isActive ? AnyShapeStyle(.background) : AnyShapeStyle(.clear))
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
    .hoverTracked { isHovering = $0 }
    .help(ContentView.abbreviated(document.url))
    .contextMenu {
      Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([document.url]) }
      Divider()
      Button("Copy Path") { copy(document.url.path(percentEncoded: false)) }
      Button("Copy Relative Path") {
        copy(ContentView.abbreviated(document.url.path(percentEncoded: false), relativeTo: folder))
      }
    }
    // A tap gesture is no press to accessibility: the tab says it is one, and does it.
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { select() }
    .accessibilityIdentifier("editor.tab.\(document.name)")
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}

/// A tab with no file behind it, a subagent's, a commit's or a diff's: its title beside its
/// symbol, closed by its cross.
private struct ReadOnlyTabLabel: View {
  let title: String
  let systemImage: String
  let help: String
  /// For the accessibility identifiers: `subagent`, `commit`, `changes`.
  let kind: String
  let isActive: Bool
  let select: () -> Void
  let close: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: systemImage)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(title)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: 220, alignment: .leading)
        .foregroundStyle(isActive ? .primary : .secondary)
      Button(action: close) {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .bold))
          .frame(width: 14, height: 14)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)
      .help("Close")
      .accessibilityLabel("Close \(title)")
      .accessibilityIdentifier("editor.close.\(kind)")
    }
    .font(.callout)
    .padding(.horizontal, 10)
    .frame(maxHeight: .infinity)
    .background(isActive ? AnyShapeStyle(.background) : AnyShapeStyle(.clear))
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
    .help(help)
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { select() }
    .accessibilityIdentifier("editor.tab.\(kind)")
  }
}

/// The file changed or vanished on disk under the user's own edits.
private struct DiskBanner: View {
  let document: EditorDocument

  var body: some View {
    if document.conflict != nil {
      banner("\(document.name) changed on disk.") {
        Button("Use the Disk’s Version") { document.reloadFromDisk() }
        Button("Keep Mine") { document.keepMine() }
      }
    } else if document.isDeleted {
      banner("\(document.name) was deleted. Saving writes it again.") {}
    }
  }

  private func banner(_ message: LocalizedStringKey, @ViewBuilder actions: () -> some View)
    -> some View
  {
    HStack(spacing: 10) {
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      Spacer()
      actions()
    }
    .font(.callout)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(.orange.opacity(0.08))
  }
}
