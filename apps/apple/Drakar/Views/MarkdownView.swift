import DrakarKit
import SwiftUI

/// A message's Markdown: DrakarKit splits the blocks, contiguous prose blocks share one
/// selectable `MarkdownText` surface, and code blocks and tables keep their own layout.
struct MarkdownView: View {
  let text: String

  var body: some View {
    let sections = MarkdownSection.group(MarkdownBlock.parse(text))
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
        switch section {
        case .prose(let blocks):
          MarkdownText(blocks: blocks)
        case .code(let code):
          CodeBlock(text: code)
        case .table(let header, let alignments, let rows):
          TableBlockView(header: header, alignments: alignments, rows: rows)
        case .directive(let name, let attributes):
          DirectiveView(name: name, attributes: attributes)
        }
      }
    }
    .textSelection(.enabled)
  }
}

enum MarkdownSection: Equatable {
  case prose([MarkdownBlock])
  case code(String)
  case table(header: [String], alignments: [MarkdownBlock.TableAlignment], rows: [[String]])
  case directive(name: String, attributes: [String: String])

  /// Merges consecutive prose blocks (headings, paragraphs, lists, quotes, rules) into one
  /// selectable surface while keeping code blocks and tables separate.
  static func group(_ blocks: [MarkdownBlock]) -> [MarkdownSection] {
    var sections: [MarkdownSection] = []
    var prose: [MarkdownBlock] = []

    func flushProse() {
      guard !prose.isEmpty else { return }
      sections.append(.prose(prose))
      prose = []
    }

    for block in blocks {
      switch block {
      case .code(_, let text):
        flushProse()
        sections.append(.code(text))
      case .table(let header, let alignments, let rows):
        flushProse()
        sections.append(.table(header: header, alignments: alignments, rows: rows))
      case .directive(let name, let attributes):
        flushProse()
        sections.append(.directive(name: name, attributes: attributes))
      case .heading, .paragraph, .listItem, .quote, .rule:
        prose.append(block)
      }
    }
    flushProse()
    return sections
  }
}

/// A Codex app directive (`::browser-complete{title="…"}`) as the quiet line that app
/// shows for it, its title or, without one, its name in words.
private struct DirectiveView: View {
  let name: String
  let attributes: [String: String]

  var body: some View {
    Label {
      Text(attributes["title"].flatMap { $0.isEmpty ? nil : $0 } ?? humanizedName)
    } icon: {
      Image(systemName: name == "browser-complete" ? "cursorarrow.click.2" : "sparkle")
    }
    .font(.callout)
    .foregroundStyle(.secondary)
  }

  private var humanizedName: String {
    let words = name.split { $0 == "-" || $0 == "_" }.joined(separator: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
  }
}

private struct TableBlockView: View {
  let header: [String]
  let alignments: [MarkdownBlock.TableAlignment]
  let rows: [[String]]

  var body: some View {
    Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
      tableRow(header, isHeader: true)
      Divider().gridCellUnsizedAxes(.horizontal)
      ForEach(rows.indices, id: \.self) { index in
        tableRow(rows[index])
      }
    }
  }

  private func tableRow(_ cells: [String], isHeader: Bool = false) -> some View {
    GridRow(alignment: .top) {
      ForEach(cells.indices, id: \.self) { index in
        let alignment = alignments[index]
        InlineText(
          text: inline(cells[index], isBold: isHeader), textAlignment: alignment
        )
        .gridColumnAlignment(
          alignment == .center ? .center : alignment == .trailing ? .trailing : .leading
        )
        .accessibilityAddTraits(isHeader ? .isHeader : [])
      }
    }
  }

  /// Line breaks kept, as the model wrote them.
  private func inline(_ text: String, isBold: Bool = false) -> AttributedString {
    var attributed =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    if isBold {
      for run in attributed.runs {
        attributed[run.range].inlinePresentationIntent =
          (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
      }
    }
    return attributed
  }
}

/// A `Text`, or a `LinkText` when it holds a link, for the pointing hand over it.
private struct InlineText: View {
  let text: AttributedString
  var isSecondary = false
  var textAlignment: MarkdownBlock.TableAlignment = .leading
  @Environment(\.runnerName) private var runner
  @Environment(\.sessionFolder) private var folder

  var body: some View {
    let text = runner == nil ? text : LinkText.withoutFileLinks(text, relativeTo: folder)
    if LinkText.holdsLink(text) {
      LinkText(text: text, isSecondary: isSecondary, textAlignment: textAlignment)
        .alignmentGuide(.firstTextBaseline) { _ in LinkText.firstBaseline }
    } else {
      Text(text).foregroundStyle(
        isSecondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.foreground)
      )
      .multilineTextAlignment(
        textAlignment == .center ? .center : textAlignment == .trailing ? .trailing : .leading)
    }
  }
}
