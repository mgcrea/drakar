import DrakarRemote
import SwiftUI

/// The composer (spec §6.1), a card as the Mac's: the text over a toolbar naming the agent and
/// its model, how full its context is, and Send in the agent's colour. Send queues behind a
/// running turn; Stop, in red, while it runs; Send Now when a prompt is queued. The text clears only
/// once the Mac has it, and can be written on at any time: only sending waits for the Mac.
struct Composer: View {
  let session: WireSession
  let transcript: AppModel.Transcript?
  let focus: FocusState<SessionFocus?>.Binding
  /// Called as the person sends.
  let sending: () -> Void
  @Environment(AppModel.self) private var model

  private static let radius: CGFloat = 18

  private var sessionID: String { session.id }
  private var key: String { AppModel.composerKey(sessionID) }
  private var turnKey: String { AppModel.turnKey(sessionID) }
  private var text: Binding<String> {
    Binding(get: { model.drafts[sessionID] ?? "" }, set: { model.drafts[sessionID] = $0 })
  }
  private var running: Bool { transcript?.isRunning == true }
  private var queued: [Item] { transcript?.list.queued ?? [] }
  private var isFocused: Bool { focus.wrappedValue == .composer }
  private var hasContent: Bool {
    !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Inside the card: the transcript scrolls under it, and would under a line above it.
      Group {
        if let refusal = model.workRefusal {
          Text(refusal).foregroundStyle(.secondary)
        }
        ForEach([key, turnKey, AppModel.endKey(sessionID)], id: \.self) { key in
          if let refusal = model.refusals[key] {
            Text(refusal).foregroundStyle(.red)
          }
        }
      }
      .font(.footnote)
      .padding(.horizontal, 14)
      .padding(.top, 10)
      TextField(running ? "Queue a message" : "Message", text: text, axis: .vertical)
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

  private var toolbar: some View {
    HStack(spacing: 8) {
      AgentPill(session: session)
      if let used = session.contextUsed, let limit = session.contextLimit, limit > 0 {
        ContextGauge(used: used, limit: limit)
      }
      Spacer(minLength: 0)
      if running, !queued.isEmpty {
        Button {
          Task { await model.perform(.sendNow(sessionID: sessionID), key: turnKey) }
        } label: {
          Label("Send Now", systemImage: "forward.end.fill")
            .font(.caption)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(minHeight: 30)
            .background(.quaternary.opacity(0.8), in: .capsule)
            // The pill is shorter than a finger: the touch takes the toolbar's height.
            .frame(minHeight: Self.touch)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(steeringWaits)
      }
      // Side by side, each with its own touch area: none reaches over the other's.
      // Send keeps its place while a turn runs, so Stop never appears under a finger that
      // came for Send; and Stop is red, where the Mac's pointer can tell two squares apart.
      HStack(spacing: 0) {
        if running {
          Button("Stop", systemImage: "stop.fill") {
            Task { await model.perform(.stop(sessionID: sessionID), key: turnKey) }
          }
          .buttonStyle(SendButtonStyle(glyph: .white))
          .tint(.red)
          .disabled(steeringWaits)
        }
        Button("Send", systemImage: "arrow.up") {
          sending()
          Task { await model.sendDraft(to: sessionID) }
        }
        .buttonStyle(SendButtonStyle(glyph: session.agent.glyph))
        .disabled(!hasContent || model.workRefusal != nil || model.inFlight.contains(key))
      }
      .labelStyle(.iconOnly)
    }
    .padding(.leading, 8)
    .padding(.trailing, 4)
  }

  /// The height a finger needs, and the toolbar's.
  fileprivate static let touch: CGFloat = 44

  /// Stopping and hurrying a turn is no new work: the licence does not hold it back.
  private var steeringWaits: Bool {
    model.writeRefusal != nil || model.inFlight.contains(turnKey)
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
    .frame(minHeight: 30)
    .background(.quaternary.opacity(0.8), in: .capsule)
    // The first to give way when Send Now needs the room.
    .layoutPriority(-1)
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
        .font(.subheadline.weight(.bold))
        .foregroundStyle(isEnabled ? AnyShapeStyle(glyph) : AnyShapeStyle(.tertiary))
        .frame(minWidth: 34, minHeight: 30)
        .background(
          isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
          in: .rect(cornerRadius: 9)
        )
        .opacity(configuration.isPressed ? 0.75 : 1)
        // The square is smaller than a finger: the touch takes the frame around it.
        .frame(minWidth: 42, minHeight: Composer.touch)
        .contentShape(.rect)
    }
  }
}
