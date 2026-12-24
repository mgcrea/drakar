import AppKit
import DrakarKit
import SupportKitChrome
import SwiftUI

/// The column the transcript, the composer and the cards between them share.
enum ConversationColumn {
  static let width: CGFloat = 960
  /// The transcript pads 16pt on each side, so a floating card meets the text.
  static let card = width - 32
}

/// How far the timeline rail pushes the column in from each side. The composer reads it,
/// so the transcript is not slid off the prompt. Zero while the rail is hidden.
struct TimelineInset: SwiftUI.PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = nextValue()
  }
}

/// An earlier part's rows as `Transcript.grouped()` gives them.
private typealias EarlierGroups = (top: [Transcript.Entry], children: [String: [Transcript.Entry]])

/// The conversation, pinned to the bottom while it grows.
///
/// A `LazyVStack` of `Equatable` rows, so a delta re-renders the row it lands in and not
/// the history. Whether that stays smooth at a thousand turns is PLAN.md §3's open
/// measurement; the AppKit fallback replaces this view and nothing around it.
struct TranscriptView: View {
  let transcript: Transcript
  /// Which provider runs this session, for provider-specific chrome like the working indicator.
  var agent: AgentKind = .claude
  /// The entry at the top when this session was last shown; nil while following.
  @Binding var anchor: String?
  /// A call the agent map asked for: scrolled to, its card and the cards holding it opened.
  var reveal: RevealRequest? = nil
  /// Takes back a prompt queued behind the turn; nil where the agent can't, so no Cancel.
  var cancelQueued: ((QueuedPrompt) -> Void)? = nil
  /// Stops the turn so that the queue goes now; nil where it can't, so no Send now.
  var sendQueuedNow: (() -> Void)? = nil
  /// What this session continues from other providers, oldest first, shown above it.
  var earlier: [EarlierPart] = []
  /// ⌘F here; nil where the transcript is not a session tab's.
  var find: TranscriptFind? = nil
  /// The session's own open and closed thinking; nil where the transcript is not a session's.
  var sessionThinking: ThinkingDisclosure? = nil

  @State private var position = ScrollPosition(edge: .bottom)
  /// Whether new output scrolls into view. Scrolling up to read stops it; scrolling back
  /// to the bottom resumes it. Decided when a scroll the user made comes to rest, not on
  /// every geometry change, because growing content moves the bottom away before the
  /// follow has a chance to catch up, and would read as "the user left".
  @State private var isFollowing = true
  @State private var isAtBottom = true
  /// A scroll the user is making, finger down or coasting: the follow holds off until it rests,
  /// or each delta would pull the transcript back down under them and the scroll would end
  /// at the bottom it was leaving.
  @State private var isUserScrolling = false
  /// The entries in view, as of the last change: the scroll is judged at rest only after
  /// they stopped changing, so the anchor is taken from here and not from the next change.
  @State private var visibleIDs: [String] = []
  /// The entries with any part on screen, for the bar: a prompt taller than the view is never
  /// 60% visible, yet it is in sight.
  @State private var onScreenIDs: Set<String> = []
  @State private var firstOnScreen: String?
  /// The bar stays up even while the prompt is in view, instead of only once it scrolled away.
  @AppStorage(PreferenceKey.pinsLastPrompt) private var pinsLastPrompt = false
  @AppStorage(PreferenceKey.showsTimeline) private var showsTimeline = true
  @AppStorage(PreferenceKey.showsMessageTimes) private var showsTimes = true
  /// `revision` when following stopped, so the follow button can tell output that arrived
  /// since from a transcript that is merely scrolled up.
  @State private var revisionWhenLeft: Int?
  @State private var ownThinking = ThinkingDisclosure()
  private var thinkingDisclosure: ThinkingDisclosure { sessionThinking ?? ownThinking }
  @State private var revealed: TranscriptReveal?
  /// The row the transcript was left at, asked for on appear before it was listed: scrolled
  /// to if the next revision, the history catching up, lists it. Dropped then either way, so
  /// that it never pulls back someone who has since gone elsewhere.
  @State private var pendingAnchor: String?
  @State private var promptCursor: String?

