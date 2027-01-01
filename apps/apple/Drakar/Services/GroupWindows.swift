import AppKit
import DrakarKit
import Foundation
import Observation
import SupportKit

/// The person's project groups, app-wide, kept in `UserDefaults` on this Mac.
@Observable
final class ProjectGroupStore {
  /// Another one only in a test, never the person's.
  static var shared = ProjectGroupStore()
  static let key = "drakar.projectGroups"

  private(set) var groups: GroupedProjects
  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = SupportDefaults.store) {
    self.defaults = defaults
    let data = defaults.data(forKey: Self.key)
    let read = data.flatMap(GroupedProjects.decode)
    // Unreadable: kept aside, or the next change would write over it for good.
    if let data, read == nil { defaults.set(data, forKey: Self.key + ".unreadable") }
    groups = read ?? GroupedProjects()
  }

  func update(_ change: (inout GroupedProjects) -> Void) {
    var next = groups
    change(&next)
    guard next != groups, let data = next.encoded else { return }
    groups = next
    defaults.set(data, forKey: Self.key)
  }
}

/// The group a project's window goes with: one of the person's, or those in none.
enum GroupSlot: Hashable {
  case group(UUID)
  case ungrouped
}

extension GroupedProjects {
  func slot(of member: Member) -> GroupSlot {
    group(of: member).map { .group($0.id) } ?? .ungrouped
  }
}

extension Project {
  var groupMember: GroupedProjects.Member {
    .init(folder: ProjectPath.normalize(folder), runner: runner)
  }

  var groupSlot: GroupSlot { ProjectGroupStore.shared.groups.slot(of: groupMember) }
}

extension WindowRoute {
  /// Nil for the picker.
  var groupMember: GroupedProjects.Member? {
    folder.map { .init(folder: ProjectPath.normalize($0), runner: runner) }
  }
}

extension GroupedProjects.Member {
  var route: WindowRoute {
    .project(URL(filePath: folder, directoryHint: .isDirectory), runner: runner)
  }

  var name: String { URL(filePath: folder).lastPathComponent }
}

/// Which window a project of a group goes to. The projects of a group are the tabs of one
/// window, those in none share another; with no group made, windows open as they always did.
///
/// A window is a group's when most of its projects are: the person may drag any tab anywhere,
/// which moves the tab and not its project's group. A project goes to its group's window when
/// it is opened or put in the group, and never at launch, which brings windows back as they
/// were left.
@MainActor enum GroupWindows {
  /// Whether the person has made any group.
  static var isOn: Bool { !ProjectGroupStore.shared.groups.isEmpty }

  /// What a window shows; nil for Home.
  static func slot(of window: NSWindow) -> GroupSlot? {
    OpenSessions.shared.projects.values.first { $0.workspace.window === window }?.groupSlot
  }

  /// The group most of `slots` are of, the first met on a tie; nil with no project among them.
  static func majority(_ slots: [GroupSlot?]) -> GroupSlot? {
    let slots = slots.compactMap(\.self)
    let counts = Dictionary(grouping: slots, by: \.self).mapValues(\.count)
    guard let most = counts.values.max() else { return nil }
    return slots.first { counts[$0] == most }
  }

  /// The window the projects of `slot` are in, `moving` left out: the first of `windows`, the
  /// frontmost first; nil when none is mostly theirs.
  static func host(
    for slot: GroupSlot, moving: NSWindow? = nil, among windows: [NSWindow]? = nil,
    slotOf: @MainActor (NSWindow) -> GroupSlot? = slot(of:)
  ) -> NSWindow? {
    (windows ?? WindowTabs.frontToBack).first { window in
      let tabs = (window.tabbedWindows ?? [window]).filter { $0 !== moving }
      return window !== moving && majority(tabs.map(slotOf)) == slot
    }
  }

  /// Whether `window` and its tabs all show Home: any project may open there.
  static func isHome(_ window: NSWindow) -> Bool {
    (window.tabbedWindows ?? [window]).allSatisfy { slot(of: $0) == nil }
  }

  /// Where a project's window goes.
  enum Destination: Equatable {
    case stays
    case joins(NSWindow)
    case alone
  }

