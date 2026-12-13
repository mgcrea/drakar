import AppKit
import DrakarKit
import SwiftUI

/// A Markdown file in the editor, rendered as the transcript renders a reply: read-only, its
/// links opening files beside it in the editor, its images from beside it, searched with ⌘F.
/// It follows the file as it changes on disk.
struct RenderedMarkdownView: View {
  let document: EditorDocument
  let workspace: Workspace
  /// Whether the rendering has the keys, as a file's text view would: ⌘F and ⌘W are the
  /// editor's then. Taken on appearing, not when a relaunch leaves the keys elsewhere. A
  /// SwiftUI focus rather than `makeFirstResponder(nil)`: with the window as first responder,
  /// SwiftUI's focus system hands the keys straight back to the composer (seen 2026-12-11).
  @FocusState private var hasKeys: Bool

  /// The one row the find scrolls to.
  static let rowID = "rendered"

  private var find: TranscriptFind { workspace.renderedFind }
  private var folder: URL { document.url.deletingLastPathComponent() }

  var body: some View {
    // Read so that a reload from disk draws the file again: the storage is not observed.
    let _ = document.revision
    let text = MarkdownDocument.renderable(document.storage.string)
    ScrollViewReader { proxy in
      ScrollView {
        MarkdownView(text: text)
          .environment(\.findEntryID, Self.rowID)
          .environment(\.transcriptFindMarks, find.marks)
          .frame(maxWidth: 760, alignment: .leading)
          .padding(.horizontal, 28)
          .padding(.vertical, 20)
          .frame(maxWidth: .infinity)
          .id(Self.rowID)
      }
      .focusable()
      .focusEffectDisabled()
      .focused($hasKeys)
      .modifier(HeadingLinks(text: text, scroll: { proxy.scrollTo(Self.rowID, anchor: $0) }))
      .onChange(of: find.step) { _, step in
        guard let step else { return }
        let anchor = UnitPoint(x: 0.5, y: min(max(step.match.position, 0), 1))
        proxy.scrollTo(Self.rowID, anchor: anchor)
      }
    }
    .opensFileLinks()
    .environment(\.sessionFolder, folder)
    .environment(
      \.markdownImageRoot, URL(filePath: workspace.tree.root, directoryHint: .isDirectory)
    )
    .environment(\.openInEditor, OpenInEditorAction(workspace: workspace))
    .background(RenderedArea(workspace: workspace))
    .simultaneousGesture(
      TapGesture().onEnded {
        workspace.focusedPane = .editor
        // A click outside its texts (a margin, a code block, an image) takes the keys from the
        // composer; a click in its prose leaves them with the selection that click made.
        if !holdsKeysInText { hasKeys = true }
      }
    )
    .onChange(of: hasKeys) { _, has in if has { workspace.focusedPane = .editor } }
    .overlay(alignment: .topTrailing) {
      if find.state.isPresented {
        FindBar(controller: find)
          .padding(.top, 4)
          .padding(.trailing, 18)
      }
    }
    .onAppear {
      searchThis(text)
      if !workspace.holdsEditorFocus { hasKeys = true }
    }
    .onChange(of: document.revision) { searchThis(text) }
  }

  /// Whether one of the rendering's own texts has the keys, a selection in its prose.
  private var holdsKeysInText: Bool {
    guard let text = workspace.renderedView?.window?.firstResponder as? NSTextView else {
      return false
    }
    return !text.isFieldEditor && FindRouting.isInRendered(text, workspace: workspace)
  }

  /// The find searches this file from now on, again if its box is open.
  private func searchThis(_ text: String) {
    find.setSource { ([TranscriptSearch.document(text, rowID: Self.rowID)], [Self.rowID]) }
    find.transcriptChanged()
  }
}

/// `[Install](#install)`: a link to one of the file's own headings scrolls to it, about where it
/// sits in the file. Other links go on to the file links' action above.
private struct HeadingLinks: ViewModifier {
  let text: String
  let scroll: (UnitPoint) -> Void
  @Environment(\.openURL) private var outer

  func body(content: Content) -> some View {
    content.environment(
      \.openURL,
      OpenURLAction { url in
        let raw = url.absoluteString
        guard raw.hasPrefix("#") else {
          outer(url)
          return .handled
        }
        let slug = String(raw.dropFirst()).removingPercentEncoding ?? String(raw.dropFirst())
        if let place = MarkdownHeadings.position(of: slug, in: text) {
          scroll(UnitPoint(x: 0.5, y: place))
        }
        return .handled
      })
  }
}

/// The headings' anchors, as GitHub makes them.
enum MarkdownHeadings {
  /// `## Getting Started!` → `getting-started`: lowercased, punctuation dropped but for `-` and
  /// `_`, spaces made dashes.
  static func slug(_ heading: String) -> String {
    let words = MarkdownSection.inline(heading).lowercased()
    return String(
      words.compactMap { character -> Character? in
        if character == " " { return "-" }
        if character.isLetter || character.isNumber || character == "-" || character == "_" {
          return character
        }
        return nil
      })
  }

  /// Where the heading `slug` names lies in `text`, 0 at the top and 1 at the bottom, by its
  /// line; nil when no heading has that anchor. A repeated heading's later anchors (`-1`,
  /// `-2`) name its later copies.
  static func position(of slug: String, in text: String) -> Double? {
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    var seen: [String: Int] = [:]
    var isInFence = false
    for (index, line) in lines.enumerated() {
      let trimmed = line.drop { $0 == " " }
      if trimmed.hasPrefix("```") { isInFence.toggle() }
      guard !isInFence, trimmed.hasPrefix("#") else { continue }
      let hashes = trimmed.prefix { $0 == "#" }.count
      let rest = trimmed.dropFirst(hashes)
      guard (1...6).contains(hashes), rest.first == " " else { continue }
      let base = self.slug(rest.trimmingCharacters(in: .whitespaces))
      let count = seen[base, default: 0]
      seen[base] = count + 1
      let anchor = count == 0 ? base : "\(base)-\(count)"
      if anchor == slug.lowercased() {
        return lines.count > 1 ? Double(index) / Double(lines.count - 1) : 0
      }
    }
    return nil
  }
}

/// Tells the find where the rendering lies in the window, for a selection in it to take ⌘F
/// rather than the transcript beside it. Clicks go through to the text.
private struct RenderedArea: NSViewRepresentable {
  let workspace: Workspace

  func makeNSView(context: Context) -> NSView {
    let view = PassThroughView()
    workspace.renderedView = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    workspace.renderedView = view
  }

  private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}
