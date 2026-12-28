import DrakarRemote
import DrakarRender
import SwiftUI

/// Where the keyboard is in a session: in a pending card, named by its request, or in the
/// composer.
enum SessionFocus: Hashable {
  case answer(String, String)
  case composer
}

/// One session's transcript, live while it is open, ending with what it waits on, and the
/// composer under it (spec §6.1).
struct SessionView: View {
  let sessionID: String
  @Environment(AppModel.self) private var model
  @FocusState private var focus: SessionFocus?
  /// This screen, among those that may show the session.
  @State private var viewer = UUID()
  /// The person reads the end, which then stays in sight as it grows; scrolled up, what
  /// streams in moves nothing.
  @State private var readsEnd = true
  /// What moves the transcript: a hand, an animation, or at rest, layout alone.
  @State private var phase = ScrollPhase.idle
  @State private var showsTeam = false

  private var session: WireSession? { model.sessions.first { $0.id == sessionID } }
  private var transcript: AppModel.Transcript? { model.transcripts[sessionID] }
  private var asks: [WireAttention] { model.attention(for: sessionID) }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        // Not lazy: a page holds 60 items at most, and a lazy stack blanks when an item it
        // holds grows while scrolled to the end (seen on iOS 26 with a streaming text).
        VStack(alignment: .leading, spacing: 12) {
          ConnectionBanner()
          if transcript?.hasEarlier == true {
            Button("Load Earlier") { Task { await model.loadEarlier(sessionID) } }
              .frame(maxWidth: .infinity)
          }
          if let error = transcript?.error {
            Text(error).foregroundStyle(.secondary)
          } else if transcript?.loaded != true {
            ProgressView().frame(maxWidth: .infinity)
          }
          ForEach(transcript?.items ?? []) { item in
            ItemView(item: item).id(item.id)
          }
          if transcript?.isRunning == true {
            HStack {
              ProgressView()
              Text("Working…").foregroundStyle(.secondary)
            }
          }
          // With large text or a keyboard the cards can be taller than the screen.
          ForEach(asks, id: \.key) { item in
            PendingCard(item: item)
              .environment(\.sessionFocus, $focus)
          }
          Color.clear.frame(height: 1).id("end")
        }
        .padding()
      }
      .background(Color.ground)
      .defaultScrollAnchor(.bottom)
      .defaultScrollAnchor(.top, for: .alignment)
      .onChange(of: transcript?.items.last) { _, _ in
        guard readsEnd else { return }
        withAnimation { followTail(proxy) }
      }
      .task(id: transcript?.loaded) {
        guard transcript?.loaded == true else { return }
        await Task.yield()
        // Run again as its tab comes back: the place someone read at is kept.
        guard !Task.isCancelled, readsEnd else { return }
        followTail(proxy)
      }
      .onChange(of: asks.map(\.key)) { old, new in
        // Something new to answer; one answered or dropped moves nothing.
        guard readsEnd, !Set(new).isSubset(of: old) else { return }
        withAnimation { followTail(proxy) }
      }
      .onChange(of: focus) { _, _ in withAnimation { revealFocus(proxy) } }
      // The keyboard comes up after the focus moves, and the composer grows as it is typed in.
      // Both only move the scroll view's inset, the composer being drawn over it: read at the
      // end, the transcript stays at its end.
      .onScrollPhaseChange { _, new in phase = new }
      .onScrollGeometryChange(for: Viewport.self) { geometry in
        // Not `containerSize`, which leaves the insets out already.
        Viewport(
          height: geometry.visibleRect.height - geometry.contentInsets.top
            - geometry.contentInsets.bottom,
          content: geometry.contentSize.height,
          offset: geometry.contentOffset.y,
          toEnd: geometry.contentSize.height + geometry.contentInsets.bottom
            - geometry.visibleRect.maxY)
      } action: { old, new in
        if let reads = new.readsEnd(after: old, in: phase), reads != readsEnd {
          withAnimation(.snappy) { readsEnd = reads }
        }
        guard new.height < old.height else { return }
        withAnimation {
          if old.isAtEnd { followTail(proxy) }
          revealFocus(proxy)
        }
      }
      .overlay(alignment: .bottom) {
        if !readsEnd {
          Button("Jump to Latest", systemImage: "arrow.down") {
            readsEnd = true
            withAnimation { proxy.scrollTo("end", anchor: .bottom) }
          }
          .labelStyle(.iconOnly)
          .font(.body.weight(.semibold))
          // Something waits for an answer down there.
          .foregroundStyle(asks.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
          .frame(width: 44, height: 44)
          .contentShape(.circle)
          .glassEffect(.regular.interactive(), in: .circle)
          .buttonStyle(.plain)
          .padding(.bottom, 8)
          .transition(.scale(scale: 0.8).combined(with: .opacity))
        }
      }
      // Over the transcript's end, as the Mac's composer: what scrolls under the card stays
      // in sight through its glass.
      .safeAreaInset(edge: .bottom, spacing: 0) {
        SessionFooter(
          sessionID: sessionID, session: session, transcript: transcript, focus: $focus,
          sending: { readsEnd = true })
      }
    }
    .navigationTitle(session?.shownTitle ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let session {
        if let team = session.team {
          Button("Team", systemImage: team.isSolo ? "person" : "person.3") { showsTeam = true }
            .badge(team.waiting)
            .tint(team.waiting > 0 ? .orange : nil)
            .accessibilityValue(team.name ?? String(localized: "Solo"))
        }
        SessionMenu(session: session)
      }
    }
    .sheet(isPresented: $showsTeam) {
      TeamView(sessionID: sessionID) { model.show($0) }
    }
    .onAppear { model.follow(sessionID, for: viewer) }
    .onDisappear { model.unfollow(sessionID, for: viewer) }
  }

  /// To the end, unless an answer is being typed in a card: what streams in meanwhile must not
  /// take it off the screen.
  private func followTail(_ proxy: ScrollViewProxy) {
    if case .answer = focus { return }
    proxy.scrollTo("end", anchor: .bottom)
  }

  private func revealFocus(_ proxy: ScrollViewProxy) {
    switch focus {
    case .answer:
      if let focus { proxy.scrollTo(focus, anchor: .center) }
    case .composer where !asks.isEmpty:
      proxy.scrollTo("end", anchor: .bottom)
    case .composer, nil:
      break
    }
  }
}

