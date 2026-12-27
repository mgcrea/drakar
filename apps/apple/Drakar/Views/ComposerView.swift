import DrakarKit
import SwiftUI

/// Where the prompt is written. Return sends. Shift-Return and Option-Return start a new line.
/// While a turn runs, Stop ends it, and what is typed is queued: sent now, taken when the CLI can.
///
/// A `/` at the start opens the commands it lists, narrowed as the name is typed: ↑ and ↓
/// move, Return runs the highlighted command, Tab fills it in for editing, and Esc closes
/// the list until the draft changes. A `/` starting a word further in, or one typed back at
/// the start of a written prompt, lists the skills where the agent runs them there
/// (`AgentFeatures.midPromptSkills`); Return and Tab write the name in, the rest of the
/// draft kept. Past the name, a command Drakar completes lists what it
/// takes (`/mcp reconnect ` the session's servers): Return runs the highlighted row, Tab
/// writes it in.
///
/// Between turns, the empty field shows the agent's guess at the next prompt in place of its
/// placeholder, as the extension's does; Tab writes it in, to send or edit.
///
/// The editor's open file or selection goes with the prompt, as the extension's
/// `attachOpenFile` does by default; a click on it leaves it out of this one. Selections
/// pinned with ⌥K go too, until a click takes one off.
struct ComposerView: View {
  @SessionValue var text: String
  @SessionValue var autoClose: Bool
  let canSend: Bool
  let isRunning: Bool
  var agentName = "Claude"
  /// Colours the focus ring and Send and Stop in the agent's own colour (`Theme.agentTint`);
  /// nil keeps the accent.
  var agent: AgentKind? = nil
  let context: EditorSelection?
  let pinned: [EditorSelection]
  let unpin: (EditorSelection) -> Void
  let send: (String, [EditorSelection]) -> Void
  let stop: () -> Void
  let sessionFolder: URL
  let projectFolder: URL
  /// Focused on appearing, unless the sidebar keeps the keys.
  var takesFocus = true
  /// What the skill at the start of the draft takes, shown above the field: a
  /// `TextField`'s placeholder only shows while it is empty.
  var hint: String? = nil
  /// A change asks for the focus: the inspector put a skill in the draft.
  var focusRequest = 0
  /// Called when the field takes the keys.
  var focused: () -> Void = {}
  /// The session's model and mode, on the toolbar under the field.
  var pills: SessionPills? = nil
  /// The team the session leads, after the model: nil where it can lead none.
  var team: Binding<UUID?>? = nil
  /// Review, after the model: nil where the session offers none.
  var review: ReviewControl? = nil
  /// Fork, after Review: nil where the session's agent forks nothing.
  var fork: ForkControl? = nil
  /// Remote Control, after Fork: nil where the session offers none.
  var remoteControl: RemoteControlControl? = nil
  /// ⇧Tab in the field: the next permission mode.
  var cycleMode: (() -> Void)? = nil
  /// What the `/` menu offers: the skills and the CLI's own commands.
  var commands: [SkillEntry] = []
  /// A `/` starting a word past the draft's start opens the menu too, on the skills.
  var midPromptSkills = false
  /// A command picked in the menu, and the draft with its name written in, for the caller.
  var pickCommand: (SkillEntry, String) -> Void = { _, _ in }
  var loadCommands: () -> Void = {}
  /// The rows for a draft whose command's argument is being written; nil for none.
  var completions: (String) -> [CommandCompletion]? = { _ in nil }
  /// Told of each change of the draft, to read what `completions` lists.
  var prepareCompletions: (String) -> Void = { _ in }
  /// The images and files going with the next prompt, shown as chips above the field.
  var attachments: [Attachment] = []
  /// Why the last things offered were not all attached.
  var attachmentNote: String? = nil
  var removeAttachment: (Attachment) -> Void = { _ in }
  /// Files or an image to attach: pasted, or picked with the +.
  var attach: ([AttachmentSource]) -> Void = { _ in }
  /// Several sessions are marked: what the prompt goes to, and how to unmark them.
  var broadcast: BroadcastChip? = nil
  /// The agent's guess at the next prompt (`AgentSession.suggestedPrompt`).
  var suggestion: String? = nil
  /// Where shortcuts bound to another agent go; nil where every shortcut runs here (a
  /// runner's session, prompts going to marked sessions).
  var shortcutAgents: ShortcutAgents? = nil

  @Preference(PreferenceKey.composerShortcuts) private var shortcutsData = Data()
  @Preference(PreferenceKey.favoriteComposerShortcut) private var toolbarPins = ""
  @Preference(PreferenceKey.showsRemoteControl) private var showsRemoteControl = false

