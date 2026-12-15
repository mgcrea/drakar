import AppKit
import DrakarKit
import UniformTypeIdentifiers

@MainActor
enum SessionExport {
  static func markdown(
    title: String, agent: AgentKind, transcript: Transcript, earlier: [EarlierPart]
  )
    -> String?
  {
    guard
      let conversation = TranscriptHandover.conversation(
        of: transcript,
        earlier: earlier.compactMap { part in
          part.transcript.map { (part.agent.name, $0) }
        }, from: agent.name, maxCharacters: .max)
    else { return nil }
    let warning =
      earlier.contains { $0.transcript == nil }
      ? "> Some earlier conversation history was unavailable.\n\n" : ""
    return "# \(title)\n\n\(warning)\(conversation.body)\n"
  }

  private static func document(_ item: ProjectSession) -> String? {
    guard
      let text = markdown(
        title: item.displayTitle, agent: item.session.agent, transcript: item.session.transcript,
        earlier: item.earlier)
    else {
      let alert = NSAlert()
      alert.messageText = String(localized: "No conversation to export yet.")
      alert.runModal()
      return nil
    }
    return text
  }

  static func copy(_ item: ProjectSession) {
    guard let text = document(item) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  static func save(_ item: ProjectSession) {
    guard let text = document(item) else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
    let name = item.displayTitle.prefix(64).replacingOccurrences(of: "/", with: "-")
    panel.nameFieldStringValue = "\(name).md"
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
        NSApp.presentError(error)
      }
    }
  }
}