/// What a transcript has to show itself in, how much there is of it, where it is scrolled to
/// and how far its end is below what shows.
struct Viewport: Equatable {
  var height: CGFloat
  var content: CGFloat
  var offset: CGFloat
  var toEnd: CGFloat

  var isAtEnd: Bool { toEnd < 40 }

  /// Whether the person reads the end now; nil when this move does not say. Away from the end
  /// by scrolling up by hand, however slowly and whatever streams in meanwhile; or by a long
  /// animated way up through the same content (VoiceOver, a tap on the status bar). Text that
  /// grows, a page put above, the keyboard, a first layout and the animation that follows the
  /// end all leave it as it was.
  func readsEnd(after old: Viewport, in phase: ScrollPhase) -> Bool? {
    if isAtEnd { return true }
    guard offset < old.offset else { return nil }
    switch phase {
    case .tracking, .interacting, .decelerating:
      return false
    case .animating:
      return content == old.content && height == old.height && toEnd > height / 2 ? false : nil
    default:
      return nil
    }
  }
}

extension EnvironmentValues {
  @Entry var sessionFocus: FocusState<SessionFocus?>.Binding? = nil
}

/// One thing the session waits on, answerable here, at the end of its transcript.
private struct PendingCard: View {
  let item: WireAttention

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let text = item.headline {
        Text(text).font(.footnote)
      }
      // A reply to an ask is the composer's work here, but it would go to the lead: a
      // teammate's question is answered on its own.
      if item.pending != nil || item.noteID != nil || item.session.place == .background {
        AnswerControls(item: item)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.orange.opacity(0.12), in: .rect(cornerRadius: 10))
  }
}