  @State private var leavesContextOut = false
  /// The menu's row under the keyboard.
  @State private var highlighted = 0
  /// The completion row under the keyboard, by id: a read of the servers reorders the rows
  /// under the same draft, and the row picked stays the one Return runs. Nil for the first.
  @State private var highlightedCompletionID: String?
  /// The draft the menu was closed on with Esc; it opens again once the draft changes.
  @State private var menuClosedOn: String?
  @State private var pasteMonitor = PasteMonitor()
  /// The field editor's selection while the field has the keys, in UTF-16 units; nil until
  /// it is heard, when the caret is taken to be at the end.
  @State private var selection: NSRange?
  @State private var caretMonitor = CaretMonitor()
  /// Where the caret was when the field last let the keys go, with the draft it was in: a
  /// right-click on a reply takes the keys before Quote in Reply is picked.
  @State private var lastCaret: (offset: Int, draft: String)?
  @State private var shortcutMonitor = ComposerShortcutMonitor()
  @FocusState private var isFocused: Bool
  @Environment(\.colorScheme) private var colorScheme
  /// The tab, for dictation: its words go into this draft at the caret.
  @Environment(\.voiceSessionID) private var voiceSessionID

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 6) {
        if let broadcast {
          Button(action: broadcast.clear) {
            Label(broadcast.label, systemImage: "square.stack.3d.up")
              .font(.caption)
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(.tint.opacity(0.18), in: Capsule())
          }
          .buttonStyle(.plain)
          .help("Sent to every marked session. Click to unmark them.")
          .accessibilityIdentifier("composer.broadcast")
        }
        if autoClose {
          Button {
            autoClose = false
          } label: {
            Label("Closes tab after turn", systemImage: "xmark.circle")
              .font(.caption)
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(.quaternary.opacity(0.8), in: Capsule())
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .help("Closes this tab when the turn finishes cleanly. Click to keep it open.")
          .accessibilityIdentifier("composer.autoClose")
        }
        if let hint {
          Label(hint, systemImage: "text.cursor")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .help("What this skill takes after its name")
            .accessibilityIdentifier("composer.hint")
        }
        if !pinned.isEmpty || live != nil {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(pinned, id: \.self) { selection in
                PinnedChip(
                  label: selection.label,
                  unpin: { unpin(selection) },
                  note: Self.selectionNote(
                    selection, sessionFolder: sessionFolder, projectFolder: projectFolder))
              }
              if let live {
                ContextChip(
                  label: live.label, isIncluded: !leavesContextOut,
                  toggle: { leavesContextOut.toggle() },
                  note: Self.selectionNote(
                    live, sessionFolder: sessionFolder, projectFolder: projectFolder))
              }
            }
          }
        }
        if !attachments.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(attachments) { attachment in
                AttachmentChip(preview: attachment.preview) { removeAttachment(attachment) }
              }
            }
          }
          .accessibilityIdentifier("composer.attachments")
        }
        if let attachmentNote {
          Label(attachmentNote, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("composer.attachmentNote")
        }
        if !menu.isEmpty {
          CommandMenu(commands: menu, highlighted: highlighted, pick: choose)
        } else if !completionMenu.isEmpty {
          CompletionMenu(
            rows: completionMenu, highlighted: highlightedCompletionIndex, pick: complete)
        }
        field
      }
      .padding(.horizontal, 12)
      .padding(.top, 10)
      .padding(.bottom, 8)
      // A click anywhere above the toolbar types, as in the extension's box.
      .contentShape(Rectangle())
      .onTapGesture { isFocused = true }
      Divider().padding(.horizontal, 1)
      toolbar
    }
    // A card floating over the transcript's end, in its column: glass, so what scrolls under
    // it stays in sight, outlined in the accent while it has the keys.
    .glassEffect(.regular, in: .rect(cornerRadius: Self.radius))
    .overlay {
      RoundedRectangle(cornerRadius: Self.radius)
        .strokeBorder(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
    }
    .animation(.easeOut(duration: 0.12), value: isFocused)
    // Everything above that draws with `.tint` takes the agent's colour.
    .tint(agentTint?.fill)
    .environment(\.sendGlyph, agentTint?.glyph ?? .white)
    .frame(maxWidth: ConversationColumn.card)
    .padding(.horizontal, 16)
    .padding(.bottom, 8)
    .frame(maxWidth: .infinity)
    .onAppear { if takesFocus { isFocused = true } }
    .onChange(of: focusRequest) { isFocused = true }
    .onChange(of: isFocused) { _, focused in if focused { self.focused() } }
    // A new selection is attached again, whatever happened to the last one.
    .onChange(of: context) { leavesContextOut = false }
    // The caret moved to another `/word`: its list starts at the top.
    .onChange(of: token?.range.lowerBound) { highlighted = 0 }
    .onChange(of: text) {
      highlighted = 0
      highlightedCompletionID = nil
      if menuClosedOn != text { menuClosedOn = nil }
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { autoClose = false }
    }
    // As typed, on taking the keys, and as the rows change (a process becoming ready), what
    // they list is read.
    .task(id: CompletionKey(draft: text, rows: completionMenu.map(\.id))) {
      if isFocused { prepareCompletions(text) }
    }
    // The menu's list comes from a short probe, read once the first `/` is typed, anywhere a
    // name can start: a Codex prompt naming a skill needs its path. Here rather than around
    // the composer: what reads the draft there draws the whole pane again at each letter.
    .onChange(of: SlashCommand.mayName(in: text)) { _, typed in if typed { loadCommands() } }
    .onChange(of: needsShortcutCommands, initial: true) { _, needsCommands in
      if needsCommands { loadCommands() }
    }
    .onChange(of: boundSkillAgents, initial: true) { _, agents in
      for agent in agents { shortcutAgents?.load(agent) }
    }
    // ⌘V with files or a screenshot on the clipboard attaches them; text pastes as usual.
    .background(
      WindowReader {
        pasteMonitor.window = $0
        shortcutMonitor.window = $0
        caretMonitor.window = $0
      }
    )
    .background {
      ShortcutMonitorBinder(monitor: shortcutMonitor) { self.performShortcut($0) }
    }
    // Quote in Reply on a selection in this session's transcript lands here.
    .background(ReplyQuoteAnchor { quote($0) })
    // Dictation aimed at this session writes the draft at the caret, and may send it.
    .voiceComposer(
      session: voiceSessionID, isFocused: isFocused,
      // The selection, which the words replace as typing would; else the caret it last had.
      selection: {
        selection
          ?? lastCaret.flatMap { $0.draft == text ? NSRange(location: $0.offset, length: 0) : nil }
      },
      place: { offset, placed in
        lastCaret = (offset, placed)
        if isFocused { caretMonitor.place(at: offset, in: placed) }
      },
      submit: { submit(writesIn: false) },
      undo: { from, to in
        guard text == from else { return false }
        text = to
        return true
      }
    )
    .onAppear {
      pasteMonitor.install(attach)
      caretMonitor.install { range in if isFocused { selection = range } }
    }
    .onDisappear {
      pasteMonitor.remove()
      shortcutMonitor.remove()
      caretMonitor.remove()
    }
    .onChange(of: isFocused, initial: true) { _, focused in
      pasteMonitor.isActive = focused
      // Where the caret was as the keys went, for a quote taken from a reply.
      if !focused, let selection { lastCaret = (NSMaxRange(selection), text) }
      // A click that focuses the field moves the caret before the focus is told.
      selection = focused ? caretMonitor.current() : nil
    }
  }

  /// The `/name` the caret ends, while the field has the keys and nothing is selected. One
  /// past the draft's start only where the agent runs a skill named there.
  private var token: SlashCommand.Token? {
    guard isFocused, menuClosedOn != text else { return nil }
    var caret = text.endIndex
    if let selection {
      // A selection heard before the draft it belongs to converts to nothing.
      guard selection.length == 0, let range = Range(selection, in: text) else { return nil }
      caret = range.lowerBound
    }
    guard let token = SlashCommand.token(in: text, caret: caret),
      token.atStart || midPromptSkills
    else { return nil }
    return token
  }

  /// The commands the `/name` at the caret matches. Past the draft's start, the skills
  /// alone: the CLI runs its own commands (`/compact`, `/mcp`) only there.
  private var menu: [SkillEntry] {
    guard let token else { return [] }
    // An MCP server's prompt (`mcp__server__prompt`) is no skill the model can call either.
    let offered =
      token.atStart
      ? commands : commands.filter { !$0.isBuiltin && !$0.name.hasPrefix("mcp__") }
    return SlashCommand.matches(token.query, in: offered)
  }

  /// The draft is the `/name` alone: Return runs the highlighted command rather than
  /// writing it in.
  private var menuRuns: Bool {
    guard let token else { return false }
    return token.atStart && token.range.upperBound == text.endIndex
  }

  /// The rows past a command's name, while the field has the keys and no command is matched.
  private var completionMenu: [CommandCompletion] {
    guard isFocused, menuClosedOn != text, SlashCommand.query(in: text) == nil else {
      return []
    }
    return completions(text) ?? []
  }

  /// Where the highlighted row is now; the first when it went.
  private var highlightedCompletionIndex: Int {
    completionMenu.firstIndex { $0.id == highlightedCompletionID } ?? 0
  }

  /// The highlighted row, unless it only says something.
  private var highlightedCompletion: CommandCompletion? {
    let rows = completionMenu
    let index = highlightedCompletionIndex
    guard rows.indices.contains(index), rows[index].isEnabled else { return nil }
    return rows[index]
  }

  /// Puts `block` (a quote from a reply) in the draft after the caret's line, the draft
  /// kept, and gives the field the keys with the caret under the quote.
  private func quote(_ block: String) {
    let caret =
      selection.map(NSMaxRange) ?? lastCaret.flatMap { $0.draft == text ? $0.offset : nil }
    let result = ReplyQuote.insert(block, into: text, caret: caret)
    text = result.text
    lastCaret = (result.caret, result.text)
    isFocused = true
    caretMonitor.place(at: result.caret, in: result.text)
  }

  /// Runs `row` and clears the draft; a row that runs nothing is written in.
  private func complete(_ row: CommandCompletion) {
    if let run = row.run {
      run()
      text = ""
    } else if let fill = row.fill {
      text = fill
    }
    highlightedCompletionID = nil
  }

  /// Writes `command`'s name over the `/name` at the caret, the rest of the draft kept, and
  /// puts the caret after it; with none, the draft (empty: a shortcut) becomes the name.
  private func choose(_ command: SkillEntry) {
    autoClose = false
    if let token {
      let picked = SlashCommand.replacing(token, in: text, with: command.name)
      pickCommand(command, picked.text)
      caretMonitor.place(at: picked.caret.utf16Offset(in: picked.text), in: picked.text)
    } else {
      pickCommand(command, "/\(command.name) ")
    }
    highlighted = 0
  }

  private func moveHighlight(_ step: Int) -> KeyPress.Result {
    let count = menu.count
    if count > 0 {
      highlighted = (highlighted + step + count) % count
      return .handled
    }
    // Rows that only say something take no arrow: the caret moves in the draft.
    let rows = completionMenu
    guard rows.contains(where: \.isEnabled) else { return .ignored }
    var index = highlightedCompletionIndex
    repeat {
      index = (index + step + rows.count) % rows.count
    } while !rows[index].isEnabled
    highlightedCompletionID = rows[index].id
    return .handled
  }

  private var hasText: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var agentTint: AgentTint? {
    agent.flatMap { Theme.agentTint($0, dark: colorScheme == .dark) }
  }

  /// Something to send: text, or attachments alone.
  private var hasContent: Bool { hasText || !attachments.isEmpty }

  private static let radius: CGFloat = 12

  /// The live selection, unless it is pinned already.
  private var live: EditorSelection? {
    guard let context, !pinned.contains(context) else { return nil }
    return context
  }

  /// Offered while no turn runs; the placeholder shows it, so only in an empty field.
  ///
  /// Never read `text` here, nor in `placeholder`: a placeholder that changes as the field
  /// empties keeps the vertical TextField from taking the cleared draft after Return, and
  /// the sent prompt stays in the field (macOS 26).
  private var offeredSuggestion: String? {
    guard let suggestion, canSend, !isRunning else { return nil }
    return suggestion
  }

  private var placeholder: String {
    if let offeredSuggestion { return offeredSuggestion }
    return isRunning && canSend
      ? String(localized: "Queue another message…")
      : String(localized: "Ask \(agentName) to do something…")
  }

  private var field: some View {
    TextField(placeholder, text: $text, axis: .vertical)
      .textFieldStyle(.plain)
      .lineLimit(1...10)
      .focused($isFocused)
      .onSubmit { submit() }
      .onKeyPress(.upArrow) { moveHighlight(-1) }
      .onKeyPress(.downArrow) { moveHighlight(1) }
      .onKeyPress(.escape) {
        guard !menu.isEmpty || !completionMenu.isEmpty else { return .ignored }
        menuClosedOn = text
        return .handled
      }
      // ⇧Tab arrives as backtab: the next mode. Plain Tab writes the menu's pick in, or the
      // suggestion shown in the empty field, else is left to focus traversal.
      .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { press in
        if press.modifiers.contains(.shift) || press.key == KeyEquivalent("\u{19}") {
          guard let cycleMode else { return .ignored }
          cycleMode()
          return .handled
        }
        if let offeredSuggestion, text.isEmpty {
          text = offeredSuggestion
          return .handled
        }
        let menu = menu
        if menu.indices.contains(highlighted) {
          choose(menu[highlighted])
          return .handled
        }
        guard let row = highlightedCompletion, let fill = row.fill else { return .ignored }
        text = fill
        return .handled
      }
      .accessibilityIdentifier("composer.field")
  }

  /// Padding of a shortcut icon. A shortcut that shows its label keeps the wider pill.
  private static let toolbarIconPadding: CGFloat = 4

  /// Attach and the model on the left; the mode and Send on the right, as the extension lays
  /// them out. The extension's + opens a menu whose other entries (an @-mention, the browser)
  /// Drakar has not got, so this one picks files straight away. Shortcuts sit to the right of
  /// the last available model control (effort or speed).
  private var toolbar: some View {
    HStack(spacing: 6) {
      Button("Attach", systemImage: "plus") { attach(AttachmentIntake.choose()) }
        .labelStyle(.iconOnly)
        .buttonStyle(PillButtonStyle())
        .help("Attach images or files (or paste, or drop them on the session)")
        .accessibilityIdentifier("composer.attach")
      if let pills {
        pills.model
      }
      if let team {
        TeamPill(teamID: team)
        if let pills { TeamInboxButton(session: pills.session, teamID: team) }
      }
      if let review { ReviewButton(control: review) }
      if let fork { ForkButton(control: fork) }
      if let remoteControl, remoteControl.isShown(whileOff: showsRemoteControl) {
        RemoteControlButton(control: remoteControl)
      }
      shortcutControls
      Spacer(minLength: 8)
      DictatingIndicator(session: voiceSessionID)
      if let pills { pills.mode }
      button
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 6)
  }

  private var shortcuts: [ComposerShortcut] {
    ComposerShortcut.read(shortcutsData).filter { $0.isEnabled && $0.hasTrigger }
  }

  private var needsShortcutCommands: Bool {
    broadcast == nil && shortcuts.contains { $0.kind == .skill && !$0.skillName.isEmpty }
  }

  /// The other agents whose skills bound shortcuts run, so their lists are read.
  private var boundSkillAgents: [AgentKind] {
    guard let shortcutAgents else { return [] }
    let agents = shortcuts.compactMap { shortcut -> AgentKind? in
      guard shortcut.kind == .skill, !shortcut.skillName.isEmpty,
        let agent = shortcut.agent, agent != shortcutAgents.sessionAgent
      else { return nil }
      return agent
    }
    return AgentKind.allCases.filter(agents.contains)
  }

  /// While a turn runs too: a shortcut that sends is queued behind it, as a typed prompt
  /// is (`canSend` covers queueing).
  private var canInsertShortcut: Bool {
    canSend && text.isEmpty && attachments.isEmpty
  }

  private var currentContext: [EditorSelection] {
    pinned + (leavesContextOut ? [] : live.map { [$0] } ?? [])
  }

  private func command(for shortcut: ComposerShortcut) -> SkillEntry? {
    guard broadcast == nil else { return nil }
    return commands.first { $0.name == shortcut.skillName }
  }

  /// The skill in the agent `shortcut` is bound to, when that is not this session's.
  private func boundCommand(for shortcut: ComposerShortcut) -> SkillEntry? {
    guard let shortcutAgents, let agent = shortcut.agent, agent != shortcutAgents.sessionAgent
    else { return nil }
    return shortcutAgents.commands(agent).first { $0.name == shortcut.skillName }
  }

  /// This session can run `shortcut` itself.
  private func runsHere(_ shortcut: ComposerShortcut) -> Bool {
    switch shortcut.kind {
    case .skill: command(for: shortcut) != nil
    case .prompt: !shortcut.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  /// Offered: this session runs it, or the agent it is bound to has its skill.
  private func isAvailable(_ shortcut: ComposerShortcut) -> Bool {
    runsHere(shortcut) || (shortcut.kind == .skill && boundCommand(for: shortcut) != nil)
  }

  private func route(for shortcut: ComposerShortcut, optionHeld: Bool) -> ShortcutRoute {
    guard let shortcutAgents else { return .here }
    return ShortcutRoute.of(
      shortcut, sessionAgent: shortcutAgents.sessionAgent,
      isUnstarted: shortcutAgents.isUnstarted, optionHeld: optionHeld,
      runsHere: runsHere(shortcut), canLeave: true)
  }

  @ViewBuilder private var shortcutControls: some View {
    let available = shortcuts.filter(isAvailable)
    let pinnedIDs = ComposerToolbarPins.ids(in: toolbarPins)
    let pinned = pinnedIDs.compactMap { id in available.first { $0.id.uuidString == id } }
    let shown = Set(pinned.map(\.id))
    let menuShortcuts = available.filter { !shown.contains($0.id) }
    if !menuShortcuts.isEmpty {
      Menu {
        ForEach(menuShortcuts) { shortcut in
          if let iconName = shortcut.iconName {
            Button(shortcut.displayTitle, systemImage: iconName) { insert(shortcut) }
              .composerKey(shortcut.keyChord)
          } else {
            Button(shortcut.displayTitle) { insert(shortcut) }
              .composerKey(shortcut.keyChord)
          }
        }
      } label: {
        Label("Shortcuts", systemImage: "bolt")
          .labelStyle(.iconOnly)
          .pill(filled: false, horizontalPadding: Self.toolbarIconPadding)
      }
      .pillMenu()
      .help("Shortcuts")
      .accessibilityLabel("Shortcuts")
      .disabled(!canInsertShortcut)
    }
    ForEach(pinned) { shortcut in
      shortcutButton(shortcut)
    }
  }

  @ViewBuilder private func shortcutButton(_ shortcut: ComposerShortcut) -> some View {
    Group {
      if let iconName = shortcut.iconName {
        Button(shortcut.displayTitle, systemImage: iconName) { insert(shortcut) }
          .labelStyle(.iconOnly)
          .buttonStyle(PillButtonStyle(horizontalPadding: Self.toolbarIconPadding))
          .composerKey(shortcut.keyChord)
      } else {
        Button(shortcut.displayTitle) { insert(shortcut) }
          .lineLimit(1)
          .buttonStyle(PillButtonStyle())
          .composerKey(shortcut.keyChord)
      }
    }
    .help(shortcutHelp(shortcut))
    .disabled(!canInsertShortcut)
  }

  private func shortcutHelp(_ shortcut: ComposerShortcut) -> String {
    var notes: [String] = []
    if let chord = shortcut.keyChord { notes.append(chord.display) }
    if shortcut.autoSend { notes.append(String(localized: "sends immediately")) }
    if let agent = shortcut.agent, let shortcutAgents, agent != shortcutAgents.sessionAgent {
      notes.append(String(localized: "runs with \(agent.name)"))
      if !shortcutAgents.isUnstarted {
        notes.append(String(localized: "⌥ hands the conversation to a new \(agent.name) tab"))
      }
    }
    if let note = shortcut.closeAfterTurn.helpNote { notes.append(note) }
    guard !notes.isEmpty else { return shortcut.displayTitle }
    return "\(shortcut.displayTitle) (\(notes.joined(separator: ", ")))"
  }

  /// Runs the chord when it belongs to this window and the main menu does not already own it.
  /// The menu wins, so a recorded ⌘N still opens a session. Returns nil when the event was taken.
  /// A close mode that follows Shift also takes that chord with Shift added, unless another
  /// shortcut or the menu already owns the shifted keys.
  private func performShortcut(_ event: NSEvent) -> NSEvent? {
    guard canInsertShortcut, !ComposerKeyChord.menuClaims(event, menu: NSApp.mainMenu) else {
      return event
    }
    let shiftHeld = event.modifierFlags.contains(.shift)
    let optionHeld = event.modifierFlags.contains(.option)
    let shortcut =
      shortcut(matching: event, allowingExtras: false)
      ?? (shiftHeld || optionHeld ? shortcut(matching: event, allowingExtras: true) : nil)
    guard let shortcut else { return event }
    // ⌥ forks only when added to the chord: one recorded with ⌥ runs as any other.
    let extraOption = optionHeld && shortcut.keyChord?.option != true
    insert(shortcut, shiftHeld: shiftHeld, optionHeld: extraOption)
    return nil
  }

  /// `allowingExtras`: also the chord with Shift added, for a close mode that follows
  /// Shift, or ⌥ added, for a shortcut bound to another agent.
  private func shortcut(matching event: NSEvent, allowingExtras: Bool) -> ComposerShortcut? {
    let held = event.modifierFlags
    return shortcuts.first { shortcut in
      guard let chord = shortcut.keyChord,
        chord.matches(
          event, allowingExtraShift: allowingExtras, allowingExtraOption: allowingExtras)
      else { return false }
      if held.contains(.shift), !chord.shift, !shortcut.closeAfterTurn.followsShift {
        return false
      }
      if held.contains(.option), !chord.option, shortcut.agent == nil { return false }
      return isAvailable(shortcut)
    }
  }

  private func insert(
    _ shortcut: ComposerShortcut, shiftHeld: Bool? = nil, optionHeld: Bool? = nil
  ) {
    // A chord on the toolbar button is app-wide. A window that is not key ignores it, so
    // Settings or another project does not run this session's shortcut.
    guard shortcutMonitor.window == nil || shortcutMonitor.window?.isKeyWindow == true else {
      return
    }
    guard canInsertShortcut else { return }
    let closes = shortcut.closeAfterTurn.closes(
      whenShiftHeld: shiftHeld ?? NSEvent.modifierFlags.contains(.shift))
    let route = route(
      for: shortcut, optionHeld: optionHeld ?? NSEvent.modifierFlags.contains(.option))
    if route != .here, let shortcutAgents, let agent = shortcut.agent {
      shortcutAgents.run(run(shortcut, with: agent, closes: closes), route)
      return
    }
    let prompt: String
    switch shortcut.kind {
    case .skill:
      guard let command = command(for: shortcut) else { return }
      guard shortcut.autoSend else {
        choose(command)
        autoClose = closes
        isFocused = true
        return
      }
      prompt = "/\(command.name)"
    case .prompt:
      prompt = shortcut.prompt
      guard shortcut.autoSend else {
        text = prompt
        menuClosedOn = text
        autoClose = closes
        isFocused = true
        return
      }
    }
    autoClose = closes
    send(prompt, currentContext)
    text = ""
    isFocused = true
  }

  /// `shortcut` as another agent's tab takes it: its skill as that agent lists it.
  private func run(_ shortcut: ComposerShortcut, with agent: AgentKind, closes: Bool)
    -> ShortcutRun
  {
    switch shortcut.kind {
    case .skill:
      let name = shortcut.skillName
      let command = boundCommand(for: shortcut) ?? command(for: shortcut)
      let waits = !shortcut.autoSend
      let text = waits ? "/\(name) " : "/\(name)"
      let prefill =
        waits && command?.takesArguments == true
        ? SkillPrefill(text: text, hint: command?.argumentHint ?? "") : nil
      return ShortcutRun(
        agent: agent, text: text, prefill: prefill, sends: shortcut.autoSend, closes: closes,
        title: shortcut.displayTitle)
    case .prompt:
      return ShortcutRun(
        agent: agent, text: shortcut.prompt, prefill: nil, sends: shortcut.autoSend,
        closes: closes, title: shortcut.displayTitle)
    }
  }

  @ViewBuilder private var button: some View {
    HStack(spacing: 4) {
      if isRunning {
        Button("Stop", systemImage: "stop.fill", action: stop)
          .keyboardShortcut(".", modifiers: .command)
          .help("Stop the turn and what is queued (⌘.)")
          .accessibilityIdentifier("composer.stop")
      }
      // While a turn runs, only once something is typed: it is queued behind the turn.
      if !isRunning || hasContent {
        Button("Send", systemImage: "arrow.up") { submit(writesIn: false) }
          .disabled(!canSend || !hasContent)
          .help(isRunning ? "Queue (Return)" : "Send (Return)")
          .accessibilityIdentifier("composer.send")
      }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(SendButtonStyle())
  }

  /// Return, or Send. Return on the menu in a longer draft writes the name in, sendable or
  /// not; Send sends the draft as typed.
  private func submit(writesIn: Bool = true) {
    let menu = menu
    let picks = menu.indices.contains(highlighted) && (menuRuns || writesIn)
    if picks, !menuRuns {
      choose(menu[highlighted])
      return
    }
    guard canSend, hasContent else { return }
    if let row = highlightedCompletion, row.run != nil || row.returnFills {
      complete(row)
      return
    }
    let prompt = picks ? "/\(menu[highlighted].name)" : text
    send(prompt, currentContext)
    text = ""
  }

  /// "from the main checkout" when the session runs in a worktree of the project and the
  /// selection is a file outside it: the session reads another copy. A session in a plain
  /// subfolder (`apps/apple`) reads the same files, and gets no note.
  static func selectionNote(
    _ selection: EditorSelection, sessionFolder: URL, projectFolder: URL
  ) -> String? {
    let session = ProjectPath.normalize(sessionFolder)
    let project = ProjectPath.normalize(projectFolder)
    guard session != project, isWorktree(session),
      !ProjectPath.contains(session, selection.filePath)
    else { return nil }
    return String(localized: "from the main checkout")
  }

  /// Claude Code's own worktree folder, or any folder whose `.git` is a file: a linked
  /// worktree points at its repository that way, where a checkout has a directory.
  static func isWorktree(_ folder: String) -> Bool {
    if folder.contains("/.claude/worktrees/") { return true }
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: folder + "/.git", isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }
}

private struct ContextChip: View {
  let label: String
  let isIncluded: Bool
  let toggle: () -> Void
  let note: String?

  var body: some View {
    Button(action: toggle) {
      Label(
        note.map { "\(label) · \($0)" } ?? label, systemImage: isIncluded ? "doc.text" : "eye.slash"
      )
      .font(.caption)
      .strikethrough(!isIncluded)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(.quaternary.opacity(isIncluded ? 0.8 : 0.3), in: Capsule())
    }
    .buttonStyle(.plain)
    .foregroundStyle(isIncluded ? .primary : .secondary)
    .help(
      isIncluded ? "Sent with the prompt. Click to leave it out." : "Left out. Click to send it."
    )
    .accessibilityIdentifier("composer.context")
  }
}

/// The marked sessions a prompt goes to, or what the last one to them did.
struct BroadcastChip {
  let label: String
  let clear: () -> Void
}

private struct PinnedChip: View {
  let label: String
  let unpin: () -> Void
  let note: String?

  var body: some View {
    Button(action: unpin) {
      Label(note.map { "\(label) · \($0)" } ?? label, systemImage: "pin.fill")
        .font(.caption)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.8), in: Capsule())
    }
    .buttonStyle(.plain)
    .help("Pinned with ⌥K, sent with the prompt. Click to unpin.")
    .accessibilityLabel("Pinned \(label)")
    .accessibilityIdentifier("composer.pinned.\(label)")
  }
}

