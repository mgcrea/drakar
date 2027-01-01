import AppKit
import DrakarKit

/// Copy Path and Show in Finder at the top of a project window tab's context menu, above
/// macOS's own Close Tab… items.
///
/// AppKit has no public way to add to that menu, so the right-click is caught before the tab
/// bar sees it: the tab button under it (`NSTabButton`) still builds macOS's menu
/// (`menu(for:)`), whose Close Tab item names the tab's window. Anything not found that way
/// (another macOS, a Home tab) leaves the click to AppKit, which shows its own menu as before.
enum ProjectTabMenu {
  private nonisolated(unsafe) static var monitor: Any?

  static func install() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) {
      event in
      handle(event) ? nil : event
    }
  }

  /// Whether `event` opened a project tab's menu, now shown.
  static func handle(_ event: NSEvent) -> Bool {
    guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
      let frame = event.window?.contentView?.superview,
      let button = tabButton(in: frame.hitTest(event.locationInWindow)),
      let menu = button.menu(for: event),
      let window = tabWindow(of: menu),
      let workspace = FindRouting.workspace(of: window)
    else { return false }
    addProjectItems(to: menu, folder: workspace.folder, onRunner: workspace.runner != nil)
    addGroupMenu(
      to: menu,
      member: .init(
        folder: ProjectPath.normalize(workspace.folder), runner: workspace.runner),
      groups: ProjectGroupStore.shared.groups)
    NSMenu.popUpContextMenu(menu, with: event, for: button)
    return true
  }

  /// The tab button `view` is in, itself included.
  static func tabButton(in view: NSView?) -> NSView? {
    var view = view
    while let current = view {
      if NSStringFromClass(type(of: current)) == "NSTabButton" { return current }
      view = current.superview
    }
    return nil
  }

  /// The window a tab's menu acts on: its Close Tab item's target.
  static func tabWindow(of menu: NSMenu) -> NSWindow? {
    menu.items.first { $0.action == #selector(NSWindow.performClose(_:)) }?.target as? NSWindow
  }

  /// Copy Path and Show in Finder, then a separator, before `menu`'s own items. A runner's
  /// folder is on the other Mac, so it is copied only.
  static func addProjectItems(to menu: NSMenu, folder: URL, onRunner: Bool) {
    var items = [item(String(localized: "Copy Path")) { copy(folder) }]
    if !onRunner {
      items.append(
        item(String(localized: "Show in Finder")) {
          NSWorkspace.shared.activateFileViewerSelecting([folder])
        })
    }
    for (index, item) in (items + [.separator()]).enumerated() {
      menu.insertItem(item, at: index)
    }
  }

  /// Move to Group ▸, before the separator that ends Drakar's own items.
  static func addGroupMenu(
    to menu: NSMenu, member: GroupedProjects.Member, groups: GroupedProjects
  ) {
    let current = groups.group(of: member)?.id
    let submenu = NSMenu()
    func add(_ title: String, isOn: Bool, run: @escaping () -> Void) {
      let entry = Self.item(title, run: run)
      entry.state = isOn ? .on : .off
      submenu.addItem(entry)
    }
    for group in groups.groups {
      add(group.name, isOn: current == group.id) { GroupWindows.assign(member, to: group.id) }
      submenu.items.last?.image = group.tint.dot
    }
    if !groups.isEmpty {
      add(String(localized: "No Group"), isOn: current == nil) {
        GroupWindows.assign(member, to: nil)
      }
      submenu.addItem(.separator())
    }
    add(String(localized: "New Group…"), isOn: false) { GroupPrompt.new(for: member) }
    let item = NSMenuItem(
      title: String(localized: "Move to Group"), action: nil, keyEquivalent: "")
    item.submenu = submenu
    menu.insertItem(item, at: menu.items.firstIndex(where: \.isSeparatorItem) ?? 0)
  }

  private static func copy(_ folder: URL) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(folder.path(percentEncoded: false), forType: .string)
  }

  /// A menu item running `run`: its target, `Runner.shared`, calls the closure it holds.
  private static func item(_ title: String, run: @escaping () -> Void) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(Runner.run(_:)), keyEquivalent: "")
    item.target = Runner.shared
    item.representedObject = run
    return item
  }

  /// Menu items' target, kept alive here: an item holds its target weakly.
  private final class Runner: NSObject {
    static let shared = Runner()

    @objc func run(_ sender: NSMenuItem) { (sender.representedObject as? () -> Void)?() }
  }
}
