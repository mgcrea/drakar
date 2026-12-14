import Foundation

/// A Markdown file as the editor renders it, rather than an agent's message.
public enum MarkdownDocument {
  /// The extensions the editor opens rendered.
  public static let extensions: Set<String> = ["md", "markdown", "mdx"]

  public static func isMarkdown(_ url: URL) -> Bool {
    extensions.contains(url.pathExtension.lowercased())
  }

  /// `text` with its YAML front matter, a `---` line first and the block up to the next `---`
  /// or `...` line, turned into a fenced `yaml` block: the line parser would otherwise read its
  /// fences as rules and its keys as a paragraph. Text without one comes back as it is.
  public static func renderable(_ text: String) -> String {
    // Asked at every pass of the rendered view: most files have none, and are not split.
    guard text.prefix(while: { !$0.isNewline }).trimmingCharacters(in: .whitespaces) == "---"
    else { return text }
    var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    guard
      let close = lines.indices.dropFirst().first(where: {
        let line = lines[$0].trimmingCharacters(in: .whitespaces)
        return line == "---" || line == "..."
      })
    else { return text }
    let yaml = lines[1..<close].joined(separator: "\n")
    lines.removeSubrange(0...close)
    return "```yaml\n\(yaml)\n```\n" + lines.joined(separator: "\n")
  }
}