  var body: some View {
    // Each earlier part's rows, grouped once for the rows, the rail and the day dividers.
    let earlierGroups = earlier.map { $0.transcript?.grouped() }
    // Built for the bar too, which names the turn being read with or without the rail.
    let (navigation, groups) = makeTimeline(earlier: earlierGroups)
    let turns = navigation.promptCount >= 2 ? navigation : nil
    let timeline = showsTimeline ? turns : nil
    let days = showsTimes ? dayStarts(groups.top, earlier: earlierGroups) : [:]
    // Read on a click only, so assigning it here costs nothing and redraws nothing.
    let _ = thinkingDisclosure.setOrder { [transcript, earlier] in
      Self.thinkingOrder(earlier: earlier, transcript: transcript)
    }
    // Read when a search starts, so assigning it costs nothing either.
    let _ = find?.setSource { [transcript, earlier] in
      Self.findSource(earlier: earlier, transcript: transcript)
    }
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        ForEach(earlier.indices, id: \.self) { index in
          let next = index + 1 < earlier.count ? earlier[index + 1].agent : agent
          earlierRows(
            earlier[index], groups: earlierGroups[index], movedTo: next,
            dayStarts: days["earlier:\(earlier[index].id)"])
        }
        let asked = Set(transcript.pendingPermissions.compactMap(\.request.toolUseID))
        ForEach(groups.top) { entry in
          let children = groups.children[entry.id] ?? []
          EntryView(
            entry: entry, children: children, task: transcript.agentTasks[entry.id],
            childTasks: EntryView.tasks(of: children, in: transcript.agentTasks),
            subagentModel: transcript.subagentModels[entry.id],
            isAsked: asked.contains(entry.id), showsTime: showsTimes,
            startsDay: days[""]?.contains(entry.id) == true
          )
          .equatable()
          // Inside the row, so a jump to the prompt stops short of its bubble.
          .padding(.top, entry.isPrompt ? 12 : 0)
        }
        // Not while a permission or a question waits on the user: nothing is being worked on
        // then.
        if transcript.isRunning && !transcript.isWaitingOnPerson {
          WorkingIndicator(agent: agent, status: transcript.workingStatus)
        } else if !transcript.isRunning {
          let tasks = transcript.backgroundWork
          if !tasks.isEmpty {
            BackgroundTasksIndicator(tasks: tasks) { id in
              isFollowing = false
              position.scrollTo(id: id, anchor: .center)
            }
          }
        }
        // Below the turn they wait behind, until the CLI takes each into the conversation.
        // Send now on the first only: the queue goes whole and in order, so one further down
        // would seem to jump ahead.
        let first = transcript.queuedPrompts.first?.id
        ForEach(transcript.queuedPrompts) { prompt in
          QueuedPromptView(
            prompt: prompt, cancel: cancelQueued.map { cancel in { cancel(prompt) } },
            sendNow: prompt.id == first ? sendQueuedNow : nil)
        }
      }
      .scrollTargetLayout()
      .modifier(FindMarksEnvironment(find: find))
      .environment(\.thinkingDisclosure, thinkingDisclosure)
      .environment(\.transcriptReveal, revealed)
      .environment(\.agentName, agent.shortName)
      .padding(16)
      .frame(maxWidth: ConversationColumn.width, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .scrollPosition($position)
    // A transcript shown again opens at its end rather than its top, which would blink the
    // toolbar's scroll-edge blur off and on as it jumped down.
    .defaultScrollAnchor(.bottom, for: .initialOffset)
    // While following, the bottom stays put as the rows' estimated heights turn into real
    // ones: a history landing in one piece otherwise left the offset past the rows the lazy
    // stack had built, and the pane blank until a scroll. Not while reading further up, where
    // the rows in view must stay where they are as output arrives below, nor during a scroll
    // the person is making.
    .defaultScrollAnchor(isFollowing && !isUserScrolling ? .bottom : nil, for: .sizeChanges)
    // Taken in once the layout pass that measured them is over, and only when they changed.
    // Written during it, they laid the scroll view out again in the same pass, its visibility
    // changed again ("ScrollTargetVisibilityChange tried to update multiple times per frame"),
    // and the window went on asking for Update Constraints passes until AppKit stopped the app
    // (2026-11-27 and 2026-11-28).
    .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { visible in
      let ids = Set(visible)
      Task { @MainActor in
        if onScreenIDs != ids { onScreenIDs = ids }
        if firstOnScreen != visible.first { firstOnScreen = visible.first }
      }
    }
    .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.6) { visible in
      Task { @MainActor in
        if visibleIDs != visible { visibleIDs = visible }
        find?.visibleRows = visible
        // One reply taller than the pane leaves no row mostly visible. Nil would mean following,
        // and the Metal transcript, back after a search, would open at the end.
        if !isFollowing, let top = visible.first ?? firstOnScreen, anchor != top { anchor = top }
      }
    }
    .onChange(of: isFollowing) { _, following in
      anchor = following ? nil : visibleIDs.first ?? firstOnScreen
      revisionWhenLeft = following ? nil : transcript.revision
    }
    .onAppear {
      guard let anchor else { return }
      isFollowing = false
      position.scrollTo(id: anchor, anchor: .top)
      if !lists(anchor) { pendingAnchor = anchor }
    }
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.visibleRect.maxY >= geometry.contentSize.height - 40
    } action: { _, atBottom in
      isAtBottom = atBottom
    }
    .onScrollPhaseChange { old, new in
      if new == .interacting { promptCursor = nil }
      isUserScrolling = new == .tracking || new == .interacting || new == .decelerating
      if new == .idle, old == .interacting || old == .decelerating {
        isFollowing = isAtBottom
        // Output that arrived during the scroll was held back.
        if isFollowing { position.scrollTo(edge: .bottom) }
      }
    }
    .onChange(of: find?.promptStep) { _, step in
      guard let step,
        let id = navigation.promptDestination(
          forward: step.forward, cursor: promptCursor, visible: onScreenIDs,
          following: isFollowing)
      else { return }
      promptCursor = id
      isFollowing = false
      position.scrollTo(id: id, anchor: .top)
    }
    .onChange(of: reveal) { _, request in
      promptCursor = nil
      guard let request else { return }
      // The row the transcript lists it in: its own, or the card it sits in when that card is
      // itself a row (`grouped()`); a call deeper than that is listed as a row of its own.
      guard let entry = transcript.entry(withID: request.callID) else { return }
      var calls: Set<String> = [request.callID]
      var top = request.callID
      if let parent = entry.parentToolUseID, let card = transcript.entry(withID: parent),
        card.parentToolUseID == nil, case .tool = card.kind
      {
        calls.insert(parent)
        top = parent
      }
      revealed = TranscriptReveal(callIDs: calls, at: request.at)
      isFollowing = false
      position.scrollTo(id: top, anchor: .top)
    }
    .onChange(of: transcript.revision) {
      if let pending = pendingAnchor {
        pendingAnchor = nil
        if lists(pending), !isFollowing, !isUserScrolling {
          position.scrollTo(id: pending, anchor: .top)
        }
      }
      if isFollowing && !isUserScrolling { position.scrollTo(edge: .bottom) }
      find?.transcriptChanged()
    }
    .modifier(FindStepFollower(find: find, go: go(to:)))
    .accessibilityIdentifier("transcript")
    // A card floating below the toolbar, not an inset: the scroll view's top inset is part
    // of the toolbar's glass band, which grew when the bar arrived after the history and
    // blinked at every switch. Always up, the transcript keeps room for it from the start, so
    // its first lines and a jump to the prompt stop short of it; up only while the prompt is
    // away, it covers what is under it, so coming and going does not shift the transcript.
    .contentMargins(.top, pinsLastPrompt ? LastPromptBar.room : 0, for: .scrollContent)
    // The same room on both sides. A trailing inset alone would slide this column off the
    // composer, which stays centred on the pane. The rail sits in the trailing half.
    .contentMargins(.horizontal, timeline != nil ? TimelineRail.room : 0, for: .scrollContent)
    .preference(key: TimelineInset.self, value: timeline != nil ? TimelineRail.room : 0)
    // Under the bar and the follow button, between which it runs.
    .overlay(alignment: .trailing) {
      if let timeline {
        FindMarkedRail(
          timeline: timeline, onScreen: timeline.turns(onScreen: onScreenIDs), find: find
        ) { id in
          isFollowing = false
          promptCursor = nil
          position.scrollTo(id: id, anchor: .top)
        }
        .padding(.top, LastPromptBar.room + 4)
        .padding(.bottom, 52)
        .padding(.trailing, TimelineRail.room - 14)
      }
    }
    // Visibility comes from scroll layout. Animate only the overlays so their changes
    // don't also animate the scroll view's layout and feed back into visibility.
    .overlay(alignment: .top) {
      let prompt = barPrompt(turns)
      ZStack {
        if let prompt {
          bar(for: prompt)
            .padding(.horizontal, timeline != nil ? TimelineRail.room : 0)
            .transition(.opacity)
        }
      }
      // Below the find box while it is open, rather than under it.
      .padding(.top, find?.state.isPresented == true ? 40 : 0)
      // Fading in and out only: scrolling through short turns swaps the prompt several times
      // a second, and a fade at each swap would flicker.
      .animation(.easeOut(duration: 0.15), value: prompt != nil)
    }
    .overlay(alignment: .topTrailing) {
      if let find, find.state.isPresented {
        FindBar(controller: find)
          .padding(.top, 6)
          .padding(.trailing, 12)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      ZStack {
        if showsFollowButton {
          FollowButton(isRunning: transcript.isRunning, hasUnseenOutput: hasUnseenOutput) {
            isFollowing = true
            promptCursor = nil
            position.scrollTo(edge: .bottom)
          }
          .padding(12)
          .transition(.opacity)
        }
      }
      .animation(.easeOut(duration: 0.15), value: showsFollowButton)
    }
  }

  /// Another provider's conversation, as it stood when the session moved on: its rows without
  /// rewind, forks or task controls, which would act on this session, under ids of their own
  /// so that they never meet this session's.
  @ViewBuilder private func earlierRows(
    _ part: EarlierPart, groups: EarlierGroups?, movedTo next: AgentKind,
    dayStarts: Set<String>?
  ) -> some View {
    let key = "earlier:\(part.id)"
    Label {
      Text("With \(part.agent.name)")
    } icon: {
      AgentIcon(agent: part.agent)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .id("\(key):start")
    if let groups {
      ForEach(groups.top.filter { $0.id != Transcript.coldCacheNoteID }) { entry in
        EntryView(
          entry: entry, children: groups.children[entry.id] ?? [], showsTime: showsTimes,
          startsDay: dayStarts?.contains(entry.id) == true
        )
        .equatable()
        .padding(.top, entry.isPrompt ? 12 : 0)
        .environment(\.promptOrigins, PromptOrigins())
        .environment(\.rewindAction, nil)
        .environment(\.taskControls, nil)
        .environment(\.askedQuestion, nil)
        .environment(\.limitResume, nil)
        .environment(\.signInOffer, nil)
        .id("\(key):\(entry.id)")
      }
    } else if part.isMissing {
      Label(
        "\(part.agent.name)'s history of this conversation could not be read.",
        systemImage: "exclamationmark.triangle"
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .id("\(key):missing")
    } else {
      ProgressView()
        .controlSize(.small)
        .frame(maxWidth: .infinity)
        .id("\(key):loading")
    }
    MovedDivider(from: part.agent, to: next)
      .id("\(key):moved")
  }

  /// The prompts that open a calendar day, by part: each earlier part's under
  /// `earlier:<id>`, this session's under "". One walk over the rows the view lists anyway.
  private func dayStarts(_ top: [Transcript.Entry], earlier groups: [EarlierGroups?])
    -> [String: Set<String>]
  {
    var previous: Date?
    var starts: [String: Set<String>] = [:]
    for (part, groups) in zip(earlier, groups) {
      guard let groups else { continue }
      starts["earlier:\(part.id)"] = Transcript.dayStarts(in: groups.top, after: &previous)
    }
    starts[""] = Transcript.dayStarts(in: top, after: &previous)
    return starts
  }

  /// The rail's turns: the earlier parts', under the ids their rows have, then this session's.
  /// A single long turn still has a prompt to jump back to.
  private func makeTimeline(earlier groups: [EarlierGroups?])
    -> (TranscriptTimeline, EarlierGroups)
  {
    var timeline = TranscriptTimeline()
    for (part, groups) in zip(earlier, groups) {
      guard let groups else { continue }
      timeline.append(
        groups.top.filter { $0.id != Transcript.coldCacheNoteID },
        idPrefix: "earlier:\(part.id):", earlierAgent: part.agent.name)
    }
    let current = timeline.appendCurrent(transcript)
    timeline.settle(transcript)
    return (timeline, current)
  }

  /// Whether the transcript lists a row of this id yet: one of this session's entries, or of
  /// an earlier part's (`earlierRows`).
  private func lists(_ id: String) -> Bool {
    if transcript.entry(withID: id) != nil { return true }
    for part in earlier {
      let key = "earlier:\(part.id):"
      guard id.hasPrefix(key) else { continue }
      let rest = String(id.dropFirst(key.count))
      return rest == "start" || rest == "moved" || part.transcript?.entry(withID: rest) != nil
    }
    return false
  }

  /// Scrolls to a find match, opening the cards and the thinking block that hold it on a step
  /// (not while the query is typed). A long row is scrolled to about where in it the match is,
  /// rather than to its middle; once what opened has grown, the scroll is made again, unless
  /// another step came since.
  private func go(to step: TranscriptFind.Step) {
    let match = step.match
    isFollowing = false
    var opened = false
    if step.opens, !match.opens.isEmpty {
      revealed = TranscriptReveal(callIDs: match.opens, at: .now)
      opened = true
    }
    if step.opens, let id = match.thinkingID, !thinkingDisclosure.isExpanded(id) {
      withAnimation(.snappy) { thinkingDisclosure.open(id) }
      opened = true
    }
    let anchor = UnitPoint(x: 0.5, y: min(max(match.position, 0), 1))
    promptCursor = nil
    position.scrollTo(id: match.rowID, anchor: anchor)
    guard opened else { return }
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(350))
      guard find?.step?.serial == step.serial else { return }
      position.scrollTo(id: match.rowID, anchor: anchor)
    }
  }

  /// What a find searches: the earlier parts' entries, under the ids their rows have, then
  /// this session's; and the rows in order, for a new search to start at the top of the view.
  static func findSource(earlier: [EarlierPart], transcript: Transcript) -> (
    sources: [TranscriptSearch.Source], rows: [String]
  ) {
    var sources: [TranscriptSearch.Source] = []
    var rows: [String] = []
    for part in earlier {
      guard let earlier = part.transcript else { continue }
      let prefix = "earlier:\(part.id):"
      sources.append(TranscriptSearch.Source(entries: earlier.entries, rowPrefix: prefix))
      rows += earlier.entries.lazy.filter { $0.parentToolUseID == nil }.map { prefix + $0.id }
    }
    sources.append(TranscriptSearch.Source(entries: transcript.entries))
    rows += transcript.entries.lazy.filter { $0.parentToolUseID == nil }.map(\.id)
    return (sources, rows)
  }

  /// Not following and not at the bottom either: paused at the bottom, there is nothing to
  /// go back to until the next output pushes it away.
  private var showsFollowButton: Bool { !isFollowing && !isAtBottom }

  private var hasUnseenOutput: Bool {
    revisionWhenLeft.map { transcript.revision > $0 } ?? false
  }

  @ViewBuilder private func bar(for prompt: BarPrompt) -> some View {
    if let headline = prompt.entry.headline {
      LastPromptBar(prompt: prompt, headline: headline) {
        isFollowing = false
        promptCursor = nil
        position.scrollTo(id: prompt.rowID, anchor: .top)
      }
    }
  }

  /// The prompt of the turn being read while none of it is on screen, or always when the
  /// bar is pinned: the newest at the bottom, an older one once scrolled back to it. Nothing
  /// on screen is the view before it first measured, not a prompt scrolled away.
  private func barPrompt(_ turns: TranscriptTimeline?) -> BarPrompt? {
    let newest = transcript.lastPrompt.map { BarPrompt(entry: $0, rowID: $0.id, isNewest: true) }
    guard !onScreenIDs.isEmpty else { return pinsLastPrompt ? newest : nil }
    // Below two prompts there is no other turn to name. Rows before any prompt have none;
    // pinned, the bar keeps the newest there rather than leave the room it holds empty.
    let reading =
      if let turns, let index = turns.readingTurn(onScreen: onScreenIDs) {
        prompt(ofRow: turns.turns[index])
      } else { newest }
    if pinsLastPrompt { return reading ?? newest }
    guard let reading, !onScreenIDs.contains(reading.rowID) else { return nil }
    return reading
  }

  /// A turn's prompt, in this session or an earlier part, under the id its row has.
  private func prompt(ofRow turn: TranscriptTimeline.Turn) -> BarPrompt? {
    guard turn.hasPrompt else { return nil }
    var entry: Transcript.Entry?
    if turn.isEarlier {
      for part in earlier {
        let prefix = "earlier:\(part.id):"
        if turn.id.hasPrefix(prefix) {
          entry = part.transcript?.entry(withID: String(turn.id.dropFirst(prefix.count)))
          break
        }
      }
    } else {
      entry = transcript.entry(withID: turn.id)
    }
    guard let entry else { return nil }
    let isNewest = !turn.isEarlier && entry.id == transcript.lastPrompt?.id
    return BarPrompt(entry: entry, rowID: turn.id, isNewest: isNewest)
  }
}