/// One transcript entry as the phone draws it.
struct ItemView: View {
  let item: Item

  var body: some View {
    Group {
      switch item.kind {
      case .prompt:
        // As the Mac's bubble: grey, as wide as what it says.
        Text(item.text ?? "")
          .textSelection(.enabled)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
      case .queued:
        VStack(alignment: .leading, spacing: 4) {
          Label("Queued", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
          Text(item.text ?? "")
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
            .overlay {
              RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                .foregroundStyle(.separator)
            }
        }
      case .text:
        MarkdownText(markdown: item.text ?? "")
      case .thinking:
        DisclosureGroup {
          Text(item.text ?? "").font(.callout).foregroundStyle(.secondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
          Label("Thinking", systemImage: "brain").font(.callout).foregroundStyle(.secondary)
        }
        .disclosureGroupStyle(.transcriptRow)
      case .tool:
        if let tool = item.tool { ToolView(tool: tool) }
      case .notice:
        Text(item.text ?? "").font(.callout).foregroundStyle(.secondary)
      case .failure:
        Label(item.text ?? "", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      case .unknown:
        EmptyView()
      }
    }
    .padding(.leading, item.isSubagent ? 16 : 0)
  }
}

/// A tool call as a card, as on the Mac: how it went, its name and what it acts on; open, its
/// output or its diff.
struct ToolView: View {
  let tool: Tool

  var body: some View {
    DisclosureGroup {
      VStack(alignment: .leading, spacing: 6) {
        if let diff = tool.diff {
          DiffView(lines: diff, more: tool.moreLines)
        }
        if let output = tool.output {
          Text(output + (tool.outputTruncated ? "\n…" : ""))
            .font(.caption.monospaced())
            .foregroundStyle(tool.status == .failed ? .red : .primary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color.inset, in: .rect(cornerRadius: 6))
        }
        if tool.diff == nil, tool.output == nil {
          Text("Nothing to show.").font(.caption).foregroundStyle(.secondary)
        }
      }
    } label: {
      HStack(spacing: 8) {
        statusMark.frame(width: 18)
        VStack(alignment: .leading, spacing: 2) {
          Text(tool.name).font(.callout.weight(.semibold)).lineLimit(1)
          if let target = tool.target {
            Text(target)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .truncationMode(.middle)
          }
        }
        Spacer(minLength: 8)
        if let counts { DiffCounts(added: counts.added, removed: counts.removed) }
      }
    }
    .disclosureGroupStyle(.transcriptRow)
    .padding(10)
    .background(Color.card, in: .rect(cornerRadius: 10))
    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
  }

  /// The lines a change added and removed, when the Mac sent the whole diff.
  private var counts: (added: Int, removed: Int)? {
    guard let diff = tool.diff, tool.moreLines == 0 else { return nil }
    let added = diff.count { $0.kind == .added }
    let removed = diff.count { $0.kind == .removed }
    return added + removed > 0 ? (added, removed) : nil
  }

  /// How the call went, where the Mac's card says it; what kind of call it is while that is
  /// not known.
  @ViewBuilder private var statusMark: some View {
    switch tool.status {
    case .running: ProgressView().controlSize(.small)
    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
    case .denied: Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
    case .unknown: Image(systemName: symbol).foregroundStyle(.secondary)
    }
  }

  private var symbol: String {
    switch tool.kind {
    case .shell: "terminal"
    case .read: "doc.text"
    case .search: "magnifyingglass"
    case .fileChange: "pencil"
    case .web: "globe"
    case .subagent: "person.2"
    case .question: "questionmark.bubble"
    case .planApproval: "list.bullet.clipboard"
    case .todos: "checklist"
    case .mcp: "point.3.connected.trianglepath.dotted"
    case .other: "wrench.and.screwdriver"
    }
  }
}

/// "+12 −3" at the end of a closed change's header.
private struct DiffCounts: View {
  let added: Int
  let removed: Int

  var body: some View {
    HStack(spacing: 4) {
      if added > 0 { Text(verbatim: "+\(added)").foregroundStyle(.green) }
      if removed > 0 { Text(verbatim: "−\(removed)").foregroundStyle(.red) }
    }
    .font(.caption.monospacedDigit())
    .fixedSize()
    .accessibilityElement()
    .accessibilityLabel("\(added) added, \(removed) removed")
  }
}

/// A disclosure row drawn in the label colours rather than the accent: iOS tints a stock
/// `DisclosureGroup` label, and the purple accent under `.secondary` is near black in dark mode.
struct TranscriptRowDisclosureStyle: DisclosureGroupStyle {
  func makeBody(configuration: Configuration) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(.snappy) { configuration.isExpanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          configuration.label.frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      if configuration.isExpanded { configuration.content }
    }
  }
}

extension DisclosureGroupStyle where Self == TranscriptRowDisclosureStyle {
  static var transcriptRow: TranscriptRowDisclosureStyle { .init() }
}

struct DiffView: View {
  let lines: [DrakarRemote.DiffLine]
  let more: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        switch line.kind {
        case .gap, .unknown:
          Text("⋯").font(.caption.monospaced()).foregroundStyle(.secondary).padding(.vertical, 2)
        default:
          Text(prefix(line) + line.text)
            .font(.caption.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(line))
        }
      }
      if more > 0 {
        Text("\(more) more lines on the Mac").font(.caption).foregroundStyle(.secondary).padding(
          .top, 4)
      }
    }
    .padding(6)
    .background(Color.inset, in: .rect(cornerRadius: 6))
  }

  private func prefix(_ line: DrakarRemote.DiffLine) -> String {
    switch line.kind {
    case .added: "+ "
    case .removed: "- "
    default: "  "
    }
  }

  private func background(_ line: DrakarRemote.DiffLine) -> Color {
    switch line.kind {
    case .added: .green.opacity(0.15)
    case .removed: .red.opacity(0.15)
    default: .clear
    }
  }
}

