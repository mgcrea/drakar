import AppKit
import DrakarKit
import SwiftUI
import UniformTypeIdentifiers

/// Files and images dropped on a "+" place (the Sessions header, the tab strip past its
/// tabs) open a new session with them attached, its composer waiting for the prompt. ⌥ held
/// at the drop starts the agent that is not the default, as ⌥-click on "+" does. A tab
/// dragged within the strip still moves, through `moveTab`.
struct NewSessionDropDelegate: DropDelegate {
  let project: Project
  @Binding var isTargeted: Bool
  /// Where a new session's tab goes: the project's usual place when nil.
  var index: (@MainActor @Sendable () -> Int)? = nil
  /// A tab's id dropped here, when this place also takes tabs.
  var moveTab: (@MainActor @Sendable (String) -> Bool)? = nil

  private func carriesFiles(_ info: DropInfo) -> Bool {
    info.hasItemsConforming(to: AttachmentIntake.dropTypes)
  }

  func validateDrop(info: DropInfo) -> Bool {
    carriesFiles(info) || (moveTab != nil && info.hasItemsConforming(to: [.utf8PlainText]))
  }

  func dropEntered(info: DropInfo) { isTargeted = carriesFiles(info) }
  func dropExited(info: DropInfo) { isTargeted = false }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    DropProposal(operation: carriesFiles(info) ? .copy : .move)
  }

  func performDrop(info: DropInfo) -> Bool {
    isTargeted = false
    if carriesFiles(info) {
      let providers = info.itemProviders(for: AttachmentIntake.dropTypes)
      let other = project.runner == nil && NSEvent.modifierFlags.contains(.option)
      let project = project
      let at = index?()
      Task {
        let sources = await AttachmentIntake.sources(from: providers)
        project.newSession(attaching: sources, otherAgent: other, at: at)
      }
      return true
    }
    guard let moveTab, let provider = info.itemProviders(for: [.utf8PlainText]).first
    else { return false }
    _ = provider.loadObject(ofClass: String.self) { id, _ in
      guard let id else { return }
      Task { @MainActor in _ = moveTab(id) }
    }
    return true
  }
}

/// The dashed frame a "+" place shows while files are over it.
struct NewSessionDropHighlight: View {
  let isTargeted: Bool

  var body: some View {
    if isTargeted {
      ZStack {
        RoundedRectangle(cornerRadius: 6)
          .fill(.tint.opacity(0.1))
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [5]))
        // Where there is room for it; past a narrow "+" the frame alone.
        ViewThatFits(in: .horizontal) {
          Label("Drop for a new session", systemImage: "plus.bubble")
            .font(.callout.weight(.medium))
            .foregroundStyle(.tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
            .padding(2)
          Color.clear
        }
      }
      .padding(.horizontal, 2)
      .allowsHitTesting(false)
      .accessibilityIdentifier("sessions.newDropTarget")
    }
  }
}
