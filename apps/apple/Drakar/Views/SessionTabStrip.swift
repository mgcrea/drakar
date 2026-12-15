import AppKit
import DrakarKit
import SwiftUI
import UniformTypeIdentifiers

/// What a tab's mark says, one thing at a time, the most pressing first (session tabs spec,
/// The strip).
nonisolated enum TabStatus: Equatable {
  /// A permission, an MCP server's question, or a closing ask at a level that counts.
  case needsYou
  /// A turn running.
  case working
  /// No turn running, but a task in the background, whose report starts the next.
  case background
  /// A usage limit refused its last request, until it resets.
  case limited
  /// Finished while another tab was shown.
  case unread
  case none

  /// Read from the session's status, which changes with what the session does and not with
  /// each token, and from the row's own state: a tab is not redrawn while text streams in.
  @MainActor static func of(_ item: ProjectSession) -> TabStatus {
    let status = item.session.status
    let counts = item.urgency.map { AttentionChoice.isOn($0, .counts) } ?? false
    if counts || status.isWaitingOnPerson { return .needsYou }
    if status.isRunning { return .working }
    if item.usageLimit != nil { return .limited }
    if !status.backgroundWork.isEmpty { return .background }
    return item.isUnread ? .unread : .none
  }
}

/// The window's sessions as tabs over the session pane, in the window's own order, which
/// only a drag changes. Each tab is its own small view, compared by value, so that what one
/// session does redraws its tab alone. With the keys, ← and → show the tab beside, Esc
/// clears the marks and ⌘A marks every tab; `FocusedPane.sessions` is the strip.
struct SessionTabStrip: View {
  let project: Project
  @FocusState private var isFocused: Bool
  /// Files are over the strip: dropped, they open a new session after the last tab.
  @State private var isDropTargeted = false

  nonisolated static let spacing: CGFloat = 2
  nonisolated static let inset: CGFloat = 6
  nonisolated static let minWidth: CGFloat = 120
  nonisolated static let maxWidth: CGFloat = 220
  nonisolated static let newButtonWidth: CGFloat = 24

  var body: some View {
    // None over an empty window: "No session" alone, as before tabs.
    if !project.tabs.isEmpty {
      VStack(spacing: 0) {
        strip
        Divider()
      }
    }
  }