/// The agent's markdown, in blocks as the Mac reads it (`DrakarRender`), each drawn simply.
struct MarkdownText: View {
  let markdown: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(MarkdownBlock.parse(markdown).enumerated()), id: \.offset) { _, block in
        view(for: block)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func view(for block: MarkdownBlock) -> some View {
    switch block {
    case .heading(let level, let text):
      Text(inline(text)).font(level <= 2 ? .title3.bold() : .headline)
    case .paragraph(let text):
      Text(inline(text))
    case .code(_, let text):
      ScrollView(.horizontal) {
        Text(text).font(.caption.monospaced()).textSelection(.enabled).padding(8)
      }
      .background(Color.card, in: .rect(cornerRadius: 6))
    case .listItem(let marker, let indent, let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(marker ?? "•").foregroundStyle(.secondary)
        Text(inline(text))
      }
      .padding(.leading, CGFloat(indent) * 12)
    case .quote(let text):
      Text(inline(text))
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 2) }
    case .table(let header, _, let rows):
      // In columns, as the Mac draws it. Up to three share the width; more keep a width each
      // and scroll sideways, where a column squeezed to a few letters would not read.
      if header.count <= 3 {
        tableGrid(header: header, rows: rows, column: nil)
          .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
      } else {
        ScrollView(.horizontal) { tableGrid(header: header, rows: rows, column: 150) }
          .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
      }
    case .rule:
      Divider()
    case .directive(let name, let attributes):
      Text(MarkdownSection.directiveTitle(name: name, attributes: attributes)).font(.headline)
    case .image(let alt, _):
      Label(alt.isEmpty ? String(localized: "Image") : alt, systemImage: "photo")
        .foregroundStyle(.secondary)
    @unknown default:
      EmptyView()
    }
  }

  private func tableGrid(header: [String], rows: [[String]], column: CGFloat?) -> some View {
    Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
      GridRow {
        ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
          tableCell(cell, width: column).fontWeight(.semibold)
        }
      }
      Divider().gridCellUnsizedAxes(.horizontal)
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
            tableCell(cell, width: column)
          }
        }
      }
    }
    .padding(8)
    .frame(maxWidth: column == nil ? .infinity : nil, alignment: .leading)
  }

  private func tableCell(_ text: String, width: CGFloat?) -> some View {
    Text(inline(text))
      .font(.caption)
      .frame(width: width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func inline(_ text: String) -> AttributedString {
    (try? AttributedString(
      markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
  }
}

/// Under the transcript: the composer, or the sentence saying why there is none. What the
/// session waits on is in the transcript, which scrolls (`PendingCard`).
struct SessionFooter: View {
  let sessionID: String
  let session: WireSession?
  let transcript: AppModel.Transcript?
  let focus: FocusState<SessionFocus?>.Binding
  let sending: () -> Void
  @Environment(AppModel.self) private var model

  private var asks: [WireAttention] { model.attention(for: sessionID) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      // Open on Mac, from here or the menu: its progress and its refusal.
      if model.inFlight.contains("\(sessionID)/open") {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
      if let refusal = model.refusals["\(sessionID)/open"] {
        Text(refusal).font(.footnote).foregroundStyle(.red)
      }
      if let session {
        if let reason = Self.noComposer(session) {
          Text(reason).font(.footnote).foregroundStyle(.secondary)
          // Why Open on Mac is off, here, in a card or in the menu.
          if session.place == .background, let refusal = model.writeRefusal {
            Text(refusal).font(.footnote).foregroundStyle(.secondary)
          }
          if session.place == .background, asks.isEmpty {
            Button("Open on Mac", systemImage: "macwindow") {
              Task {
                await model.perform(.takeIntoWindow(sessionID: sessionID), key: "\(sessionID)/open")
              }
            }
            .buttonStyle(.bordered)
            .disabled(model.writeRefusal != nil)
          }
        } else {
          Composer(session: session, transcript: transcript, focus: focus, sending: sending)
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    // The composer is a card of its own; a sentence needs a bar under it to read.
    .background { if hasSentence { Rectangle().fill(.bar).ignoresSafeArea() } }
  }

  /// Something is written here outside the composer's card.
  private var hasSentence: Bool {
    model.inFlight.contains("\(sessionID)/open") || model.refusals["\(sessionID)/open"] != nil
      || session.map { Self.noComposer($0) != nil } == true
  }

  /// Why `session` takes no message from here, as the Mac would say it; nil when it does.
  static func noComposer(_ session: WireSession) -> String? {
    if session.followedOnly || session.place == .elsewhere {
      return String(localized: "Runs in \(session.heldBy ?? "another app"). Write to it there.")
    }
    if session.place == .background {
      return String(localized: "In the background on your Mac: open it in its window to write.")
    }
    return nil
  }
}

/// The session's menu: Open on Mac for a background one, End Session behind a confirmation.
struct SessionMenu: View {
  let session: WireSession
  @Environment(AppModel.self) private var model
  @State private var ending = false

  var body: some View {
    Menu("More", systemImage: "ellipsis.circle") {
      if session.place == .background {
        Button("Open on Mac", systemImage: "macwindow") {
          Task {
            await model.perform(.takeIntoWindow(sessionID: session.id), key: "\(session.id)/open")
          }
        }
        .disabled(model.writeRefusal != nil)
      }
      if session.place != .elsewhere, !session.followedOnly {
        Button("End Session…", systemImage: "xmark.circle", role: .destructive) { ending = true }
          .disabled(model.writeRefusal != nil)
      }
    }
    .confirmationDialog(
      "End \(session.shownTitle)?", isPresented: $ending, titleVisibility: .visible
    ) {
      Button("End Session", role: .destructive) {
        Task { await model.perform(.end(sessionID: session.id), key: AppModel.endKey(session.id)) }
      }
      .disabled(model.writeRefusal != nil)
    } message: {
      Text("Its agent stops. Its tab stays open on your Mac.")
    }
  }
}