/// Send and Stop: a square in the accent, as the extension's, lighter under the pointer and
/// grey while there is nothing to send.
private struct SendButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    SendButton(configuration: configuration)
  }

  private struct SendButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.sendGlyph) private var glyph
    @State private var isHovered = false

    var body: some View {
      configuration.label
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(isEnabled ? AnyShapeStyle(glyph) : AnyShapeStyle(.tertiary))
        .frame(width: 26, height: 26)
        .background(
          isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
          in: RoundedRectangle(cornerRadius: 7)
        )
        .brightness(isEnabled && isHovered ? 0.08 : 0)
        .opacity(configuration.isPressed ? 0.75 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .hoverTracked { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
  }
}

/// A value of the session, read and written in place of a `Binding` to it.
///
/// SwiftUI cannot tell whether a `Binding` it is handed changed, so it takes each for new and
/// runs the body of a view holding one whenever anything around it updates: the composer's 40
/// to 100 times in four seconds of scrolling, with nothing in it changed. This is no dynamic
/// property. Reading it in a body follows the value by observation, and nothing else.
@MainActor @propertyWrapper struct SessionValue<Value> {
  let session: ProjectSession
  let path: ReferenceWritableKeyPath<ProjectSession, Value>

  init(_ session: ProjectSession, _ path: ReferenceWritableKeyPath<ProjectSession, Value>) {
    self.session = session
    self.path = path
  }

  var wrappedValue: Value {
    get { session[keyPath: path] }
    nonmutating set { session[keyPath: path] = newValue }
  }

  /// For a control.
  var projectedValue: Binding<Value> { Bindable(session)[dynamicMember: path] }
}

extension EnvironmentValues {
  /// The glyph on Send and Stop: white on the accent, dark on a light agent colour.
  @Entry fileprivate var sendGlyph: Color = .white
}

/// The `/` menu over the field: each command's name, what it takes, and what it does.
private struct CommandMenu: View {
  let commands: [SkillEntry]
  let highlighted: Int
  let pick: (SkillEntry) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
            row(command, isHighlighted: index == highlighted)
              .id(command.id)
          }
        }
      }
      .frame(maxHeight: 240)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: highlighted) { _, index in
        guard commands.indices.contains(index) else { return }
        proxy.scrollTo(commands[index].id)
      }
    }
    .accessibilityIdentifier("composer.commands")
  }

  private func row(_ command: SkillEntry, isHighlighted: Bool) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 6) {
        Text("/\(command.name)").font(.callout.monospaced().weight(.medium))
        if command.takesArguments {
          Text(command.argumentHint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      if !command.description.isEmpty {
        Text(command.description)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      isHighlighted ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear),
      in: RoundedRectangle(cornerRadius: 6)
    )
    .contentShape(Rectangle())
    .onTapGesture { pick(command) }
    .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    .accessibilityIdentifier("composer.command.\(command.name)")
  }
}