/// What the bar over the transcript names: a prompt, the row it is listed under, and whether
/// it is the newest, which needs no time to tell it from the others.
nonisolated struct BarPrompt: Equatable {
  let entry: Transcript.Entry
  let rowID: String
  let isNewest: Bool
}

/// The prompt of the turn being read, pinned over the transcript: a long turn pushes what was
/// asked far above what is being done about it. Clicking scrolls back to it. An older turn's
/// says when it was sent, to tell it from the newest.
struct LastPromptBar: View, Equatable {
  /// What the card takes at the top of the transcript, its margin included.
  static let room: CGFloat = 46

  let prompt: BarPrompt
  let headline: String
  let reveal: () -> Void

  /// When an older prompt was sent: the time today, with the day before that.
  private var sent: String? {
    guard !prompt.isNewest, let at = prompt.entry.at else { return nil }
    return Calendar.current.isDateInToday(at)
      ? at.formatted(date: .omitted, time: .shortened)
      : at.formatted(date: .abbreviated, time: .shortened)
  }

  @Environment(\.rewindAction) private var action
  @Environment(\.rewindOffer) private var offer

  /// `reveal` goes to `prompt`'s row, so it is the same for the same prompt.
  nonisolated static func == (a: Self, b: Self) -> Bool {
    a.prompt == b.prompt && a.headline == b.headline
  }

