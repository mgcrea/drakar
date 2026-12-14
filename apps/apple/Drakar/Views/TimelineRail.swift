import DrakarKit
import SupportKitChrome
import SwiftUI

/// The conversation at a glance, down the transcript's trailing edge: each prompt a tick in
/// the accent, what the agent did about it a bar as long as its rows, marks where files
/// changed, a failure landed or a question was put, a line where a new day starts, and a
/// bracket over what is on screen. Hovering names a turn and when it was; clicking or dragging
/// scrolls to it.
///
/// `Equatable` on what it draws, so the transcript's deltas redraw it only when a turn grew
/// or the scroll moved to other turns.
struct TimelineRail: View, Equatable {
  /// What the rail takes at the transcript's trailing edge, its margin included: the room
  /// the transcript keeps clear of it.
  static let room: CGFloat = 30

  let timeline: TranscriptTimeline
  /// The turns with a row on screen.
  let onScreen: ClosedRange<Int>?
  /// The turns holding a find match, marked down the rail's leading edge.
  var found: Set<Int> = []
  /// Scrolls the transcript to a row.
  let jump: (String) -> Void

  @State private var hovered: Int?
  @State private var dragged: Int?
  /// The hover label's height, measured, to centre it on its turn.
  @State private var labelHeight: CGFloat = 0
  /// VoiceOver's place on the rail. A pointer drag keeps its own `dragged`, and a scroll the
  /// person makes drops this once the step that set it has landed.
  @State private var cursor = TimelineCursor()

  private static let width: CGFloat = 14
  private static let minimumTurn = 4.0

  /// Where the hover label's top goes: centred on its turn, kept inside the rail's height.
  static func labelTop(span: Range<Double>, height: CGFloat, railHeight: CGFloat) -> CGFloat {
    let middle = (span.lowerBound + span.upperBound) / 2
    return max(min(middle - height / 2, railHeight - height), 0)
  }