/// An image's thumbnail, or a document's name, with × to take it off.
private struct AttachmentChip: View {
  let preview: AttachmentPreview
  let remove: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      AttachmentBadge(preview: preview, size: 28)
      Button("Remove", systemImage: "xmark.circle.fill", action: remove)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.tertiary)
        .help("Don't send this")
    }
    .padding(3)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
  }
}

extension View {
  /// Shows the chord on the menu item. The key is handled by `ComposerShortcutMonitor`, which
  /// only runs it in the key window; this is what draws it beside the title.
  @ViewBuilder fileprivate func composerKey(_ chord: ComposerKeyChord?) -> some View {
    if let chord, let equivalent = chord.keyEquivalent {
      keyboardShortcut(equivalent, modifiers: chord.eventModifiers)
    } else {
      self
    }
  }
}

/// Puts the latest composer into the monitor on every update. The inputs the chord reads
/// (`commands`, whether a turn is running) are plain values, so a closure captured once
/// would keep the first ones.
private struct ShortcutMonitorBinder: View {
  let monitor: ComposerShortcutMonitor
  let perform: (NSEvent) -> NSEvent?

  var body: some View {
    let _ = monitor.install(perform)
    Color.clear
  }
}

/// The session window's recorded chords. One monitor per composer. A monitor whose window
/// is not key lets the event through, so the key window's monitor is the one that runs it.
@MainActor final class ComposerShortcutMonitor {
  weak var window: NSWindow?
  private var perform: ((NSEvent) -> NSEvent?)?
  private var monitor: Any?

