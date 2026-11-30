import DrakarRemote
import SwiftUI

/// What wants the person, most urgent first (spec §6.1). Phase 1 shows it; answering comes in
/// the next version.
struct InboxView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    NavigationStack {
      List {
        ConnectionBanner()
        if model.attention.isEmpty, model.status == .open {
          ContentUnavailableView(
            "Nothing needs you", systemImage: "checkmark.circle",
            description: Text("Sessions that ask you something appear here."))
        }
        ForEach(Array(model.attention.enumerated()), id: \.offset) { _, item in
          NavigationLink(value: item.session.id) {
            AttentionRow(item: item)
          }
        }
      }
      .navigationTitle("Inbox")
      .navigationDestination(for: String.self) { id in SessionView(sessionID: id) }
      .refreshable { await model.refresh() }
    }
  }
}

struct AttentionRow: View {
  let item: WireAttention

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Image(systemName: symbol).foregroundStyle(.orange)
        Text(kindLabel).font(.caption.bold()).foregroundStyle(.orange)
        Spacer()
        Text(item.session.project).font(.caption).foregroundStyle(.secondary)
      }
      Text(item.session.shownTitle).font(.headline).lineLimit(1)
      if let text = item.text {
        Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
      }
      if !item.answerable {
        Text(
          item.session.place == .background
            ? "In the background on your Mac. Open it there to answer."
            : "Runs in \(item.session.heldBy ?? "another app"). Answer it there."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 2)
  }

  private var kindLabel: String {
    switch item.kind {
    case .permission: String(localized: "Permission")
    case .question: String(localized: "Question")
    case .plan: String(localized: "Plan to approve")
    case .elicitation: String(localized: "Form")
    case .askedInText: String(localized: "Asks")
    case .offeredInText: String(localized: "Offers")
    case .unknown: String(localized: "Wants you")
    }
  }

  private var symbol: String {
    switch item.kind {
    case .permission: "hand.raised"
    case .question, .askedInText: "questionmark.bubble"
    case .plan: "list.bullet.clipboard"
    case .elicitation: "rectangle.and.pencil.and.ellipsis"
    case .offeredInText: "lightbulb"
    case .unknown: "bell"
    }
  }
}