  /// The turns are all the rail draws of its timeline. Comparing the whole of it went on to
  /// its index of every row, a dictionary as long as the transcript, at each pass where the
  /// turns had not changed: most of them while a reply streams.
  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.timeline.turns == rhs.timeline.turns && lhs.onScreen == rhs.onScreen
      && lhs.found == rhs.found
  }

  var body: some View {
    GeometryReader { proxy in
      let spans = timeline.layout(height: proxy.size.height, minimum: Self.minimumTurn)
      Canvas { context, size in
        draw(in: &context, size: size, spans: spans)
      }
      .contentShape(Rectangle())
      .continuousHoverTracked { phase in
        switch phase {
        case .active(let point): hovered = TranscriptTimeline.turn(at: point.y, in: spans)
        case .ended: hovered = nil
        }
      }
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            guard let index = TranscriptTimeline.turn(at: value.location.y, in: spans),
              index != dragged
            else { return }
            dragged = index
            hovered = index
            jump(timeline.turns[index].id)
          }
          .onEnded { value in
            dragged = nil
            // Released off the rail, whose hover ended during the drag: nothing ends it later.
            let bounds = CGRect(origin: .zero, size: proxy.size)
            if !bounds.contains(value.location) { hovered = nil }
          }
      )
      .overlay(alignment: .topTrailing) {
        if let hovered, spans.indices.contains(hovered) {
          // A width to wrap in, not `.fixedSize()`: that measures the headline as one
          // unbounded line, so a headline wrapped to two lines pushed the detail out.
          TurnLabel(turn: timeline.turns[hovered])
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              labelHeight = $0
            }
            .frame(width: TurnLabel.maxWidth, alignment: .trailing)
            .offset(
              x: -(Self.width + 6),
              y: Self.labelTop(
                span: spans[hovered], height: labelHeight, railHeight: proxy.size.height)
            )
            .allowsHitTesting(false)
            .transition(.opacity)
        }
      }
      .animation(.easeOut(duration: 0.1), value: hovered == nil)
      .animation(.easeOut(duration: 0.08), value: hovered)
    }
    .frame(width: Self.width)
    .accessibilityElement()
    .accessibilityLabel("Conversation timeline")
    .accessibilityValue(accessibilityValue)
    .accessibilityAdjustableAction { direction in
      let step: TimelineCursor.Direction? =
        switch direction {
        case .increment: .increment
        case .decrement: .decrement
        @unknown default: nil
        }
      guard let step,
        let index = cursor.adjust(step, onScreen: onScreen, count: timeline.turns.count)
      else { return }
      jump(timeline.turns[index].id)
    }
    .onChange(of: onScreen) { _, visible in
      cursor.scrolled(to: visible)
    }
    .accessibilityIdentifier("transcript.timeline")
  }

  private var accessibilityValue: String {
    let count = timeline.turns.count
    guard count > 0, let index = cursor.spoken ?? onScreen?.lowerBound else { return "" }
    return String(localized: "Turn \(index + 1) of \(count)")
  }

  private func draw(in context: inout GraphicsContext, size: CGSize, spans: [Range<Double>]) {
    let isHovering = hovered != nil
    let barWidth: CGFloat = isHovering ? 10 : 6
    let barX = (size.width - barWidth) / 2

    if let onScreen, spans.indices.contains(onScreen.lowerBound),
      spans.indices.contains(onScreen.upperBound)
    {
      let top = spans[onScreen.lowerBound].lowerBound
      let bottom = max(spans[onScreen.upperBound].upperBound, top + 6)
      let bracket = Path(
        roundedRect: CGRect(x: 0.5, y: top, width: size.width - 1, height: bottom - top),
        cornerRadius: 3)
      context.fill(bracket, with: .color(.primary.opacity(0.07)))
      context.stroke(bracket, with: .color(.primary.opacity(0.3)), lineWidth: 1)
    }

    for (index, turn) in timeline.turns.enumerated() {
      let span = spans[index]
      let height = span.upperBound - span.lowerBound
      let gap = height > 5 ? 1.0 : 0
      let emphasis = index == hovered ? 1.6 : 1
      var layer = context
      if turn.isEarlier { layer.opacity = 0.5 }

      func rect(_ top: Double, _ bottom: Double) -> Path {
        Path(
          roundedRect: CGRect(
            x: barX, y: top, width: barWidth, height: max(bottom - top, 0.5)),
          cornerRadius: min(barWidth / 2, 1.5))
      }

      var top = span.lowerBound
      let bottom = span.upperBound - gap
      if turn.hasPrompt {
        let share = turn.weight > 0 ? height * turn.promptWeight / turn.weight : height
        let promptBottom = min(top + max(share, 2), bottom)
        layer.fill(rect(top, promptBottom), with: .color(.accentColor.opacity(0.9)))
        top = promptBottom + (bottom - promptBottom > 2 ? 0.5 : 0)
      }
      if bottom > top {
        let fill: Color =
          switch turn.state {
          case .done: .primary.opacity(0.22 * emphasis)
          case .running: .accentColor.opacity(0.4 * emphasis)
          case .waiting: .yellow.opacity(0.6)
          case .failed: .primary.opacity(0.22 * emphasis)
          }
        layer.fill(rect(top, bottom), with: .color(fill))
      }
      for mark in turn.marks {
        let y = span.lowerBound + height * mark.at / max(turn.weight, 1)
        // Never above the turn, even one squeezed under the mark's height.
        let markTop = max(min(y, bottom - 2), span.lowerBound)
        layer.fill(rect(markTop, markTop + 2), with: .color(Self.color(of: mark.kind)))
      }
      if found.contains(index) {
        let strip = Path(
          roundedRect: CGRect(
            x: 0, y: span.lowerBound, width: 2.5, height: max(bottom - span.lowerBound, 2)),
          cornerRadius: 1)
        context.fill(strip, with: .color(Color(nsColor: .systemOrange)))
      }
      if turn.state == .failed, bottom - 2 > span.lowerBound {
        layer.fill(rect(bottom - 2, bottom), with: .color(.red))
      }
      // Where a new day starts, as the transcript's day divider says.
      if turn.startsDay, index > 0 {
        let line = Path(CGRect(x: 0, y: span.lowerBound - 0.5, width: size.width, height: 1))
        context.fill(line, with: .color(.primary.opacity(0.35)))
      }
      // Where the session moved on from another provider, as the transcript's divider says.
      if turn.isEarlier, index + 1 < timeline.turns.count, !timeline.turns[index + 1].isEarlier {
        let line = Path(CGRect(x: 0, y: span.upperBound - 0.5, width: size.width, height: 1))
        context.fill(line, with: .color(.secondary))
      }
    }
  }

  private static func color(of mark: TranscriptTimeline.Turn.MarkKind) -> Color {
    switch mark {
    case .edit: .orange
    case .failure: .red
    case .question: .yellow
    }
  }
}

/// What a turn on the rail was: its prompt's first line, and what the agent did about it.
private struct TurnLabel: View {
  let turn: TranscriptTimeline.Turn

  /// The widest the label gets, padding included; a shorter one hugs its text.
  static let maxWidth: CGFloat = 300

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let agent = turn.earlierAgent {
        Text("With \(agent)").font(.caption2).foregroundStyle(.secondary)
      }
      Text(
        turn.headline
          ?? (turn.hasPrompt
            ? String(localized: "Your message") : String(localized: "Before your first message"))
      )
      .lineLimit(2)
      if let detail {
        Text(detail).font(.caption).foregroundStyle(.secondary)
      }
    }
    .font(.callout)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .chromePanel(cornerRadius: 10)
  }

  private var detail: String? {
    func inflected(_ text: AttributedString) -> String { String(text.characters) }
    var parts: [String] = []
    if let start = turn.startedAt {
      parts.append(MessageTime.stamp(start))
      if let last = turn.lastAt, turn.state == .done || turn.state == .failed,
        let span = MessageTime.span(last.timeIntervalSince(start))
      {
        parts.append(span)
      }
    }
    if turn.tools > 0 {
      parts.append(inflected(AttributedString(localized: "^[\(turn.tools) tool](inflect: true)")))
    }
    if turn.edits > 0 {
      parts.append(inflected(AttributedString(localized: "^[\(turn.edits) edit](inflect: true)")))
    }
    switch turn.state {
    case .done: break
    case .running: parts.append(String(localized: "Working"))
    case .waiting: parts.append(String(localized: "Waiting on you"))
    case .failed: parts.append(String(localized: "Failed"))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}