  /// Where `window`, of `slot`, goes: to its group's window, or to one of its own when it is
  /// among others' projects. It stays in a window that is its group's, and, when the group has
  /// none, by itself or beside Home.
  static func destination(
    of window: NSWindow, slot: GroupSlot, among windows: [NSWindow]? = nil,
    slotOf: @MainActor (NSWindow) -> GroupSlot? = slot(of:)
  ) -> Destination {
    let others = (window.tabbedWindows ?? []).filter { $0 !== window }
    let theirs = majority(others.map(slotOf))
    if theirs == slot { return .stays }
    if let host = host(for: slot, moving: window, among: windows, slotOf: slotOf) {
      return .joins(host)
    }
    return theirs == nil ? .stays : .alone
  }

  /// `window`'s project goes to its `destination`. Followed when it has the keys or
  /// `following`, as one just picked on Home is; left behind otherwise, with the window in
  /// front still in front.
  static func settle(_ window: NSWindow, following: Bool = false) {
    guard isOn, let slot = slot(of: window) else { return }
    if window.attachedSheet != nil {
      // A sheet does not follow its window to another's tabs: once it is gone, asked again.
      afterSheet(of: window) { settle(window, following: following) }
      return
    }
    let host: NSWindow?
    switch destination(of: window, slot: slot) {
    case .stays: return
    case .joins(let window): host = window
    case .alone: host = nil
    }
    let key = NSApp.keyWindow.map { $0.sheetParent ?? $0 }
    WindowTabs.move(window, to: host)
    (following ? window : key)?.makeKeyAndOrderFront(nil)
  }

  private static func afterSheet(of window: NSWindow, _ run: @escaping @MainActor () -> Void) {
    Task { [weak window] in
      while let window, window.attachedSheet != nil {
        try? await Task.sleep(for: .milliseconds(200))
      }
      if window != nil { run() }
    }
  }

  /// A window opened for an agent, already behind the others: a tab of its group's window
  /// when there is one, which goes on showing what it does. The keys stay where they are.
  static func settleBehind(_ window: NSWindow) {
    guard isOn, let slot = slot(of: window), slot != .ungrouped,
      case .joins(let host) = destination(of: window, slot: slot)
    else { return }
    let shown = host.tabGroup?.selectedWindow ?? host
    let key = NSApp.keyWindow
    WindowTabs.move(window, to: host)
    if let group = host.tabGroup, group.selectedWindow !== shown { group.selectedWindow = shown }
    if let key, key !== window, NSApp.keyWindow !== key, key.isVisible { key.makeKey() }
  }

  /// Move to Group: `member` in the group `id`, or in none, its tab going along.
  static func assign(_ member: GroupedProjects.Member, to id: UUID?) {
    ProjectGroupStore.shared.update { $0.assign(member, to: id) }
    if let window = OpenSessions.shared.window(for: member.route) { settle(window) }
  }

  // MARK: Going from one to another

  /// The groups with a project open, in the menus' order, those in none last. By the projects
  /// and not their windows, which no view hears of: each has one a moment after it opens.
  static var open: [GroupSlot] {
    let shown = Set(OpenSessions.shared.projects.values.map(\.groupSlot))
    let slots = ProjectGroupStore.shared.groups.groups.map { GroupSlot.group($0.id) }
    return (slots + [.ungrouped]).filter(shown.contains)
  }

  /// The tab to show for `slot`: the one its window shows, when it is one of its own; else one
  /// of its own there, or wherever they are among others'.
  static func tab(
    for slot: GroupSlot, among windows: [NSWindow]? = nil,
    slotOf: @MainActor (NSWindow) -> GroupSlot? = slot(of:)
  ) -> NSWindow? {
    let windows = windows ?? WindowTabs.frontToBack
    guard let host = host(for: slot, among: windows, slotOf: slotOf) else {
      return windows.first { slotOf($0) == slot }
    }
    let shown = host.tabGroup?.selectedWindow ?? host
    if slotOf(shown) == slot { return shown }
    return (host.tabbedWindows ?? [host]).first { slotOf($0) == slot }
  }

  /// A group's window comes forward.
  static func show(_ slot: GroupSlot) {
    tab(for: slot)?.makeKeyAndOrderFront(nil)
  }

  /// Window › Show Previous/Next Group: the group `step` places from the key window's, going
  /// round.
  static func show(_ step: Int) {
    let open = open
    guard !open.isEmpty else { return }
    let current = NSApp.keyWindow.flatMap { window in
      slot(of: window) ?? majority((window.tabbedWindows ?? []).map(slot(of:)))
    }
    guard let index = current.flatMap(open.firstIndex(of:)) else { return show(open[0]) }
    guard open.count > 1 else { return }
    show(open[OpenSessions.wrapped(index + step, count: open.count)])
  }
}