  private var strip: some View {
    let tabs = project.visibleTabs
    let count = tabs.count
    return TabStripLayout(count: count) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: Self.spacing) {
            ForEach(tabs) { item in
              SessionTabCell(
                item: item, project: project, isSelected: item.id == project.selectedID,
                isMarked: project.marked.contains(item.id)
              )
              .containerRelativeFrame(.horizontal) { length, _ in
                let badges =
                  (item.session.status.agents.hasAgents ? 1 : 0)
                  + (!item.session.status.startedSessions.isEmpty || !item.reviews.isEmpty ? 1 : 0)
                return max(
                  Self.cellWidth(in: length, count: count), Self.minWidth + CGFloat(badges) * 50)
              }
              .id(item.id)
            }
          }
          .padding(.vertical, 3)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onChange(of: project.selectedID, initial: true) { _, id in
          guard let id else { return }
          withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(id) }
        }
      }
      // The "+" and the empty space past it: files dropped there open a new session at the
      // end, and a tab dropped there goes last. Over the tabs, files do nothing.
      // The drop sits behind the button, on a layer of its own: wrapped around the button,
      // it would lend the button its frame for accessibility.
      HStack(spacing: 0) {
        NewSessionTabButton(project: project)
        Spacer(minLength: 0)
      }
      .frame(maxHeight: .infinity)
      .background {
        Color.clear
          .contentShape(Rectangle())
          .onDrop(
            of: [.utf8PlainText] + AttachmentIntake.dropTypes,
            delegate: NewSessionDropDelegate(
              project: project, isTargeted: $isDropTargeted, index: { project.tabs.count },
              moveTab: { Self.drop([$0], onto: nil, in: project) })
          )
          .accessibilityHidden(true)
      }
      .overlay { NewSessionDropHighlight(isTargeted: isDropTargeted).padding(.vertical, 3) }
    }
    .contentShape(Rectangle())
    // Dropped between or beside the tabs: the tab goes to the end.
    .dropDestination(for: String.self) { ids, _ in Self.drop(ids, onto: nil, in: project) }
    .focusable()
    .focused($isFocused)
    .focusEffectDisabled()
    // The strip had the keys at the last quit: it takes them back.
    .onAppear { if project.claimsRestoredFocus(.sessions) { isFocused = true } }
    .onChange(of: isFocused) { _, focused in
      if focused { project.workspace.focusedPane = .sessions }
    }
    .onKeyPress(.leftArrow) { step(-1) }
    .onKeyPress(.rightArrow) { step(1) }
    .onKeyPress(.escape) {
      guard !project.marked.isEmpty else { return .ignored }
      project.clearMarks()
      return .handled
    }
    .onKeyPress(characters: ["a"]) { press in
      guard press.modifiers == .command else { return .ignored }
      project.markAll(inStrip: true)
      return .handled
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Sessions")
    .accessibilityIdentifier("sessions.tabs")
  }

  private func step(_ offset: Int) -> KeyPress.Result {
    project.step(offset, wrapping: false, focusingComposer: false) ? .handled : .ignored
  }

  /// Each tab's width: the strip shared out among the tabs (leaving room for the trailing +
  /// button), down to `minWidth`, past which the strip scrolls; never wider than `maxWidth`.
  nonisolated static func tabWidth(in length: CGFloat, count: Int) -> CGFloat {
    let available = length - inset * 2 - spacing - newButtonWidth
    return cellWidth(in: available, count: count)
  }

  /// Each tab's width inside the tabs' scroll view of width `length` (no outer insets or +
  /// button).
  nonisolated static func cellWidth(in length: CGFloat, count: Int) -> CGFloat {
    let count = max(count, 1)
    let gaps = spacing * CGFloat(count - 1)
    return min(maxWidth, max(minWidth, (length - gaps) / CGFloat(count)))
  }

  /// The tabs' scroll view width inside a strip of width `length`: exactly the tabs' total width
  /// while they fit so the + button sits right beside the last tab, clamped to the available room
  /// once they overflow so the + button stays pinned at the trailing edge.
  nonisolated static func scrollWidth(
    in length: CGFloat, count: Int, buttonWidth: CGFloat = newButtonWidth
  ) -> CGFloat {
    let tabs = max(count, 1)
    let gaps = spacing * CGFloat(tabs - 1)
    let available = max(0, length - inset * 2 - spacing - buttonWidth)
    let tab = cellWidth(in: available, count: tabs)
    return min(available, tab * CGFloat(tabs) + gaps)
  }

  /// Opens a new session after the last tab, where the strip's + button sits.
  static func newSession(in project: Project, agent: AgentKind? = nil) {
    project.newSession(agent: agent, at: project.tabs.count)
  }

  /// A tab dragged onto `target` takes its place, whichever side it came from; onto none,
  /// past the last tab, it goes last. The place is the tab's final one, as `moveTab` counts.
  /// False for what is not one of the window's tabs: text dragged from elsewhere, or a tab of
  /// another window.
  @discardableResult static func drop(
    _ payload: [String], onto target: ProjectSession?, in project: Project
  ) -> Bool {
    let tabs = project.tabs
    guard let id = payload.first.flatMap(UUID.init(uuidString:)),
      tabs.contains(where: { $0.id == id })
    else { return false }
    let index = target.flatMap { target in tabs.firstIndex { $0.id == target.id } }
    project.moveTab(id, to: index ?? tabs.count - 1)
    return true
  }

  /// ⌘ marks one tab more or less, ⇧ a range; a plain click shows the tab.
  static func click(_ flags: NSEvent.ModifierFlags) -> Project.RowClick {
    if flags.contains(.command) { return .toggle }
    if flags.contains(.shift) { return .extend }
    return .plain
  }
}