  func install(_ perform: @escaping (NSEvent) -> NSEvent?) {
    self.perform = perform
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, !ComposerShortcutCapture.isRecording, let window = self.window,
        event.window === window, window.isKeyWindow
      else { return event }
      return self.dispatch(event)
    }
  }

  func dispatch(_ event: NSEvent) -> NSEvent? {
    // A handler returning nil consumed the chord. Only a missing handler passes it through.
    guard let perform else { return event }
    return perform(event)
  }

  func remove() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    perform = nil
  }
}

/// Where the caret is in the composer's field, which SwiftUI's `TextField` does not say: the
/// field editor's selection, heard as it changes. The field editor is the window's, shared
/// by every field in it, so the view keeps what this hears only while the composer has the
/// keys.
@MainActor final class CaretMonitor: NSObject {
  weak var window: NSWindow?
  private var changed: ((NSRange) -> Void)?

  func install(_ changed: @escaping (NSRange) -> Void) {
    remove()
    self.changed = changed
    // A selector rather than a block: Swift 6 refuses to send the block's non-Sendable
    // `Notification` into `MainActor.assumeIsolated`. Posted on the main thread, where the
    // field editor lives, so it is heard before the view draws the draft it goes with.
    NotificationCenter.default.addObserver(
      self, selector: #selector(selectionChanged(_:)),
      name: NSTextView.didChangeSelectionNotification, object: nil)
  }