  var body: some View {
    HStack(spacing: 4) {
      revealButton
      if case .prompt(let text) = prompt.entry.kind {
        if let copy = CopyText.of(text) {
          CopyIconButton(
            text: copy, label: String(localized: "Copy message"), isHovering: true,
            showsChrome: false, identifier: "transcript.lastPrompt.copy"
          )
          .id(prompt.rowID)
        }
        if prompt.rowID == prompt.entry.id, prompt.entry.parentToolUseID == nil, let action {
          if let id = prompt.entry.messageID, let available = offer?.at(id), available.fork {
            forkButton("Fork conversation from here") {
              action.fork(from: id, text: text)
            }
            .disabled(!available.forkEnabled)
          } else if prompt.isNewest, action.item.session.agent != .claude,
            action.project.offersFork(action.item)
          {
            // These agents can copy the whole thread only. Never offer that on an older prompt.
            forkButton("Fork entire session") {
              if action.project.canFork(action.item) { action.project.fork(action.item) }
            }
            .disabled(!action.project.canFork(action.item))
            .help(
              action.project.forkRefusal(for: action.item)
                ?? String(localized: "Fork entire session"))
          }
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .glassEffect(.regular, in: .rect(cornerRadius: 10))
    .frame(maxWidth: ConversationColumn.card)
    .padding(.horizontal, 16)
    .padding(.top, 8)
  }

  private func forkButton(_ title: LocalizedStringKey, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      GitForkIcon().stroke(lineWidth: 1.4)
        .frame(width: 14, height: 14)
        .foregroundStyle(.secondary)
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(Text(title))
    .accessibilityLabel(Text(title))
    .accessibilityIdentifier("transcript.lastPrompt.fork")
  }

  private var revealButton: some View {
    Button(action: reveal) {
      HStack(spacing: 6) {
        Image(systemName: "arrow.turn.down.right")
        // Its own size: the headline goes first, and squeezed, "You" wrapped a letter a line.
        Text("You").fontWeight(.semibold).fixedSize()
        if let sent {
          Text(sent).monospacedDigit().fixedSize()
        }
        if let context = prompt.entry.context {
          Label(context, systemImage: "doc.text")
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
        }
        Text(headline)
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.tail)
          .layoutPriority(1)
        Spacer(minLength: 0)
        Image(systemName: "arrow.up.to.line")
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(promptText)
    .accessibilityLabel(
      sent.map { Text("Your message from \($0): \(headline)") }
        ?? Text("Your last message: \(headline)")
    )
    .accessibilityHint("Scrolls back to it")
    .accessibilityIdentifier("transcript.lastPrompt")
  }

  private var promptText: String {
    guard case .prompt(let text) = prompt.entry.kind else { return headline }
    return String(text.prefix(1000))
  }
}

/// Back to the newest output and following it, while the transcript is scrolled away. A
/// spinner while the turn still runs; a dot when output arrived since scrolling away.
struct FollowButton: View {
  let isRunning: Bool
  let hasUnseenOutput: Bool
  let follow: () -> Void

  var body: some View {
    Button(action: follow) {
      HStack(spacing: 6) {
        Image(systemName: "arrow.down")
        Text("Latest")
        if isRunning {
          ProgressView().controlSize(.mini)
        } else if hasUnseenOutput {
          Circle().fill(.tint).frame(width: 6, height: 6)
        }
      }
      .font(.callout)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .contentShape(Capsule())
      .glassEffect(.regular.interactive(), in: .capsule)
    }
    .buttonStyle(.plain)
    .help("Scroll to the newest output and keep following it")
    .accessibilityLabel(hasUnseenOutput ? "Jump to latest, new output below" : "Jump to latest")
    .accessibilityIdentifier("transcript.follow")
  }
}

extension Transcript.Entry {
  fileprivate var isPrompt: Bool {
    if case .prompt = kind { return true }
    return false
  }
}

struct EntryView: View, Equatable {
  let entry: Transcript.Entry
  /// On a subagent's call, the entries it wrote, drawn inside its card.
  var children: [Transcript.Entry] = []
  /// On a call the CLI runs as a task (a subagent, a long Bash), what it reported of it.
  var task: AgentTask?
  /// On a subagent's call, the same for the calls it made, by call.
  var childTasks: [String: AgentTask] = [:]
  /// On a subagent's call, the model its newest streamed request ran on.
  var subagentModel: String?
  /// On a call, that a request about it waits on the person now.
  var isAsked = false
  /// On a prompt, that it shows when it was sent (Settings › Appearance).
  var showsTime = false
  /// On a prompt, that it is the first of its day: a divider naming the day goes above it.
  var startsDay = false

  /// The tasks `children`'s calls run as, out of a transcript's: only theirs, so a task
  /// elsewhere changing leaves the row as it is.
  static func tasks(of children: [Transcript.Entry], in tasks: [String: AgentTask])
    -> [String: AgentTask]
  {
    guard !tasks.isEmpty else { return [:] }
    var found: [String: AgentTask] = [:]
    for child in children { found[child.id] = tasks[child.id] }
    return found
  }

  var body: some View {
    Group {
      switch entry.kind {
      case .prompt(let text):
        // The day and the time outside the bubble's hover: the copy button and the rewind
        // arrow stay beside the bubble, not out at the divider's end.
        VStack(alignment: .leading, spacing: 4) {
          if startsDay, let at = entry.at {
            DayDivider(date: at).padding(.bottom, 8)
          }
          VStack(alignment: .leading, spacing: 4) {
            if let context = entry.context {
              Label(context, systemImage: "doc.text")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if !entry.attachments.isEmpty { AttachmentRow(previews: entry.attachments) }
            PromptBubble(entry: entry, text: text)
          }
          // Beside the bubble, not on it: a prompt is often one line, and a corner button
          // would cover it. The rewind arrow, when there is one, sits further along.
          .copyOnHover(CopyText.of(text), placement: .beside, identifier: "copy.prompt")
          // A subagent's prompt is not one of the session's own: nothing to fork or rewind to.
          .rewindMenu(
            entryID: entry.id, messageID: entry.parentToolUseID == nil ? entry.messageID : nil,
            text: text)
          if showsTime, let at = entry.at {
            Text(MessageTime.clock(at, launch: ScreenshotMode.fixedNow))
              .font(.caption2)
              .foregroundStyle(.tertiary)
              .padding(.leading, 12)
              .help(at.formatted(date: .complete, time: .standard))
              .accessibilityLabel(Text("Sent \(MessageTime.stamp(at))"))
              .accessibilityIdentifier("prompt.time")
          }
        }
      case .text(let text):
        // Beside the reply, on hover. The extension calls this "Copy response" and keeps
        // the icon off the words: a corner button would cover a one-line reply.
        MarkdownView(text: text)
          .environment(\.canQuoteReply, true)
          .copyOnHover(
            CopyText.of(text), placement: .beside, label: "Copy response",
            identifier: "copy.response")
      case .thinking(let text):
        ThinkingView(
          id: entry.id, text: text, isThinking: entry.thinkingSince != nil,
          duration: entry.thinkingDuration)
      case .tool(let call) where call.kind == .question:
        QuestionCallView(call: call)
      case .tool(let call) where call.kind == .planApproval:
        PlanCallView(call: call, isAsked: isAsked)
      case .tool(let call) where call.kind == .todos:
        TodoCallView(call: call)
      case .tool(let call) where call.kind.isSubagent:
        AgentCallView(
          call: call, task: task, children: children, childTasks: childTasks,
          streamedModel: subagentModel)
      case .tool(let call):
        if case .mcp = call.kind {
          MCPCallView(call: call)
        } else {
          ToolCallView(call: call, task: task)
        }
      case .notice(let text):
        // The CLI brackets its own notes ("[Request interrupted by user]").
        Label {
          FindableText(text.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), key: "notice")
        } icon: {
          Image(systemName: "info.circle")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
      case .failure(let text):
        if let error = entry.apiError {
          APIErrorCard(entryID: entry.id, error: error)
        } else {
          Label {
            FindableText(text, key: "failure")
          } icon: {
            Image(systemName: "exclamationmark.triangle")
          }
          .font(.callout)
          .foregroundStyle(.red)
          .textSelection(.enabled)
          .padding(.trailing, 30)
          .frame(maxWidth: .infinity, alignment: .leading)
          .copyOnHover(text)
        }
      }
    }
    .padding(.leading, entry.parentToolUseID == nil ? 0 : 20)
    .environment(\.findEntryID, entry.id)
  }
}

extension TranscriptView {
  /// The thinking blocks top to bottom: the earlier providers' first, then this session's.
  static func thinkingOrder(earlier: [EarlierPart], transcript: Transcript) -> [String] {
    (earlier.compactMap(\.transcript) + [transcript]).flatMap { part in
      part.entries.compactMap { entry in
        if case .thinking = entry.kind { entry.id } else { nil }
      }
    }
  }
}

/// The find marks, read here and not in the transcript's body: a search redraws the rows that
/// draw marks, not the whole transcript.
private struct FindMarksEnvironment: ViewModifier {
  let find: TranscriptFind?

  func body(content: Content) -> some View {
    content.environment(\.transcriptFindMarks, find?.marks)
  }
}

/// Scrolls to each match a find steps to.
private struct FindStepFollower: ViewModifier {
  let find: TranscriptFind?
  let go: (TranscriptFind.Step) -> Void

  func body(content: Content) -> some View {
    content.onChange(of: find?.step) { _, step in
      if let step { go(step) }
    }
  }
}

/// The timeline rail with the turns holding a find match marked, read here so that a search
/// redraws the rail and not the transcript.
private struct FindMarkedRail: View {
  let timeline: TranscriptTimeline
  let onScreen: ClosedRange<Int>?
  let find: TranscriptFind?
  let jump: (String) -> Void

  var body: some View {
    TimelineRail(
      timeline: timeline, onScreen: onScreen,
      found: find.map { timeline.turns(containing: $0.rowsWithMatches) } ?? [], jump: jump
    )
    .equatable()
  }
}

/// Which of the transcript's thinking blocks are shown (`ThinkingDisclosureState`): a toggle
/// reaches the block and those below it, Expand All every block. A class, so the rows that
/// never think don't redraw on a toggle.
@Observable final class ThinkingDisclosure {
  private var state = ThinkingDisclosureState()
  /// The transcript's thinking blocks top to bottom, set by the transcript as it draws.
  @ObservationIgnored private var order: () -> [String] = { [] }

  func setOrder(_ order: @escaping () -> [String]) { self.order = order }

  func isExpanded(_ id: String) -> Bool { state.isExpanded(id) }

  func toggle(_ id: String) { state.toggle(id, order: order()) }

  func setAll(expanded: Bool) { state.setAll(expanded: expanded) }

  func open(_ id: String) { state.open(id) }
}

private struct ThinkingView: View {
  let id: String
  let text: String
  let isThinking: Bool
  /// Known only for thinking streamed live.
  let duration: TimeInterval?
  @Environment(\.thinkingDisclosure) private var disclosure

  /// As the extension words it.
  private var title: String {
    if isThinking { return "Thinking…" }
    if let duration { return "Thought for \(max(1, Int(duration.rounded())))s" }
    return text.isEmpty ? "Thought" : "Thinking"
  }

  /// A click toggles from this block down; ⌥-click, as on a Finder disclosure triangle, every
  /// block.
  private func toggle() {
    withAnimation(.snappy) {
      if NSEvent.modifierFlags.contains(.option) {
        disclosure.setAll(expanded: !disclosure.isExpanded(id))
      } else {
        disclosure.toggle(id)
      }
    }
  }

  var body: some View {
    if text.isEmpty {
      Label(title, systemImage: "brain")
        .font(.callout)
        .foregroundStyle(.tertiary)
    } else {
      let isExpanded = Binding(
        get: { disclosure.isExpanded(id) },
        set: { if $0 != disclosure.isExpanded(id) { toggle() } })
      DisclosureGroup(isExpanded: isExpanded) {
        FindableText(text, key: "thinking")
          .font(.callout)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          // Clear of the copy button, which would otherwise sit on the first line.
          .padding(.trailing, 30)
          .frame(maxWidth: .infinity, alignment: .leading)
          .copyOnHover(text)
      } label: {
        Label(title, systemImage: "brain")
          .font(.callout)
          .foregroundStyle(.secondary)
          // The whole row toggles, not only the chevron.
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture(perform: toggle)
          // On the header only: the text keeps its own menu, with Copy.
          .contextMenu {
            Button("Expand All Thinking") {
              withAnimation(.snappy) { disclosure.setAll(expanded: true) }
            }
            Button("Collapse All Thinking") {
              withAnimation(.snappy) { disclosure.setAll(expanded: false) }
            }
          }
      }
    }
  }
}

/// A tool call as a card: name and what it acts on, collapsed; input and result inside. One
/// the CLI runs as a task gets its controls, and reads as background while it runs there.
struct ToolCallView: View {
  let call: Transcript.ToolCall
  /// What the CLI reported of the task it runs the call as, if it made one.
  var task: AgentTask? = nil
  @Environment(\.cardDisclosure) private var cards
  private var card: CardOpen { CardOpen(id: call.id, cards: cards) }
  private var isExpanded: Bool {
    get { card.isOpen }
    nonmutating set { card.binding.wrappedValue = newValue }
  }
  @Environment(\.taskControls) private var controls

  private var state: TaskCardState {
    TaskCardState.of(result: call.result, task: task, isBackground: task?.isBackgrounded == true)
  }

  private var toolTitle: String {
    // Some Antigravity calls supply the operation only in their raw input.
    if call.name == "Tool", let variant = call.input["variant"]?.stringValue,
      !variant.isEmpty
    {
      return variant
    }
    return call.name
  }

  /// Under the header: what its task's state says that its result would not.
  private var detail: String? {
    switch state {
    case .stopped: String(localized: "Stopped")
    case .running where task?.isBackgrounded == true:
      String(localized: "Running in the background")
    default: nil
    }
  }

  private var fileChanges: [FileChange] {
    guard case .fileChange(_, let edits) = call.kind else { return [] }
    return FileChange.each(edits: edits)
  }

  var body: some View {
    let offer = TaskOffer.of(call: call, task: task, controls: controls)
    let changes = fileChanges
    let diffCounts = Self.diffCounts(for: changes)
    let readRange = Self.readRange(for: call)
    VStack(alignment: .leading, spacing: 6) {
      DisclosureGroup(isExpanded: card.binding) {
        VStack(alignment: .leading, spacing: 8) {
          // After the fact a Write's previous content is gone, so it shows as all added.
          if !changes.isEmpty {
            ForEach(changes, id: \.path) { change in
              FileChangeView(change: change)
            }
          } else if case .shell = call.kind, !call.summary.isEmpty {
            // The whole command, which the summary line may cut short.
            CodeBlock(text: call.summary, findKey: "input")
          } else {
            CodeBlock(text: call.input.prettyPrinted, findKey: "input")
          }
          if let result = call.result {
            if !result.images.isEmpty {
              ToolResultImagesView(images: result.images, callID: call.id, isLarge: true)
            }
            // Without the colour escapes a terminal would have read.
            let content = ToolOutput.cleaned(result.content)
            // Images alone are output enough.
            if !content.isEmpty || result.images.isEmpty {
              CodeBlock(
                text: content.isEmpty ? "(no output)" : content,
                isCopyable: !content.isEmpty, findKey: content.isEmpty ? nil : "output"
              )
              .foregroundStyle(result.isError ? .red : .primary)
            }
          }
        }
        .padding(.top, 6)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            TaskStatusIcon(state: state)
            VStack(alignment: .leading, spacing: 2) {
              if call.isAgentMessage {
                Label(toolTitle, systemImage: "bubble.left.and.bubble.right")
                  .fontWeight(.semibold)
                  .foregroundStyle(Color.accentColor)
                  .lineLimit(1)
              } else {
                Text(toolTitle)
                  .fontWeight(.semibold)
                  .lineLimit(1)
              }
              let summary = displayedSummary
              if !summary.isEmpty, summary != toolTitle {
                if let openInEditor, let target = Self.pathTarget(for: call) {
                  ToolPathLink(text: summary) { openInEditor(target) }
                    .accessibilityIdentifier("tool.\(call.id).path")
                } else {
                  Text(summary)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(summary)
                }
              }
            }
            let showDiffCounts = !isExpanded && diffCounts != nil
            let showReadRange = readRange != nil
            let showStop = offer.stop && task?.taskID != nil
            if showDiffCounts || showReadRange || showStop {
              Spacer(minLength: 8)
            }
            if !isExpanded, let diffCounts {
              DiffCountsView(added: diffCounts.added, removed: diffCounts.removed)
                .accessibilityIdentifier("tool.\(call.id).diffCounts")
            }
            if let readRange {
              Text(verbatim: readRange)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityIdentifier("tool.\(call.id).readRange")
            }
            if offer.stop, let taskID = task?.taskID {
              StopTaskButton(taskID: taskID)
            }
          }
          // The whole row toggles, not only the chevron.
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture { withAnimation(.snappy) { isExpanded.toggle() } }
          if let detail {
            Text(detail)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          if offer.runInBackground { RunInBackgroundLine(toolUseID: call.id) }
          if let taskID = task?.taskID { StopFailureNote(taskID: taskID) }
        }
      }
      // Opened, the card shows the whole result instead.
      if !isExpanded, let images = call.result?.images, !images.isEmpty {
        ToolResultImagesView(images: images, callID: call.id)
      }
      if !isExpanded, let preview = ToolResultPreview.of(call, task: task) {
        ToolResultPreviewView(preview: preview, callID: call.id) {
          withAnimation(.snappy) { isExpanded = true }
        }
      }
      if offer.output, let task, let taskID = task.taskID {
        TaskOutputSection(
          taskID: taskID, isRunning: task.status == .running,
          outputFile: task.outputFile ?? TaskOutput.outputFile(inResult: call.result?.content))
      }
    }
    .padding(10)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    .contextMenu {
      if let path = filePath, let openInEditor {
        Button("Open in Editor") { openInEditor(URL(filePath: path)) }
      }
    }
    // Opened by a find stepping to a match inside it.
    .modifier(OpensOnReveal(callID: call.id, isExpanded: card.binding))
    // A container, so the controls inside keep their own identifiers.
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tool.\(call.id)")
  }

  @Environment(\.openInEditor) private var openInEditor

  @Environment(\.sessionFolder) private var sessionFolder

  private var filePath: String? { Self.filePath(for: call) }

  /// The file or folder path this call acts on, across Claude, Codex, and Antigravity shapes.
  static func filePath(for call: Transcript.ToolCall) -> String? {
    switch call.kind {
    case .read(let path), .fileChange(let path, _):
      return path.isEmpty ? nil : path
    default:
      for key in [
        "file_path", "Path", "AbsolutePath", "DirectoryPath", "File", "TargetFile",
        "notebook_path", "path",
      ] {
        if let value = call.input[key]?.stringValue, !value.isEmpty {
          return value
        }
      }
      if case .other = call.kind, call.summary.hasPrefix("/") {
        return call.summary
      }
      return nil
    }
  }

  /// A file inside the session's folder by its path from there, as the extension shows it.
  static func displayedSummary(for call: Transcript.ToolCall, in folder: URL?) -> String {
    if let path = filePath(for: call), path == call.summary {
      return ContentView.abbreviated(path, relativeTo: folder)
    }
    if case .web = call.kind {
      return call.summary
    }
    return ContentView.abbreviatingPaths(in: call.summary, relativeTo: folder)
  }

  private var displayedSummary: String {
    Self.displayedSummary(for: call, in: sessionFolder)
  }

  static func diffCounts(for changes: [FileChange]) -> (added: Int, removed: Int)? {
    guard !changes.isEmpty else { return nil }
    return (
      changes.reduce(0) { $0 + $1.addedCount },
      changes.reduce(0) { $0 + $1.removedCount }
    )
  }

  /// Line range for a `Read` call (`L1–150`, `L45–`, `L10`), across Antigravity and Claude keys.
  static func readRange(for call: Transcript.ToolCall) -> String? {
    guard let (start, end) = readLines(for: call) else { return nil }
    guard let end else { return "L\(start)\u{2013}" }
    return start == end ? "L\(start)" : "L\(start)\u{2013}\(end)"
  }

  /// The first and last lines a `Read` call asked for (no last: to the end), or nil for a
  /// whole-file read.
  private static func readLines(for call: Transcript.ToolCall) -> (start: Int, end: Int?)? {
    let isRead = if case .read = call.kind { true } else { call.name == "Read" }
    guard isRead else { return nil }
    func positiveInt(_ keys: String...) -> Int? {
      for key in keys {
        if let value = call.input[key]?.intValue, value > 0 { return value }
      }
      return nil
    }
    if let start = positiveInt("StartLine", "start_line", "startLine") {
      if let end = positiveInt("EndLine", "end_line", "endLine"), end >= start {
        return (start, end)
      }
      return (start, nil)
    }
    if let end = positiveInt("EndLine", "end_line", "endLine") {
      return (1, end)
    }
    if let offset = call.input["offset"]?.intValue {
      let start = max(1, offset)
      if let limit = positiveInt("limit") { return (start, start + limit - 1) }
      return (start, nil)
    }
    if let limit = positiveInt("limit") {
      return (1, limit)
    }
    return nil
  }

  /// Where the card's path line opens the file, when that line is the path alone (a Read, a
  /// Write, an Edit, not a command naming one): at the first line read, or at an edit's new
  /// text.
  static func pathTarget(for call: Transcript.ToolCall) -> ToolPathTarget? {
    guard let path = filePath(for: call), path == call.summary else { return nil }
    var target = ToolPathTarget(path: path)
    if case .fileChange(_, let edits) = call.kind {
      for edit in edits where edit.path == path {
        if case .replace(_, let new) = edit.change, !new.isEmpty {
          target.text = new
          break
        }
      }
    } else if let (start, _) = readLines(for: call), start > 1 {
      target.line = start
    }
    return target
  }
}

struct CodeBlock: View {
  let text: String
  /// False for a placeholder such as "(no output)", which is not worth a copy button.
  var isCopyable = true
  /// The field of the transcript's find this block shows (`TranscriptSearch.Field`), to draw
  /// its matches; nil outside the transcript.
  var findKey: String? = nil
  @Environment(\.transcriptFindMarks) private var findMarks
  @Environment(\.findEntryID) private var findEntryID
  @State private var scroll = ScrollPosition()

  private static let lineHeight = NSLayoutManager().defaultLineHeight(
    for: .monospacedSystemFont(
      ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular))

  /// The line of the find's current match, when it is in this block: the block's own scroll
  /// (it is at most 240 points tall) is moved there, or the match would stay out of sight.
  private var currentLine: Int? {
    guard let findKey,
      let current = findMarks?.ranges(in: text, entryID: findEntryID, key: findKey)?.current
    else { return nil }
    return LineIndex(text).line(containing: current.location)
  }

  var body: some View {
    ScrollView([.vertical, .horizontal]) {
      FindableText(text, key: findKey ?? "")
        .font(.callout.monospaced())
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
    .scrollPosition($scroll)
    .onChange(of: currentLine, initial: true) { _, line in
      guard let line else { return }
      scroll.scrollTo(y: max(0, CGFloat(line) * Self.lineHeight - 60))
    }
    .frame(maxHeight: 240)
    .fixedSize(horizontal: false, vertical: true)
    .background(.background.tertiary, in: RoundedRectangle(cornerRadius: 6))
    .copyOnHover(isCopyable ? text : nil)
  }
}

/// Where a hover copy button sits. The extension hides every one of these until the pointer
/// is over the thing it copies.
enum CopyPlacement {
  static let side: CGFloat = 22
  static let gap: CGFloat = 6
  static let bottom: CGFloat = 4
  static let height = side + bottom
  /// What `.beside` takes from the text's width. The Metal transcript leaves it too, so a
  /// reply breaks its lines at the same words in both.
  static let room = side + gap

  /// The top-trailing corner of a block, over a chip so it stays readable on the text.
  case corner
  /// The bottom edge, beside the text. A corner would cover a one-line turn.
  case beside
}

/// Blank text is not worth a button. The words copied are the original, not the trimmed ones.
enum CopyText {
  static func of(_ text: String) -> String? {
    // Asked at every pass of the row a reply streams into: no trimmed copy of the reply.
    text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
      ? text : nil
  }
}

extension View {
  /// A copy button out of sight until the pointer is over the view, as in the extension.
  /// Nil text leaves the view as it is.
  func copyOnHover(
    _ text: String?, placement: CopyPlacement = .corner, label: String = "Copy",
    identifier: String = "copy"
  ) -> some View {
    modifier(CopyOnHover(text: text, placement: placement, label: label, identifier: identifier))
  }
}

private struct CopyOnHover: ViewModifier {
  let text: String?
  var placement: CopyPlacement = .corner
  var label = "Copy"
  var identifier = "copy"

  @State private var isHovering = false

  @ViewBuilder func body(content: Content) -> some View {
    switch placement {
    case .corner:
      content
        .overlay(alignment: .topTrailing) {
          if let text { CopyIconButton(text: text, label: label, isHovering: isHovering) }
        }
        .rowHoverTracked { isHovering = $0 }
    case .beside:
      if let text {
        HStack(alignment: .bottom, spacing: CopyPlacement.gap) {
          content
          CopyIconButton(
            text: text, label: label, isHovering: isHovering, showsChrome: false,
            identifier: identifier
          )
          .padding(.bottom, CopyPlacement.bottom)
        }
        .rowHoverTracked { isHovering = $0 }
      } else {
        content
      }
    }
  }
}

/// The extension's copy icon: `doc.on.doc` until it lands, then a check for a moment.
/// In the accessibility tree all along, as the rewind arrow is, whether or not it is on screen.
private struct CopyIconButton: View {
  let text: String
  var label: String
  var isHovering: Bool
  /// A filled chip. Corner buttons sit on the text they copy; a bare icon would get lost in it.
  var showsChrome = true
  var identifier = "copy"

  @State private var didCopy = false
  @FocusState private var isFocused: Bool

  private var isShown: Bool { isHovering || didCopy || isFocused }

  var body: some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      didCopy = true
    } label: {
      Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
        .font(showsChrome ? .caption : .callout)
        .foregroundStyle(.secondary)
        .frame(width: CopyPlacement.side, height: CopyPlacement.side)
        .background {
          if showsChrome {
            RoundedRectangle(cornerRadius: 4).fill(.background.secondary)
          }
        }
        .overlay {
          if showsChrome {
            RoundedRectangle(cornerRadius: 4).strokeBorder(.separator)
          }
        }
        .contentTransition(.symbolEffect(.replace))
    }
    .buttonStyle(.plain)
    .focused($isFocused)
    .help(label)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
    .padding(showsChrome ? 4 : 0)
    .opacity(isShown ? 1 : 0)
    // Opacity would otherwise drop it from the tree. It has to stay findable before the
    // pointer is over it, as the rewind arrow is.
    .accessibilityHidden(false)
    .animation(.easeOut(duration: 0.15), value: isShown)
    .task(id: didCopy) {
      guard didCopy else { return }
      try? await Task.sleep(for: .seconds(1.5))
      didCopy = false
    }
  }
}

extension EnvironmentValues {
  /// The folder the session in this window works in, for showing paths relative to it.
  @Entry var sessionFolder: URL?
  /// Opens a file in this window's editor; nil where there is none (the review window).
  @Entry var openInEditor: OpenInEditorAction?
  /// The runner the session's files are on, by name; nil for this Mac's. Its paths show as
  /// text, not links: none of them is a file here (remote sessions spec §4).
  @Entry var runnerName: String?
  /// Set by the transcript; one made here would be a new instance on every read.
  @Entry var thinkingDisclosure = ThinkingDisclosure()
  /// The short name of the agent running this session, for question cards.
  @Entry var agentName = "Claude"
}

/// Equal per workspace rather than a bare closure, which SwiftUI cannot compare: every
/// tool card reads it, and a new closure on each update would redraw them all.
struct OpenInEditorAction: Equatable {
  let workspace: Workspace

  func callAsFunction(_ url: URL) { workspace.open(url) }

  /// The file, with the caret on the link's line if it names one.
  func callAsFunction(_ link: FileLink) {
    guard let document = workspace.open(URL(filePath: link.path)),
      let offset = link.offset(in: document.storage.string)
    else { return }
    document.select(NSRange(location: offset, length: 0))
  }

  /// The file a tool card names, with the caret at its edit's new text if the file still
  /// holds it, else at the line the card read from.
  func callAsFunction(_ target: ToolPathTarget) {
    guard let document = workspace.open(URL(filePath: target.path)) else { return }
    let text = document.storage.string
    if let needle = target.text {
      let found = (text as NSString).range(of: needle)
      if found.location != NSNotFound {
        document.select(NSRange(location: found.location, length: 0))
        return
      }
    }
    if let line = target.line,
      let offset = FileLink(path: target.path, line: line).offset(in: text)
    {
      document.select(NSRange(location: offset, length: 0))
    }
  }

  static func == (a: Self, b: Self) -> Bool { a.workspace === b.workspace }
}

/// Where a tool card's path opens its file.
struct ToolPathTarget: Equatable {
  let path: String
  /// 1-based: the first line a Read asked for.
  var line: Int? = nil
  /// An edit's replacement text, looked for in the file once it is open.
  var text: String? = nil
}

/// A tool card's path, kept grey so a transcript of edits is not a page of links, and
/// underlined under the pointer; a click opens the file, the rest of the row still folds.
private struct ToolPathLink: View {
  let text: String
  let open: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: open) {
      Text(text)
        .font(.callout.monospaced())
        .foregroundStyle(.secondary)
        .underline(isHovered)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .buttonStyle(.plain)
    .pointerStyle(.link)
    .rowHoverTracked { isHovered = $0 }
    .help("Open \(text) in the editor")
  }
}

extension EnvironmentValues {
  @Entry var promptOrigins = PromptOrigins()
}

private struct OriginLabel: View {
  let origin: PromptOrigin

  var body: some View {
    Group {
      if let id = origin.sessionID, let (project, item) = OpenSessions.shared.locate(id) {
        Button {
          project.select(item)
          project.workspace.window?.makeKeyAndOrderFront(nil)
        } label: {
          label
        }
        .buttonStyle(.plain)
        .help("Show sending session")
      } else {
        label
      }
    }
    .font(.caption.weight(.medium))
    .foregroundStyle(Color.accentColor)
  }

  private var label: some View {
    HStack(spacing: 5) {
      Label("Agent via MCP", systemImage: "bubble.left.and.bubble.right")
      if let title = origin.title { Text(verbatim: title).lineLimit(1) }
      if let provider = origin.provider { Text(verbatim: provider) }
      if let id = origin.sessionID { Text(id.prefix(8)).monospaced() }
    }
  }
}

private struct PromptBubble: View {
  @Environment(\.promptOrigins) private var origins
  let entry: Transcript.Entry
  let text: String

  var body: some View {
    if !text.isEmpty {
      let origin = origins.origin(for: entry)
      VStack(alignment: .leading, spacing: 5) {
        if let origin { OriginLabel(origin: origin) }
        FindableText(text, key: "prompt").textSelection(.enabled)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(in: RoundedRectangle(cornerRadius: 8))
      .backgroundStyle(
        origin == nil
          ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(Color.accentColor.opacity(0.1)))
    }
  }
}

/// A prompt sent while a turn ran, waiting for the CLI to take it: dimmed, labelled, and
/// taken back with ×, or sent at once with ↑, which stops the turn.
struct QueuedPromptView: View {
  @Environment(\.promptOrigins) private var origins
  let prompt: QueuedPrompt
  let cancel: (() -> Void)?
  let sendNow: (() -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Label("Queued", systemImage: "clock")
        if let origin = origins.pending[prompt.uuid] { OriginLabel(origin: origin) }
        if let context = prompt.context {
          Label(context, systemImage: "doc.text")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      if !prompt.attachments.isEmpty { AttachmentRow(previews: prompt.attachments, size: 40) }
      HStack(alignment: .top, spacing: 8) {
        Text(prompt.text)
          .textSelection(.enabled)
          .foregroundStyle(.secondary)
        QueuedEditButton(prompt: prompt)
        if let sendNow {
          Button("Send Now", systemImage: "arrow.up.circle.fill", action: sendNow)
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help("Stop the turn and send this now (Esc)")
            .accessibilityIdentifier("queued.sendNow")
        }
        if let cancel {
          Button("Cancel", systemImage: "xmark.circle.fill", action: cancel)
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
            .help("Don't send this message")
            .accessibilityIdentifier("queued.cancel")
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
      .overlay(
        RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
          .foregroundStyle(.separator))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("queued.\(prompt.uuid)")
  }
}

/// Where a moved session's earlier conversation ends and the next provider's begins.
private struct MovedDivider: View {
  let from: AgentKind
  let to: AgentKind

  var body: some View {
    HStack(spacing: 8) {
      line
      Label {
        Text("Moved to \(to.name)")
      } icon: {
        AgentIcon(agent: to)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize()
      line
    }
    .padding(.vertical, 8)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text("Moved from \(from.name) to \(to.name)"))
  }

  private var line: some View {
    Rectangle().fill(.separator).frame(height: 1)
  }
}

/// Above the first message of a day: the day, between two rules, as `MovedDivider` is drawn.
private struct DayDivider: View {
  let date: Date

  var body: some View {
    HStack(spacing: 8) {
      line
      Text(MessageTime.day(date))
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize()
      line
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("transcript.day")
  }

  private var line: some View {
    Rectangle().fill(.separator).frame(height: 1)
  }
}

extension Transcript {
  /// What the turn is held up by, said instead of a verb.
  var workingStatus: String? {
    if let retry {
      return switch (retry.attempt, retry.maxRetries) {
      case (let attempt?, let max?): String(localized: "Retrying (\(attempt)/\(max))")
      default: String(localized: "Retrying")
      }
    }
    return isCompacting ? String(localized: "Compacting") : nil
  }
}
