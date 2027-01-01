import AppKit
import SupportKitTestHost
import Testing

@testable import Drakar

/// Which window a project of a group goes to.
@MainActor
@Suite("The windows of project groups")
struct GroupWindowsTests {
  private let work = GroupSlot.group(UUID())
  private let store = GroupSlot.group(UUID())

  private func tabs(_ count: Int) -> [NSWindow] {
    let windows = (0..<count).map { _ in
      HostedWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
        styleMask: [.titled, .resizable]) as NSWindow
    }
    for (previous, window) in zip(windows, windows.dropFirst()) {
      previous.addTabbedWindow(window, ordered: .above)
    }
    return windows
  }

  @Test func aWindowIsItsMostProjectsGroups() {
    #expect(GroupWindows.majority([store, work, nil, work]) == work)
    #expect(GroupWindows.majority([nil, store, work]) == store)
    #expect(GroupWindows.majority([nil, nil]) == nil)
    #expect(GroupWindows.majority([]) == nil)
  }

  @Test func aProjectGoesToItsGroupsWindow() {
    let (apps, rgis, home) = (tabs(2), tabs(2), tabs(1))
    let slots: [ObjectIdentifier: GroupSlot] = [
      ObjectIdentifier(apps[0]): store, ObjectIdentifier(apps[1]): store,
      ObjectIdentifier(rgis[0]): work, ObjectIdentifier(rgis[1]): work,
    ]
    func host(_ slot: GroupSlot, among: [NSWindow]) -> NSWindow? {
      GroupWindows.host(for: slot, among: among) { slots[ObjectIdentifier($0)] }
    }
    #expect(host(work, among: [home[0], apps[0], rgis[0]]) === rgis[0])
    #expect(host(.ungrouped, among: [home[0], apps[0], rgis[0]]) == nil)
    // Moving away, it does not count for the window it is in.
    let pair = tabs(2)
    let mixed: [ObjectIdentifier: GroupSlot] = [
      ObjectIdentifier(pair[0]): store, ObjectIdentifier(pair[1]): work,
    ]
    #expect(
      GroupWindows.host(for: store, moving: pair[0], among: pair) {
        mixed[ObjectIdentifier($0)]
      } == nil)
  }

  @Test func whereAWindowGoes() {
    let (pair, rgis, homes, alone) = (tabs(2), tabs(1), tabs(2), tabs(1))
    var slots: [ObjectIdentifier: GroupSlot] = [
      ObjectIdentifier(pair[0]): store, ObjectIdentifier(pair[1]): store,
      ObjectIdentifier(rgis[0]): work, ObjectIdentifier(homes[0]): work,
      ObjectIdentifier(alone[0]): work,
    ]
    func goes(_ window: NSWindow, _ slot: GroupSlot, among: [NSWindow])
      -> GroupWindows.Destination
    {
      GroupWindows.destination(of: window, slot: slot, among: among) {
        slots[ObjectIdentifier($0)]
      }
    }
    #expect(goes(pair[0], store, among: pair + rgis) == .stays)
    // Beside Home only: its group's window all the same, and there with none.
    #expect(goes(homes[0], work, among: homes + rgis) == .joins(rgis[0]))
    #expect(goes(homes[0], work, among: homes + pair) == .stays)
    // By itself, it does not go to a window on Home.
    slots[ObjectIdentifier(homes[0])] = nil
    #expect(goes(alone[0], work, among: alone + [homes[1]]) == .stays)
    // Among others' projects.
    slots[ObjectIdentifier(pair[0])] = work
    #expect(goes(pair[0], work, among: pair) == .alone)
    #expect(goes(pair[0], work, among: pair + rgis) == .joins(rgis[0]))
  }

  /// A group's projects can all be in another group's window: still there to be shown.
  @Test func aGroupIsShownByATabOfItsOwn() {
    let mixed = tabs(3)
    let slots: [ObjectIdentifier: GroupSlot] = [
      ObjectIdentifier(mixed[0]): store, ObjectIdentifier(mixed[1]): store,
      ObjectIdentifier(mixed[2]): work,
    ]
    func tab(_ slot: GroupSlot) -> NSWindow? {
      GroupWindows.tab(for: slot, among: mixed) { slots[ObjectIdentifier($0)] }
    }
    mixed[0].tabGroup?.selectedWindow = mixed[1]
    #expect(tab(store) === mixed[1])
    #expect(tab(work) === mixed[2])
    mixed[0].tabGroup?.selectedWindow = mixed[2]
    #expect(tab(store) === mixed[0])
    #expect(tab(.ungrouped) == nil)
  }

  // MARK: With projects and a store

  /// `count` projects, each the tab of one window, with a group store of their own. The
  /// shared one is put back after: nothing here may await.
  private func withProjects(
    _ count: Int, _ body: ([Project], [NSWindow]) throws -> Void
  ) throws {
    let suite = ScratchDefaults.name()
    let root = FileManager.default.temporaryDirectory.appending(
      path: suite, directoryHint: .isDirectory)
    let before = ProjectGroupStore.shared
    ProjectGroupStore.shared = ProjectGroupStore(
      defaults: try #require(UserDefaults(suiteName: suite)))
    let ids = (0..<count).map { _ in UUID() }
    defer {
      for id in ids { OpenSessions.shared.unregister(window: id) }
      ProjectGroupStore.shared = before
      ScratchDefaults.discard(suite)
      try? FileManager.default.removeItem(at: root)
    }
    let windows = tabs(count)
    let projects = try ids.indices.map { index in
      let folder = root.appending(path: "p\(index)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let project = Project(folder: folder)
      project.workspace.window = windows[index]
      WindowTabs.adopt(windows[index])
      OpenSessions.shared.register(project, window: ids[index])
      return project
    }
    try body(projects, windows)
  }

  private func group(_ name: String) -> UUID {
    var made: UUID?
    ProjectGroupStore.shared.update { made = $0.add(named: name)?.id }
    return made!
  }

  @Test func moveToGroupTakesTheTabAlong() throws {
    try withProjects(4) { projects, windows in
      let rgis = group("RGIS")
      GroupWindows.assign(projects[0].groupMember, to: rgis)
      #expect(windows[0].tabbedWindows?.contains(windows[1]) != true)
      #expect(windows[1].tabbedWindows == Array(windows[1...]))
      GroupWindows.assign(projects[2].groupMember, to: rgis)
      #expect(windows[0].tabbedWindows == [windows[0], windows[2]])
      #expect(windows[1].tabbedWindows == [windows[1], windows[3]])
      #expect(GroupWindows.open == [.group(rgis), .ungrouped])
      // Out of it again: back with those in none.
      GroupWindows.assign(projects[2].groupMember, to: nil)
      #expect(windows[1].tabbedWindows == [windows[1], windows[3], windows[2]])
    }
  }

  /// An agent's project joins its group without changing what that window shows.
  @Test func anAgentsWindowJoinsBehind() throws {
    try withProjects(3) { projects, windows in
      let rgis = group("RGIS")
      GroupWindows.assign(projects[0].groupMember, to: rgis)
      GroupWindows.assign(projects[1].groupMember, to: rgis)
      windows[0].tabGroup?.selectedWindow = windows[0]
      ProjectGroupStore.shared.update { $0.assign(projects[2].groupMember, to: rgis) }
      GroupWindows.settleBehind(windows[2])
      #expect(windows[0].tabbedWindows == windows)
      #expect(windows[0].tabGroup?.selectedWindow === windows[0])
    }
  }

  @Test func nextProjectAndTheCountsKeepToTheGroup() throws {
    try withProjects(3) { projects, _ in
      #expect(Project.attentionInAnyProject(from: nil).byGroup.isEmpty)
      let rgis = group("RGIS")
      for project in [projects[0], projects[2]] {
        GroupWindows.assign(project.groupMember, to: rgis)
      }
      #expect(OpenSessions.shared.project(1, from: projects[0]) === projects[2])
      #expect(OpenSessions.shared.project(1, from: projects[2]) === projects[0])
      let ring = [(0, Urgency.question), (1, .permission), (2, .question), (0, .offer)].map {
        (
          project: projects[$0.0],
          row: Project.AttentionRow(
            stop: .row(projects[$0.0].newSession()), level: $0.1, isUnread: false,
            isSelected: false)
        )
      }
      let answer = Project.attentionSummary(ring)
      // An offer marks its row and is counted nowhere.
      #expect(answer.byGroup == [.group(rgis): 2, .ungrouped: 1])
      #expect(answer.waiting == 3)
    }
  }

  @Test func aClosedWindowIsJoinedByNothing() throws {
    try withProjects(2) { _, windows in
      #expect(WindowTabs.frontToBack.contains(windows[0]))
      NotificationCenter.default.post(
        name: NSWindow.willCloseNotification, object: windows[0])
      #expect(!WindowTabs.frontToBack.contains(windows[0]))
      #expect(WindowTabs.frontToBack.contains(windows[1]))
    }
  }

  /// Groups this version cannot read are kept aside before anything is written over them.
  @Test func unreadableGroupsAreKept() throws {
    let suite = ScratchDefaults.name()
    defer { ScratchDefaults.discard(suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let data = Data("{".utf8)
    defaults.set(data, forKey: ProjectGroupStore.key)
    let store = ProjectGroupStore(defaults: defaults)
    #expect(store.groups.isEmpty)
    store.update { _ = $0.add(named: "RGIS") }
    #expect(defaults.data(forKey: ProjectGroupStore.key + ".unreadable") == data)
    #expect(ProjectGroupStore(defaults: defaults).groups.groups.map(\.name) == ["RGIS"])
  }
}
