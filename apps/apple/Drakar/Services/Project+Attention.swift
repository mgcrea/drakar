import AppKit
import DrakarKit
import Foundation

// MARK: - Next Session Needing You

extension Project {
  /// A row Next Session Needing You can go to: one of the window's own, or a session listed
  /// elsewhere.
  enum Stop {
    case row(ProjectSession)
    case elsewhere(SessionSummary)

    var item: ProjectSession? {
      if case .row(let item) = self { item } else { nil }
    }
  }

  /// A row Next Session Needing You weighs: how much it wants the person, whether it is
  /// unread, and whether it is the window's shown tab.
  struct AttentionRow {
    let stop: Stop
    let level: Urgency?
    let isUnread: Bool
    let isSelected: Bool

    /// The session it is, to meet it once when two windows list it.
    var sessionID: String? {
      switch stop {
      case .row(let item): item.sessionID
      case .elsewhere(let summary): summary.sessionID
      }
    }
  }

  /// The window's tabs in their order, the preview among them, then those listed elsewhere
  /// as the sidebar sorts them unless `ownRowsOnly`. A preview watching a session elsewhere
  /// wants what that session does.
  func attentionRows(ownRowsOnly: Bool) -> [AttentionRow] {
    let elsewhere = ownRowsOnly ? [] : listedGroups.elsewhere.filter { $0.live != nil }
    let tabbed = Set(tabs.compactMap(\.sessionID))
    var rows: [AttentionRow] = tabs.map { item in
      let watched =
        item.isWatching ? elsewhere.first { $0.sessionID == item.sessionID } : nil
      let level = item.urgency ?? watched.flatMap { urgency(of: $0) }
      return AttentionRow(
        stop: .row(item), level: level, isUnread: item.isUnread, isSelected: item.id == selectedID)
    }
    for summary in elsewhere where !tabbed.contains(summary.sessionID) {
      rows.append(
        AttentionRow(
          stop: .elsewhere(summary), level: urgency(of: summary), isUnread: false,
          isSelected: false))
    }
    return rows
  }

  /// The first of `ring` at the most urgent level that counts, else the first unread.
  static func first<Row>(in ring: [Row], _ row: (Row) -> AttentionRow) -> Row? {
    for level in Urgency.allCases.reversed() where AttentionChoice.isOn(level, .counts) {
      if let found = ring.first(where: { row($0).level == level }) { return found }
    }
    return ring.first { row($0).isUnread }
  }

  /// The next tab after the selected one that wants the person (`attentionRows`): the most
  /// urgent level that counts first, then unread, wrapping. Never the selected tab.
  func nextNeedingAttention(ownRowsOnly: Bool = false) -> Stop? {
    let rows = attentionRows(ownRowsOnly: ownRowsOnly)
    let start = rows.firstIndex { $0.isSelected } ?? -1
    return Self.first(in: Array(rows[(start + 1)...] + rows[..<max(start, 0)]), \.self)?.stop
  }

  /// A stop in one of the project windows.
  struct Destination {
    let project: Project
    let stop: Stop

    /// Shown as a click on it shows it, its window brought forward when it is not the key one.
    func show() {
      project.show(stop)
      if let window = project.workspace.window, !window.isKeyWindow {
        window.makeKeyAndOrderFront(nil)
      }
    }
  }

  /// Every project window's rows as one ring, starting after this window's shown tab: the
  /// rest of this window's, then the other windows' in their order (`OpenSessions.ordered`)
  /// from the one after this, wrapping, then this window's before the shown tab, which is
  /// never in it. A session two windows list is met once, in the first.
  ///
  /// From Home (`origin` nil), which shows no session: every window's, in their order.
  static func attentionRing(from origin: Project?, ownRowsOnly: Bool)
    -> [(project: Project, row: AttentionRow)]
  {
    attentionRing(from: origin, projects: OpenSessions.shared.ordered) {
      $0.attentionRows(ownRowsOnly: ownRowsOnly)
    }
  }