/// Places the tabs' scroll view and the trailing + button on one line: the scroll view hugs the
/// tabs while they fit (so + sits right next to the last tab), and clamps to the available room
/// once they overflow (so + stays pinned at the trailing edge).
private struct TabStripLayout: Layout {
  let count: Int

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard subviews.count == 2 else { return .zero }
    let button = subviews[1].sizeThatFits(.unspecified)
    let scrollWidth = scrollWidth(for: proposal.width, buttonWidth: button.width)
    let scroll = subviews[0].sizeThatFits(ProposedViewSize(width: scrollWidth, height: nil))
    let width =
      proposal.width
      ?? (SessionTabStrip.inset * 2 + scrollWidth + SessionTabStrip.spacing + button.width)
    return CGSize(width: width, height: max(scroll.height, button.height + 6))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard subviews.count == 2 else { return }
    let button = subviews[1].sizeThatFits(.unspecified)
    let scrollWidth = scrollWidth(for: bounds.width, buttonWidth: button.width)
    let scrollX = bounds.minX + SessionTabStrip.inset
    subviews[0].place(
      at: CGPoint(x: scrollX, y: bounds.midY), anchor: .leading,
      proposal: ProposedViewSize(width: scrollWidth, height: bounds.height))
    // The button's place runs to the strip's end, so the room past "+" takes drops too.
    let buttonX = scrollX + scrollWidth + SessionTabStrip.spacing
    subviews[1].place(
      at: CGPoint(x: buttonX, y: bounds.midY), anchor: .leading,
      proposal: ProposedViewSize(
        width: max(button.width, bounds.maxX - SessionTabStrip.inset - buttonX),
        height: bounds.height))
  }

  private func scrollWidth(for totalWidth: CGFloat?, buttonWidth: CGFloat) -> CGFloat {
    guard let totalWidth else {
      let tabs = max(count, 1)
      return SessionTabStrip.maxWidth * CGFloat(tabs)
        + SessionTabStrip.spacing * CGFloat(tabs - 1)
    }
    return SessionTabStrip.scrollWidth(in: totalWidth, count: count, buttonWidth: buttonWidth)
  }
}

/// The + button beside the last session tab: starts a new session there, with ⌥-click for the
/// alternate agent and a right-click menu to pick any agent, matching the sidebar's button.
private struct NewSessionTabButton: View {
  let project: Project
  @AppStorage(PreferenceKey.defaultAgent) private var defaultAgentRaw = AgentKind.claude.rawValue
  @AppStorage(PreferenceKey.agentForFolder) private var agentPicks = ""
  @State private var isHovered = false

  private var defaultAgent: AgentKind {
    let _ = (defaultAgentRaw, agentPicks)
    return ClaudeChoice.agent(forNewSessionIn: project.folder)
  }

  var body: some View {
    Button {
      let other = project.runner == nil && NSEvent.modifierFlags.contains(.option)
      SessionTabStrip.newSession(in: project, agent: other ? defaultAgent.other : nil)
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(isHovered ? .primary : .secondary)
        .frame(width: SessionTabStrip.newButtonWidth, height: 24)
        .background(
          RoundedRectangle(cornerRadius: SessionTab.radius)
            .fill(isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear))
        )
        .contentShape(RoundedRectangle(cornerRadius: SessionTab.radius))
    }
    .buttonStyle(.plain)
    .hoverTracked { isHovered = $0 }
    .help(helpText)
    .contextMenu {
      if project.runner == nil {
        ForEach(AgentKind.allCases, id: \.self) { agent in
          Button("New \(agent.name) Session") {
            SessionTabStrip.newSession(in: project, agent: agent)
          }
        }
      }
    }
    .accessibilityLabel("New Session")
    .accessibilityIdentifier("sessions.tabs.new")
  }

  private var helpText: String {
    guard project.runner == nil else { return String(localized: "New session (⌘T)") }
    return String(
      localized:
        "New \(defaultAgent.name) session (⌘T); ⌥-click for \(defaultAgent.other.name) (⌃⌘N)")
  }
}

