import Foundation

/// A prompt as `turn/start` and `turn/steer` take it (`UserInput[]`, docs/codex-app-server.md,
/// "Input"): the editor's context first, as the extension's chat puts it, then the prompt,
/// then each attachment. Codex has no document input: a text file goes inline, and a PDF is
/// refused before it gets here.
public enum CodexInput {
  /// A prompt naming some of `skills` as whole words (`/deploy now`, `then /deploy`) carries
  /// each one's item after its text, which stays as typed. A name mid-text ran its skill
  /// (0.174.0, 2026-12-09).
  public static func make(
    text: String, context: [EditorSelection], attachments: [Attachment],
    skills: [SkillEntry] = []
  ) -> JSONValue {
    var items = context.map { Self.text($0.promptContext) }
    if !text.isEmpty { items.append(Self.text(text)) }
    for skill in named(in: text, among: skills) {
      guard let path = skill.path else { continue }
      items.append(
        .object([
          "type": .string("skill"), "name": .string(skill.name), "path": .string(path),
        ]))
    }
    items += attachments.compactMap { item($0.block) }
    return .array(items)
  }

  /// The skills `text` names (`SlashCommand.mentions`), each once, in the order written.
  static func named(in text: String, among skills: [SkillEntry]) -> [SkillEntry] {
    SlashCommand.mentions(in: text).compactMap { name in
      skills.first { $0.name == name && $0.path != nil }
    }
  }

  public static func text(_ text: String) -> JSONValue {
    .object(["type": .string("text"), "text": .string(text), "text_elements": .array([])])
  }

  /// An attachment's Claude block in Codex's words: an image as a data URL (verified), a text
  /// file inline in an `<attachment>` element that history reads back.
  static func item(_ block: JSONValue) -> JSONValue? {
    let source = block["source"]
    switch (block["type"]?.stringValue, source?["type"]?.stringValue) {
    case ("image", "base64"):
      guard let media = source?["media_type"]?.stringValue,
        let data = source?["data"]?.stringValue
      else { return nil }
      return .object(["type": .string("image"), "url": .string("data:\(media);base64,\(data)")])
    case ("document", "text"):
      guard let content = source?["data"]?.stringValue else { return nil }
      let name = block["title"]?.stringValue ?? "attachment"
      return text(Attachment.inline(content, name: name))
    default:
      return nil
    }
  }
}
