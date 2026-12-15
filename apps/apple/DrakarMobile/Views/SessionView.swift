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

  private var session: WireSession? { model.sessions.first { $0.id == sessionID } }
  private var transcript: AppModel.Transcript? { model.transcripts[sessionID] }
  private var asks: [WireAttention] { model.attention(for: sessionID) }

  var body: some View {
    VStack(spacing: 0) {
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
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .onChange(of: transcript?.items.last) { _, _ in
          withAnimation { followTail(proxy) }
        }
        .task(id: transcript?.loaded) {
          guard transcript?.loaded == true else { return }
          await Task.yield()
          guard !Task.isCancelled else { return }
          followTail(proxy)
        }
        .onChange(of: asks.map(\.key)) { old, new in
          // Something new to answer; one answered or dropped moves nothing.
          guard !Set(new).isSubset(of: old) else { return }
          withAnimation { followTail(proxy) }
        }
        .onChange(of: focus) { _, _ in withAnimation { revealFocus(proxy) } }
        // The keyboard comes up after the focus moves, and the composer grows as it is typed in.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
          geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
        } action: { old, new in
          guard new < old else { return }
          withAnimation { revealFocus(proxy) }
        }
      }
      SessionFooter(
        sessionID: sessionID, session: session, transcript: transcript, focus: $focus)
    }
    .navigationTitle(session?.shownTitle ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let session { SessionMenu(session: session) }
    }
    .task { await model.follow(sessionID) }
    .onDisappear { model.unfollow(sessionID) }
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

extension EnvironmentValues {
  @Entry var sessionFocus: FocusState<SessionFocus?>.Binding? = nil
}

/// One thing the session waits on, answerable here, at the end of its transcript.
private struct PendingCard: View {
  let item: WireAttention

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let text = item.text {
        Text(text).font(.footnote)
      }
      // A reply to an ask is the composer's work here.
      if item.pending != nil || item.session.place == .background {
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
      case .prompt, .queued:
        Text(item.text ?? "")
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            .tint.opacity(item.kind == .queued ? 0.06 : 0.12), in: .rect(cornerRadius: 12)
          )
          .overlay(alignment: .topTrailing) {
            if item.kind == .queued {
              Text("Queued").font(.caption2).foregroundStyle(.secondary).padding(6)
            }
          }
      case .text:
        MarkdownText(markdown: item.text ?? "")
      case .thinking:
        DisclosureGroup {
          Text(item.text ?? "").font(.callout).foregroundStyle(.secondary)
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

/// A tool call, closed: what it did and how it went; open, its output or its diff.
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
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
        if tool.diff == nil, tool.output == nil {
          Text("Nothing to show.").font(.caption).foregroundStyle(.secondary)
        }
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
        VStack(alignment: .leading, spacing: 2) {
          Text(tool.name).font(.callout.bold())
          if let target = tool.target {
            Text(target).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
          }
        }
        Spacer()
        statusMark
      }
    }
    .disclosureGroupStyle(.transcriptRow)
  }

  @ViewBuilder private var statusMark: some View {
    switch tool.status {
    case .running: ProgressView().controlSize(.small)
    case .done: Image(systemName: "checkmark").foregroundStyle(.green)
    case .failed: Image(systemName: "xmark").foregroundStyle(.red)
    case .denied: Image(systemName: "hand.raised").foregroundStyle(.orange)
    case .unknown: EmptyView()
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
    .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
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
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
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
      VStack(alignment: .leading, spacing: 4) {
        Text(header.joined(separator: " · ")).font(.caption.bold())
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          Text(row.joined(separator: " · ")).font(.caption)
        }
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
          Composer(sessionID: sessionID, transcript: transcript, focus: focus)
        }
      }
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .background(.bar)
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

/// The composer (spec §6.1): Send, which queues behind a running turn; Stop while it runs;
/// Send Now when a prompt is queued. The text clears only once the Mac has it.
struct Composer: View {
  let sessionID: String
  let transcript: AppModel.Transcript?
  let focus: FocusState<SessionFocus?>.Binding
  @Environment(AppModel.self) private var model
  @State private var text = ""

  private var key: String { "\(sessionID)/composer" }
  private var running: Bool { transcript?.isRunning == true }
  private var queued: [Item] { transcript?.list.queued ?? [] }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let refusal = model.workRefusal {
        Text(refusal).font(.footnote).foregroundStyle(.secondary)
      }
      if let refusal = model.refusals[key] {
        Text(refusal).font(.footnote).foregroundStyle(.red)
      }
      HStack(alignment: .bottom, spacing: 8) {
        TextField(running ? "Queue a message" : "Message", text: $text, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(1...6)
          .focused(focus, equals: SessionFocus.composer)
        if running {
          Button("Stop", systemImage: "stop.circle.fill") {
            Task { await model.perform(.stop(sessionID: sessionID), key: key) }
          }
          .labelStyle(.iconOnly)
          .font(.title2)
          .tint(.red)
        }
        Button("Send", systemImage: "arrow.up.circle.fill") { send() }
          .labelStyle(.iconOnly)
          .font(.title2)
          .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if running, !queued.isEmpty {
        Button("Send Now", systemImage: "forward.end") {
          Task { await model.perform(.sendNow(sessionID: sessionID), key: key) }
        }
        .font(.footnote)
      }
    }
    .disabled(model.workRefusal != nil || model.inFlight.contains(key))
  }

  private func send() {
    let sent = text
    Task {
      if case .sent? = await model.perform(.send(sessionID: sessionID, text: sent), key: key) {
        if text == sent { text = "" }
      }
    }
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
        Task { await model.perform(.end(sessionID: session.id), key: "\(session.id)/composer") }
      }
      .disabled(model.writeRefusal != nil)
    } message: {
      Text("Its agent stops. Its tab stays open on your Mac.")
    }
  }
}