/// One tab as the strip lays it out: its values read from its session, where the strip
/// does not read them, and what a click, a drag or a right-click on it does.
private struct SessionTabCell: View {
  let item: ProjectSession
  let project: Project
  let isSelected: Bool
  let isMarked: Bool
  @State private var isTargeted = false

  var body: some View {
    let parent = project.parent(of: item)
    SessionTab(
      title: item.displayTitle, status: TabStatus.of(item), agent: item.session.agent,
      isSelected: isSelected, isMarked: isMarked, isPreview: item.isWatching,
      parent: parent?.line, tooltip: tooltip(parent: parent), select: clicked,
      close: { TabClosing.request(item, in: project) },
      group: ChildTabGroup(project: project, parent: item),
      native: ChildTabGroup(nativeAgentsOf: item, in: project)
    )
    .equatable()
    .overlay {
      if isTargeted {
        RoundedRectangle(cornerRadius: SessionTab.radius)
          .strokeBorder(Theme.accent, lineWidth: 1.5)
      }
    }
    .draggable(item.id.uuidString)
    .dropDestination(for: String.self) { ids, _ in
      SessionTabStrip.drop(ids, onto: item, in: project)
    } isTargeted: {
      isTargeted = $0
    }
    .contextMenu { SessionMenu(item: item, project: project) }
    .accessibilityIdentifier("sessions.tab.\(item.sessionID ?? item.id.uuidString)")
  }

  /// A plain click shows the tab and hands the keys to its composer, as a row's did; ⌘ and
  /// ⇧ mark. A double click on the preview keeps it as a tab of the window's own.
  private func clicked() {
    let event = NSApp.currentEvent
    let click = SessionTabStrip.click(event?.modifierFlags ?? NSEvent.modifierFlags)
    if click == .plain, item.isWatching, (event?.clickCount ?? 1) >= 2 {
      project.promote(item)
      return
    }
    project.click(item, click, inStrip: true)
  }

  /// What the row showed that the tab has no room for: the name in full, the session that
  /// set it going, what it is doing or wants, its account when not the window's, the
  /// subfolder it runs in.
  private func tooltip(parent: SessionParent?) -> String {
    let session = item.session
    var lines = [item.displayTitle]
    if let parent { lines.append(parent.line) }
    lines.append(item.wants ?? item.limitLine ?? item.stopReason ?? RowState(item).label)
    if session.features.showsAccount, !session.isOnRunner, project.runner == nil,
      let account = session.effectiveAccount,
      account.key != AccountStore.shared.windowAccount(for: project.folder).key
    {
      lines.append(AccountStore.shared.profile(for: account).name)
    }
    if let subfolder = ProjectPath.child(
      of: session.folder.path(percentEncoded: false),
      below: project.folder.path(percentEncoded: false))
    {
      lines.append(subfolder)
    }
    return lines.joined(separator: "\n")
  }
}

/// A session's tab: its mark, its name, and a × on hover and on the selected tab. Equal
/// whatever its closures, so that the strip redraws a tab only when what it shows changes.
struct SessionTab: View, Equatable {
  let title: String
  let status: TabStatus
  let agent: AgentKind
  let isSelected: Bool
  let isMarked: Bool
  /// The window's one preview tab: its name in italics, replaced by the next row opened.
  let isPreview: Bool
  /// Set going by another session, a reviewer or one started through the MCP server: what
  /// its tab says of it (`SessionParent.line`), behind a mark of its own.
  let parent: String?
  let tooltip: String
  let select: () -> Void
  let close: () -> Void
  var group: ChildTabGroup? = nil
  var native: ChildTabGroup? = nil
  @State private var showsNative = false
  @State private var showsChildren = false
  @State private var isHovered = false

  static let radius: CGFloat = 6

