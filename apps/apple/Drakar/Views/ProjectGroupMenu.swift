import AppKit
import DrakarKit
import SwiftUI

extension GroupedProjects.Tint {
  var color: NSColor {
    switch self {
    case .blue: .systemBlue
    case .purple: .systemPurple
    case .pink: .systemPink
    case .red: .systemRed
    case .orange: .systemOrange
    case .yellow: .systemYellow
    case .green: .systemGreen
    case .gray: .systemGray
    }
  }

  var title: String {
    switch self {
    case .blue: String(localized: "Blue")
    case .purple: String(localized: "Purple")
    case .pink: String(localized: "Pink")
    case .red: String(localized: "Red")
    case .orange: String(localized: "Orange")
    case .yellow: String(localized: "Yellow")
    case .green: String(localized: "Green")
    case .gray: String(localized: "Gray")
    }
  }

  /// An image and not a shape: a menu draws its items' images alone, and a symbol in the
  /// menu's own colour.
  var dot: NSImage {
    let color = color
    return NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
      color.setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
      return true
    }
  }
}

/// The group of the window's project in the toolbar, once the person has made one: the others,
/// each with how many of its sessions want the person, and a click to go to it. A group with
/// nothing open lists its projects instead.
struct ProjectGroupMenu: View {
  /// Nil on Home.
  let project: Project?
  let attention: AnyProjectAttention?

  var body: some View {
    let groups = ProjectGroupStore.shared.groups
    let open = Set(GroupWindows.open)
    let current = project.flatMap { groups.group(of: $0.groupMember) }
    Menu {
      ForEach(groups.groups) { group in
        if open.contains(.group(group.id)) {
          row(.group(group.id), title: group.name, dot: group.tint.dot)
        } else {
          closed(group, members: groups.members(of: group.id))
        }
      }
      if open.contains(.ungrouped) { row(.ungrouped, title: String(localized: "No Group")) }
      Divider()
      if let project { MoveToGroupMenu(member: project.groupMember) }
      if let current {
        Button("Rename Group…") { GroupPrompt.rename(current) }
        Menu("Group Color") {
          ForEach(GroupedProjects.Tint.allCases, id: \.self) { tint in
            Toggle(isOn: picked(current.tint == tint) { set(tint, of: current) }) {
              label(tint.title, dot: tint.dot)
            }
          }
        }
        Button("Delete Group…") { GroupPrompt.delete(current) }
      }
    } label: {
      if let current {
        label(current.name, dot: current.tint.dot).labelStyle(.titleAndIcon)
      } else {
        Label("Groups", systemImage: "rectangle.stack")
      }
    }
    .help("Go to another group of projects")
    .accessibilityLabel("Project Group")
    .accessibilityValue(current?.name ?? String(localized: "No Group"))
    .accessibilityIdentifier("window.group")
  }

  private func row(_ slot: GroupSlot, title: String, dot: NSImage? = nil) -> some View {
    Toggle(isOn: picked(project?.groupSlot == slot) { GroupWindows.show(slot) }) {
      label(title, dot: dot)
    }
    .badge(attention?.waitingByGroup[slot] ?? 0)
  }

  private func closed(_ group: GroupedProjects.Group, members: [GroupedProjects.Member])
    -> some View
  {
    // One taken off Home's list is not offered; a runner's is never on it.
    let members = members.filter {
      $0.runner != nil || ProjectList.shared.tracked.contains($0.folder)
    }
    return Menu {
      if members.isEmpty { Text("No Projects") }
      ForEach(members, id: \.self) { member in
        Button(member.name) { WindowTabs.open(member.route, as: .tab) }
      }
    } label: {
      label(group.name, dot: group.tint.dot)
    }
  }

  private func label(_ title: String, dot: NSImage?) -> some View {
    Label {
      Text(title)
    } icon: {
      if let dot { Image(nsImage: dot) }
    }
  }

  private func set(_ tint: GroupedProjects.Tint, of group: GroupedProjects.Group) {
    ProjectGroupStore.shared.update { $0.setTint(tint, of: group.id) }
  }
}

/// A menu item with a checkmark that only ever acts when picked.
@MainActor private func picked(_ isOn: Bool, _ pick: @escaping () -> Void) -> Binding<Bool> {
  Binding(get: { isOn }, set: { _ in pick() })
}

/// Move to Group ▸, for a project open or not: the toolbar's menu, the Window menu and Home.
struct MoveToGroupMenu: View {
  let member: GroupedProjects.Member

  var body: some View {
    let groups = ProjectGroupStore.shared.groups
    let current = groups.group(of: member)?.id
    Menu("Move to Group") {
      ForEach(groups.groups) { group in
        Toggle(
          group.name,
          isOn: picked(current == group.id) { GroupWindows.assign(member, to: group.id) })
      }
      if !groups.isEmpty {
        Toggle("No Group", isOn: picked(current == nil) { GroupWindows.assign(member, to: nil) })
        Divider()
      }
      Button("New Group…") { GroupPrompt.new(for: member) }
    }
  }
}

/// What a group is asked over the window.
@MainActor enum GroupPrompt {
  /// A new group with `member` in it.
  static func new(for member: GroupedProjects.Member, over window: NSWindow? = NSApp.keyWindow) {
    ask(
      String(localized: "New Group"),
      String(localized: "“\(member.name)” goes in it, in a window of its own."),
      button: String(localized: "Create"), name: "", over: window
    ) { name in
      var made: GroupedProjects.Group?
      ProjectGroupStore.shared.update { made = $0.add(named: name) }
      if let made { GroupWindows.assign(member, to: made.id) }
    }
  }

  static func rename(
    _ group: GroupedProjects.Group, over window: NSWindow? = NSApp.keyWindow
  ) {
    ask(
      String(localized: "Rename Group"), "", button: String(localized: "Rename"),
      name: group.name, over: window
    ) { name in
      ProjectGroupStore.shared.update { $0.rename(group.id, to: name) }
    }
  }

  static func delete(
    _ group: GroupedProjects.Group, over window: NSWindow? = NSApp.keyWindow
  ) {
    let alert = NSAlert()
    alert.messageText = String(localized: "Delete the group “\(group.name)”?")
    alert.informativeText = String(
      localized: "Its projects stay open where they are, in no group.")
    alert.addButton(withTitle: String(localized: "Delete"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.ask(over: window) { deletes in
      if deletes { ProjectGroupStore.shared.update { $0.delete(group.id) } }
    }
  }

  private static func ask(
    _ title: String, _ text: String, button: String, name: String, over window: NSWindow?,
    then: @escaping @MainActor (String) -> Void
  ) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = text
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: String(localized: "Cancel"))
    let field = NSTextField(string: name)
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
    field.lineBreakMode = .byTruncatingTail
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.ask(over: window) { answered in
      // The sheet is still on the window as it answers, which a move would take with it.
      if answered { Task { then(field.stringValue) } }
    }
  }
}
