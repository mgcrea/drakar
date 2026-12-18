import DrakarRemote
import SwiftUI

/// The composer (spec §6.1), a card as the Mac's: the text over a toolbar naming the agent and
/// its model, how full its context is, and Send in the agent's colour. Send queues behind a
/// running turn; Stop while it runs; Send Now when a prompt is queued. The text clears only
/// once the Mac has it.
struct Composer: View {
  let session: WireSession
  let transcript: AppModel.Transcript?
  let focus: FocusState<SessionFocus?>.Binding
  @Environment(AppModel.self) private var model
  @State private var text = ""

  private static let radius: CGFloat = 18

  private var sessionID: String { session.id }
  private var key: String { "\(sessionID)/composer" }
  private var running: Bool { transcript?.isRunning == true }
  private var queued: [Item] { transcript?.list.queued ?? [] }
  private var isFocused: Bool { focus.wrappedValue == .composer }
  private var hasContent: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let refusal = model.workRefusal {
        Text(refusal).font(.footnote).foregroundStyle(.secondary)
      }
      if let refusal = model.refusals[key] {
        Text(refusal).font(.footnote).foregroundStyle(.red)
      }
      VStack(spacing: 0) {
        TextField(running ? "Queue a message" : "Message", text: $text, axis: .vertical)
          .lineLimit(1...6)
          .focused(focus, equals: SessionFocus.composer)
          .padding(.horizontal, 14)
          .padding(.top, 12)
          .padding(.bottom, 10)
          // A tap anywhere above the toolbar types, as on the Mac.
          .contentShape(.rect)
          .onTapGesture { focus.wrappedValue = .composer }
        Divider().padding(.horizontal, 1)
        toolbar
      }
      .glassEffect(.regular, in: .rect(cornerRadius: Self.radius))
      .overlay {
        RoundedRectangle(cornerRadius: Self.radius)
          .strokeBorder(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
      }
      .animation(.easeOut(duration: 0.12), value: isFocused)
      // The card's outline and its Send and Stop take the agent's colour, as the Mac's do.
      .tint(session.agent.color)
    }
    .disabled(model.workRefusal != nil || model.inFlight.contains(key))
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      AgentPill(session: session)
      if let used = session.contextUsed, let limit = session.contextLimit, limit > 0 {
        ContextGauge(used: used, limit: limit)
      }
      Spacer(minLength: 8)
      if running, !queued.isEmpty {
        Button("Send Now", systemImage: "forward.end.fill") {
          Task { await model.perform(.sendNow(sessionID: sessionID), key: key) }
        }
        .font(.caption)
        .buttonStyle(.plain)
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(.quaternary.opacity(0.8), in: .capsule)
      }
      if running {
        Button("Stop", systemImage: "stop.fill") {
          Task { await model.perform(.stop(sessionID: sessionID), key: key) }
        }
        .buttonStyle(SendButtonStyle(glyph: session.agent.glyph))
      }
      // While a turn runs, only once something is typed: it is queued behind the turn.
      if !running || hasContent {
        Button("Send", systemImage: "arrow.up") { send() }
          .buttonStyle(SendButtonStyle(glyph: session.agent.glyph))
          .disabled(!hasContent)
      }
    }
    .labelStyle(.iconOnly)
    .padding(.horizontal, 8)
    .padding(.vertical, 7)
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

/// Which agent a prompt goes to, and its model when the Mac knows it.
private struct AgentPill: View {
  let session: WireSession

  var body: some View {
    HStack(spacing: 5) {
      AgentMark(agent: session.agent)
      Text(session.model ?? session.agent.name).lineLimit(1).truncationMode(.middle)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 9)
    .frame(height: 30)
    .background(.quaternary.opacity(0.8), in: .capsule)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(
      session.model.map { "\(session.agent.name), \($0)" } ?? session.agent.name)
  }
}

/// How full the session's context is: a percentage over a thin bar, as the Mac's gauge, amber
/// from half and red from 90 %.
private struct ContextGauge: View {
  let used: Int
  let limit: Int

  private var fraction: Double { min(1, max(0, Double(used) / Double(limit))) }

  private var tint: Color {
    switch fraction {
    case 0.9...: .red
    case 0.5...: .orange
    default: .secondary
    }
  }

  var body: some View {
    VStack(alignment: .trailing, spacing: 2) {
      Text(fraction, format: .percent.precision(.fractionLength(0)))
        .font(.caption2.monospacedDigit())
        .foregroundStyle(tint)
      Capsule()
        .fill(.quaternary)
        .frame(width: 34, height: 3)
        .overlay(alignment: .leading) {
          Capsule().fill(tint).frame(width: 34 * fraction, height: 3)
        }
    }
    .accessibilityElement()
    .accessibilityLabel("Context")
    .accessibilityValue(
      "\(used.formatted(.number.notation(.compactName))) of \(limit.formatted(.number.notation(.compactName)))"
    )
  }
}

/// Send and Stop: a rounded square in the agent's colour, as the Mac's, grey while there is
/// nothing to send.
private struct SendButtonStyle: ButtonStyle {
  let glyph: Color

  func makeBody(configuration: Configuration) -> some View {
    Face(configuration: configuration, glyph: glyph)
  }

  private struct Face: View {
    let configuration: ButtonStyleConfiguration
    let glyph: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      configuration.label
        .font(.system(size: 14, weight: .bold))
        .foregroundStyle(isEnabled ? AnyShapeStyle(glyph) : AnyShapeStyle(.tertiary))
        .frame(width: 34, height: 30)
        .background(
          isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
          in: .rect(cornerRadius: 9)
        )
        .opacity(configuration.isPressed ? 0.75 : 1)
        // The square is smaller than a finger: the touch reaches past it.
        .contentShape(.rect.inset(by: -6))
    }
  }
}