  nonisolated static func == (a: SessionTab, b: SessionTab) -> Bool {
    a.title == b.title && a.status == b.status && a.agent == b.agent
      && a.isSelected == b.isSelected && a.isMarked == b.isMarked && a.isPreview == b.isPreview
      && a.parent == b.parent && a.tooltip == b.tooltip && a.group == b.group
      && a.native == b.native
  }

  var body: some View {
    HStack(spacing: 5) {
      mark.frame(width: 10)
      if parent != nil {
        Image(systemName: "arrow.turn.down.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.tertiary)
      }
      AgentIcon(agent: agent)
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(agent.name)
        .accessibilityLabel(agent.name)
      Text(title)
        .lineLimit(1)
        .truncationMode(.middle)
        .italic(isPreview)
        .foregroundStyle(isSelected ? .primary : .secondary)
      Spacer(minLength: 0)
      if let native {
        Button {
          showsNative.toggle()
        } label: {
          native.badge
        }
        .buttonStyle(.borderless)
        .help(native.help)
        .popover(isPresented: $showsNative, arrowEdge: .bottom) {
          AgentMapPanel(
            session: native.parent.session,
            reveal: { call in
              showsNative = false
              native.project.select(native.parent)
              native.parent.reveal(call: call)
            })
        }
      }
      if let group {
        Button {
          showsChildren.toggle()
        } label: {
          group.badge
        }
        .buttonStyle(.borderless)
        .help(group.help)
        .popover(isPresented: $showsChildren, arrowEdge: .bottom) {
          ChildTabPopover(project: group.project, parent: group.parent)
        }
      }
      closeButton
    }
    .font(.callout)
    .padding(.leading, 8)
    .padding(.trailing, 4)
    .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
    .background(background)
    .contentShape(RoundedRectangle(cornerRadius: Self.radius))
    .hoverTracked { isHovered = $0 }
    .onTapGesture(perform: select)
    .help(tooltip)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(isSelected || isMarked ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, select)
    .accessibilityAction(named: "Close Tab", close)
    .accessibilityActions {
      if native != nil {
        Button("Show Subagents") { showsNative = true }
      }
      if group != nil {
        Button("Show Child Sessions") { showsChildren = true }
      }
    }
  }

  /// One mark at a time, in the sidebar rows' colours.
  @ViewBuilder private var mark: some View {
    switch status {
    case .needsYou:
      Circle().fill(Theme.accent).frame(width: 7, height: 7)
    case .working:
      Image(systemName: "circle.dotted")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(RowState.working.tint)
    case .background:
      Circle().strokeBorder(RowState.background.tint, lineWidth: 1.5).frame(width: 7, height: 7)
    case .limited:
      Circle().strokeBorder(RowState.limited.tint, lineWidth: 1.5).frame(width: 7, height: 7)
    case .unread:
      Circle().fill(.secondary).frame(width: 6, height: 6)
    case .none:
      Color.clear.frame(width: 7, height: 7)
    }
  }

  private var closeButton: some View {
    let shown = isSelected || isHovered
    return Button(action: close) {
      Image(systemName: "xmark")
        .font(.system(size: 9, weight: .semibold))
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .help("Close Tab")
    .opacity(shown ? 1 : 0)
    .allowsHitTesting(shown)
    .accessibilityHidden(true)
  }

  private var background: some View {
    RoundedRectangle(cornerRadius: Self.radius)
      .fill(
        isMarked
          ? AnyShapeStyle(Theme.accent.opacity(0.15))
          : isSelected
            ? AnyShapeStyle(.quaternary)
            : isHovered ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear))
  }

  private var accessibilityLabel: String {
    let state: String? =
      switch status {
      case .needsYou: String(localized: "Needs you")
      case .working: String(localized: "Working")
      case .background: String(localized: "Waiting on a background task")
      case .limited: RowState.limited.label
      case .unread: String(localized: "Unread")
      case .none: nil
      }
    return [title, agent.name, parent, state, native?.help, group?.help].compactMap(\.self).joined(
      separator: ", ")
  }
}