  private static func attentionRing(
    from origin: Project?, projects: [Project], rows: (Project) -> [AttentionRow]
  ) -> [(project: Project, row: AttentionRow)] {
    let mine = origin.map(rows) ?? []
    let start = mine.firstIndex { $0.isSelected } ?? -1
    let others: [Project] =
      if let index = projects.firstIndex(where: { $0 === origin }) {
        Array(projects[(index + 1)...] + projects[..<index])
      } else {
        projects
      }
    var ring: [(project: Project, row: AttentionRow)] = []
    if let origin { ring += mine[(start + 1)...].map { (project: origin, row: $0) } }
    for other in others {
      ring += rows(other).map { (project: other, row: $0) }
    }
    if let origin { ring += mine[..<max(start, 0)].map { (project: origin, row: $0) } }
    var seen: Set<String> = []
    return ring.filter { entry in
      guard let id = entry.row.sessionID else { return true }
      return seen.insert(id).inserted
    }
  }

  /// Next Session Needing You across every project window: the most urgent level that counts
  /// first, wherever it is, then unread, in `attentionRing`'s order.
  func nextNeedingAttentionInAnyProject(ownRowsOnly: Bool = false) -> Destination? {
    Self.first(in: Self.attentionRing(from: self, ownRowsOnly: ownRowsOnly), \.row).map {
      Destination(project: $0.project, stop: $0.row.stop)
    }
  }

  /// The sessions besides the shown one, in any project window, at a level that counts.
  var waitingInAnyProject: Int { Self.attentionInAnyProject(from: self).waiting }

  /// `nextNeedingAttentionInAnyProject` and `waitingInAnyProject` from one reading of every
  /// window, for `anyProjectAttention`; `origin` nil for Home's.
  static func attentionInAnyProject(from origin: Project?)
    -> (next: Destination?, waiting: Int, byGroup: [GroupSlot: Int])
  {
    attentionSummary(attentionRing(from: origin, ownRowsOnly: false))
  }

  /// Read each project's rows once per refresh, even when several windows need them.
  static func attentionSummaries(for origins: [Project?])
    -> [(hasNext: Bool, waiting: Int, byGroup: [GroupSlot: Int])]
  {
    let projects = OpenSessions.shared.ordered
    var cache: [ObjectIdentifier: [AttentionRow]] = [:]
    return origins.map { origin in
      let ring = attentionRing(from: origin, projects: projects) { project in
        let key = ObjectIdentifier(project)
        if let rows = cache[key] { return rows }
        let rows = project.attentionRows(ownRowsOnly: false)
        cache[key] = rows
        return rows
      }
      let answer = attentionSummary(ring)
      return (answer.next != nil, answer.waiting, answer.byGroup)
    }
  }

  static func attentionSummary(_ ring: [(project: Project, row: AttentionRow)])
    -> (next: Destination?, waiting: Int, byGroup: [GroupSlot: Int])
  {
    let counts = { AttentionChoice.isOn($0, .counts) }
    let next = first(in: ring, \.row).map {
      Destination(project: $0.project, stop: $0.row.stop)
    }
    guard GroupWindows.isOn else {
      return (next, ring.count { $0.row.level.map(counts) ?? false }, [:])
    }
    var waiting: [ObjectIdentifier: (project: Project, count: Int)] = [:]
    for (project, row) in ring where row.level.map(counts) ?? false {
      waiting[ObjectIdentifier(project), default: (project, 0)].count += 1
    }
    var byGroup: [GroupSlot: Int] = [:]
    for (project, count) in waiting.values { byGroup[project.groupSlot, default: 0] += count }
    return (next, byGroup.values.reduce(0, +), byGroup)
  }

  func show(_ stop: Stop) {
    switch stop {
    case .row(let item): select(item)
    case .elsewhere(let summary): openElsewhere(summary)
    }
  }
}
