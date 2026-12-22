import DrakarKit
import ImageIO
import SwiftUI

/// A message's Markdown: DrakarKit splits the blocks, contiguous prose blocks share one
/// selectable `MarkdownText` surface, and code blocks and tables keep their own layout.
struct MarkdownView: View {
  let text: String

  var body: some View {
    let sections = MarkdownSection.group(MarkdownBlock.parse(text))
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
        switch section {
        case .prose(let blocks):
          MarkdownText(blocks: blocks, findKey: "md.\(index)")
        case .code(let code):
          CodeBlock(text: code, findKey: "md.\(index)")
        case .table(let header, let alignments, let rows):
          TableBlockView(header: header, alignments: alignments, rows: rows)
        case .directive(let name, let attributes):
          DirectiveView(name: name, attributes: attributes)
        case .image(let alt, let source):
          MarkdownImage(alt: alt, source: source)
        }
      }
    }
    .textSelection(.enabled)
  }
}

/// A Codex app directive (`::browser-complete{title="…"}`) as the quiet line that app
/// shows for it, its title or, without one, its name in words.
private struct DirectiveView: View {
  let name: String
  let attributes: [String: String]

  var body: some View {
    Label {
      Text(MarkdownSection.directiveTitle(name: name, attributes: attributes))
    } icon: {
      Image(systemName: name == "browser-complete" ? "cursorarrow.click.2" : "sparkle")
    }
    .font(.callout)
    .foregroundStyle(.secondary)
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

extension EnvironmentValues {
  /// The folder a Markdown image may be read from for its thumbnail: the project's, for a file
  /// in the editor; else the session's folder. An image named anywhere else is a link only.
  @Entry var markdownImageRoot: URL? = nil
}

/// An image alone on its line, `![alt](source)`, as a link to it: with a thumbnail when it is a
/// file inside the project, and as its name alone when it is on the web, which Drakar does not
/// fetch, or elsewhere on the Mac, which a text read unprompted should not make it open.
struct MarkdownImage: View {
  let alt: String
  let source: String
  @Environment(\.sessionFolder) private var folder
  @Environment(\.markdownImageRoot) private var imageRoot
  @Environment(\.runnerName) private var runner
  @Environment(\.openURL) private var openURL
  @State private var thumbnail: CGImage?

  var body: some View {
    let target = MarkdownImageSource.resolve(source, relativeTo: runner == nil ? folder : nil)
    Group {
      if let thumbnail, let target {
        Button {
          openURL(target)
        } label: {
          // Never enlarged; a screenshot, twice the points in pixels, fits the column.
          Image(decorative: thumbnail, scale: 1)
            .resizable()
            .scaledToFit()
            .frame(
              maxWidth: min(CGFloat(thumbnail.width), 560),
              maxHeight: min(CGFloat(thumbnail.height), 360), alignment: .leading
            )
            .clipShape(.rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
      } else if let target {
        Button {
          openURL(target)
        } label: {
          Label(caption(for: target), systemImage: "photo")
        }
        .buttonStyle(.link)
        .pointerStyle(.link)
      } else {
        Label(alt.isEmpty ? source : alt, systemImage: "photo")
          .foregroundStyle(.secondary)
      }
    }
    .help(alt.isEmpty ? source : "\(alt) — \(source)")
    .accessibilityLabel(alt.isEmpty ? String(localized: "Image") : alt)
    .task(id: target) {
      guard let target, let root = imageRoot ?? folder,
        MarkdownImageSource.isReadable(target, inside: root)
      else {
        thumbnail = nil
        return
      }
      let read = await Task.detached(priority: .utility) {
        MarkdownImageSource.thumbnail(of: target)
      }.value
      // A source changed meanwhile: its own read has the say.
      guard !Task.isCancelled else { return }
      thumbnail = read
    }
  }

  private func caption(for target: URL) -> String {
    alt.isEmpty ? (target.isFileURL ? target.lastPathComponent : source) : alt
  }
}

/// Where an image's source points, and its thumbnail.
enum MarkdownImageSource {
  /// The largest side of a thumbnail, in pixels: twice the widest it is drawn, for Retina.
  nonisolated static let thumbnailPixels = 1120

  /// A web image's URL, or a file's, relative paths taken from `folder`; nil for a file path
  /// with no folder to read it from (a runner's session), or for a source that is neither.
  static func resolve(_ source: String, relativeTo folder: URL?) -> URL? {
    if let url = URL(string: source), let scheme = url.scheme?.lowercased() {
      if scheme == "http" || scheme == "https" { return url }
      if scheme == "file" { return folder == nil ? nil : url }
      // `C:` or a `data:` image: not something to open.
      return nil
    }
    guard let folder else { return nil }
    let path = source.removingPercentEncoding ?? source
    if path.hasPrefix("/") { return URL(filePath: path) }
    if path.hasPrefix("~/") {
      return URL(filePath: (path as NSString).expandingTildeInPath)
    }
    return URL(filePath: path, relativeTo: folder).standardizedFileURL
  }

  /// Whether `url` is a file under `root`, by its path as written: a thumbnail reads nothing
  /// else, neither `/net` (an automounted server) nor `../` out of the project.
  static func isReadable(_ url: URL, inside root: URL) -> Bool {
    guard url.isFileURL else { return false }
    let path = url.standardizedFileURL.path(percentEncoded: false)
    var base = root.standardizedFileURL.path(percentEncoded: false)
    if !base.hasSuffix("/") { base += "/" }
    return path.hasPrefix(base)
  }

  /// The image at `url` scaled down, or nil when there is no image there ImageIO reads (an
  /// SVG among them, shown as a link). Only a regular file already on disk is read: not a
  /// pipe, which would never end, nor a cloud file not yet downloaded.
  nonisolated static func thumbnail(of url: URL) -> CGImage? {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]
    guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
      values.ubiquitousItemDownloadingStatus == nil
        || values.ubiquitousItemDownloadingStatus == .current
    else { return nil }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}
