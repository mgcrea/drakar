import DrakarKit
import SwiftUI

/// Moves a queued prompt back to the composer (`ProjectSession.editQueued`).
struct QueuedEditAction: Equatable {
  let item: ProjectSession

  static func == (one: Self, other: Self) -> Bool { one.item === other.item }

  func isEditing(_ prompt: QueuedPrompt) -> Bool {
    item.session.isEditingQueued(prompt)
  }

  func callAsFunction(_ prompt: QueuedPrompt) { item.editQueued(prompt) }
}

extension EnvironmentValues {
  /// Nil where a queued prompt can't be edited (`AgentFeatures.editsQueued`), so no Edit.
  @Entry var queuedEdit: QueuedEditAction? = nil
}

/// The queued card's Edit, beside its Send Now and Cancel.
struct QueuedEditButton: View {
  @Environment(\.queuedEdit) private var edit
  let prompt: QueuedPrompt

  var body: some View {
    if let edit {
      Button("Edit", systemImage: "pencil.circle.fill") { edit(prompt) }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.tertiary)
        .disabled(edit.isEditing(prompt))
        .help("Move this message back to the composer to edit it")
        .accessibilityIdentifier("queued.edit")
    }
  }
}
