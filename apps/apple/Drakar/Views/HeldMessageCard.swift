import DrakarKit
import SwiftUI

/// A message another session sent this one, which Claude Code held for the person's review
/// (`PeerMessageHold`): who sent it, why it was held, its words, and Deny or Deliver. Above
/// the composer rather than in its place, for a held message holds up no turn: Stop and the
/// mode stay where they are.
///
/// The words are the sender's, untrusted: plain selectable text, no links, and nothing of
/// them reaches a model until Deliver.
struct HeldMessageCard: View {
  let held: PeerMessageHold
  /// Every held message waiting, this one first: the count, and what an always choice
  /// would release.
  let waiting: [PeerMessageHold]
  let answer: (PeerMessageDecision) -> Void

  /// Pressed, until the answer comes back and the card goes, or a few seconds pass.
  @State private var isSending = false
  @State private var confirmingAlways: AlwaysChoice?
  @State private var moreArrived = false

  /// What the confirmation was shown for: the scope, and the holds it would release then.
  private struct AlwaysChoice: Identifiable {
    var scope: String
    var madeIn: String
    var holdIDs: Set<String>
    var id: String { scope }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "envelope.badge.shield.half.filled").foregroundStyle(.orange)
        Text(
          waiting.count > 1
            ? "Held message from another session (\(waiting.count - 1) more waiting)"
            : "Held message from another session"
        )
        .font(.callout.weight(.semibold))
      }
      Text(sender)
        .font(.callout)
        .textSelection(.enabled)
      if let reason {
        Text(reason).font(.caption).foregroundStyle(.secondary)
      }
      ScrollView {
        Text(verbatim: held.preview?.text ?? "")
          .font(.callout.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
      }
      .frame(maxHeight: 130)
      .fixedSize(horizontal: false, vertical: true)
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
      .accessibilityLabel("Message text")
      Text(lengthNote).font(.caption).foregroundStyle(.secondary)
      if moreArrived {
        Text(
          "Always deliver was not turned on, because another message was held while you were choosing. Choose it again to see how many messages it delivers."
        )
        .font(.caption)
        .foregroundStyle(.orange)
      }
      HStack(spacing: 8) {
        if let scope = held.alwaysScope, let madeIn = held.sessionClass {
          Button("Always Deliver in This Session…") {
            moreArrived = false
            confirmingAlways = AlwaysChoice(
              scope: scope, madeIn: madeIn, holdIDs: matching(scope: scope))
          }
          .help(
            "Deliver it, and later messages from \(PeerMessageHold.senders(ofScope: scope)), without review until this session ends"
          )
        }
        Spacer(minLength: 8)
        Button("Deny") { send(.drop) }
          .accessibilityIdentifier("heldMessage.deny")
        Button("Deliver") { send(.deliver) }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("heldMessage.deliver")
      }
      .disabled(isSending)
    }
    .padding(12)
    .confirmationDialog(
      "Always deliver in this session?", isPresented: isConfirming, presenting: confirmingAlways
    ) { choice in
      Button("Deliver") { confirm(choice) }
      Button("Go Back", role: .cancel) {}
    } message: { choice in
      Text(confirmationText(choice))
    }
    .task(id: isSending) {
      // An answer that never comes back leaves the buttons usable again.
      guard isSending else { return }
      try? await Task.sleep(for: .seconds(5))
      isSending = false
    }
  }

  private var sender: String {
    if let pid = held.verifiedPID {
      String(localized: "From \(held.sender) [verified pid \(pid)]")
    } else {
      String(localized: "From \(held.sender)")
    }
  }

  private var reason: String? {
    switch held.cause {
    case "mode-mismatch":
      String(
        localized:
          "It was held because this session or the sender bypasses permission prompts and the other does not."
      )
    case "no-mode-asserted":
      String(
        localized:
          "It was held because this session bypasses permission prompts, and the sender did not state its permission mode."
      )
    default: nil
    }
  }

  private var lengthNote: String {
    guard let preview = held.preview else { return "" }
    if preview.isWhole {
      let lines = preview.text.split(separator: "\n", omittingEmptySubsequences: false).count
      return String(localized: "\(lines) lines, \(preview.totalChars) characters")
    }
    return String(
      localized:
        "Part of this message is not shown: it is cut short, or it has hidden characters or attachments. If you deliver, Claude gets all of it (\(preview.totalChars) characters of text)."
    )
  }

  private var isConfirming: Binding<Bool> {
    Binding(get: { confirmingAlways != nil }, set: { if !$0 { confirmingAlways = nil } })
  }

  /// The held messages an always choice of `scope` would release, as the extension counts
  /// them: those from the person's own sessions, and those of the same scope.
  private func matching(scope: String) -> Set<String> {
    Set(
      waiting.filter { $0.alwaysScope == "mine" || $0.alwaysScope == scope }
        .compactMap(\.holdID))
  }

  private func confirmationText(_ choice: AlwaysChoice) -> String {
    let senders = PeerMessageHold.senders(ofScope: choice.scope)
    let now =
      choice.holdIDs.count > 1
      ? String(localized: "Turning this on delivers \(choice.holdIDs.count) held messages now. ")
      : ""
    return now
      + String(
        localized:
          "Messages from \(senders) will reach Claude without your review until this session ends or you turn it off. Claude may then act on messages before you have read them."
      )
  }

  /// Not sent when a message the confirmation did not count arrived meanwhile: the person
  /// would release it unseen.
  private func confirm(_ choice: AlwaysChoice) {
    guard matching(scope: choice.scope).isSubset(of: choice.holdIDs) else {
      moreArrived = true
      return
    }
    send(.alwaysInSession(scope: choice.scope, madeIn: choice.madeIn))
  }

  private func send(_ decision: PeerMessageDecision) {
    isSending = true
    answer(decision)
  }
}

/// While the conversation delivers messages from other sessions without review: what it
/// delivers, and Turn Off.
struct AlwaysDeliverStrip: View {
  let choice: AlwaysDeliver
  let turnOff: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "envelope.open").foregroundStyle(.secondary)
      Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Turn Off", action: turnOff)
        .controlSize(.small)
        .accessibilityIdentifier("alwaysDeliver.turnOff")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
  }

  private var text: String {
    choice.paused
      ? String(
        localized:
          "Always deliver is paused because this session now runs commands without asking. When it asks before acting again, messages will be delivered without review."
      )
      : String(
        localized:
          "Always deliver is on for this session, for messages from \(PeerMessageHold.senders(ofScope: choice.scope))."
      )
  }
}