  func remove() {
    NotificationCenter.default.removeObserver(self)
    changed = nil
  }

  @objc private func selectionChanged(_ note: Notification) {
    guard let editor = note.object as? NSTextView, editor.isFieldEditor, let window,
      editor.window === window, window.firstResponder === editor
    else { return }
    if let pending, editor.string == pending.text {
      self.pending = nil
      // Not from inside the field editor's own notification.
      DispatchQueue.main.async { [weak self] in self?.place(pending.offset, in: pending.text) }
    }
    changed?(editor.selectedRange())
  }

  /// The field being edited's selection, when the field editor has the keys.
  func current() -> NSRange? {
    guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else {
      return nil
    }
    return editor.selectedRange()
  }

  /// A caret waiting for the field to show its text.
  private var pending: (offset: Int, text: String)?

  /// Puts the caret at `offset` (UTF-16) once the field shows `text`: setting the draft
  /// reaches the field editor on the view's next update, which puts the caret at the end.
  /// Tried on the next turn of the run loop, and again when the field editor's selection
  /// changes to go with `text`, whichever comes first.
  func place(at offset: Int, in text: String) {
    pending = (offset, text)
    DispatchQueue.main.async { [weak self] in self?.place(offset, in: text) }
  }

  private func place(_ offset: Int, in text: String) {
    guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
      editor.string == text
    else { return }
    if pending?.text == text { pending = nil }
    editor.setSelectedRange(NSRange(location: min(offset, (text as NSString).length), length: 0))
  }
}

