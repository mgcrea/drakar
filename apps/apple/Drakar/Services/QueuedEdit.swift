import DrakarKit
import Foundation

/// What a queued prompt was written from: what an edit of it puts back in the composer. The
/// transcript's `QueuedPrompt` has only previews of its attachments.
struct QueuedDraft: Equatable {
  var text: String
  var attachments: [Attachment]
  /// The folder note it carried (`AgentSession.movedFrom`), which its resend must carry.
  var movedFrom: String?

  init(text: String, attachments: [Attachment] = [], movedFrom: String? = nil) {
    self.text = text
    self.attachments = attachments
    self.movedFrom = movedFrom
  }

  /// As a replay finds it, from the command sent. Its images come each followed by a text
  /// block naming a saved copy (`Attachment.withSourceNotes`), which is not an attachment of
  /// the person's and is made again when the prompt is sent again.
  init(_ prompt: QueuedPrompt, sentAs command: AgentCommand?) {
    text = prompt.text
    if case .prompt(_, _, _, let sent, _)? = command {
      attachments = sent.filter {
        !($0.kind == .image && $0.block["type"]?.stringValue == "text")
      }
    } else {
      attachments = []
    }
  }

  /// Ahead of `draft`, what was typed since.
  func text(before draft: String) -> String {
    [text, draft]
      .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .joined(separator: "\n\n")
  }
}

extension ProjectSession {
  /// Moves a queued prompt to the composer, once the agent lets it go. Nothing moves when the
  /// agent took it first, or could not be asked: the conversation says so.
  func editQueued(_ prompt: QueuedPrompt) {
    session.editQueued(prompt) { [weak self] taken in
      guard let self else { return }
      putBack([taken])
      focusRequest += 1
    }
  }

  /// What the agent's process died without taking, ahead of what was typed since.
  func takeBackUnsentQueued() { putBack(session.takeUnsentQueued()) }

  private func putBack(_ prompts: [QueuedDraft]) {
    for prompt in prompts.reversed() {
      draft = prompt.text(before: draft)
      attachments = prompt.attachments + attachments
    }
  }
}