/// While the composer has the keys, two keys are caught before the field editor sees them.
/// ⌘V with something to attach on the clipboard attaches it instead of reaching the text
/// field, which would paste nothing or the files' names. Shift-Return starts a new line:
/// Return submits, and the field editor would submit for Shift-Return too. Option-Return
/// already starts a line and is left alone.
/// The monitor hears every window's keys: it acts only in its own, while that window is key
/// and a text field in it is being edited, which a sheet or another window never is.
@MainActor final class PasteMonitor {
  var isActive = false
  weak var window: NSWindow?
  private var monitor: Any?

  /// Return, and Enter on the keypad. Both send; with Shift they start a line.
  static let returnKey: UInt16 = 0x24
  static let keypadEnter: UInt16 = 0x4C

  /// Shift-Return and Shift-Enter, and not when another modifier is held. Caps Lock is
  /// ignored: it is on or off without being part of the shortcut. Option-Return is not
  /// this; the field editor already turns that into a line.
  static func insertsNewline(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(
      .capsLock)
    guard flags == .shift else { return false }
    return event.keyCode == returnKey || event.keyCode == keypadEnter
  }

  func install(_ attach: @escaping ([AttachmentSource]) -> Void) {
    remove()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.isActive, let window = self.window, event.window === window,
        window.isKeyWindow, let editor = window.firstResponder as? NSTextView,
        editor.isFieldEditor
      else { return event }
      if Self.insertsNewline(event) {
        // `insertNewline:` would end editing and submit. The field editor only inserts
        // a line for this, which is what Option-Return already calls.
        editor.insertNewlineIgnoringFieldEditor(nil)
        return nil
      }
      guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
        event.charactersIgnoringModifiers == "v",
        let sources = AttachmentIntake.sources(in: .general)
      else { return event }
      attach(sources)
      return nil
    }
  }

  func remove() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

/// What the completions are read again for.
private struct CompletionKey: Equatable {
  let draft: String
  let rows: [String]
}
