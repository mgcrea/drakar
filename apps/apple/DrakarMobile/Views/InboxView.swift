import DrakarRemote
import SwiftUI

/// What wants the person, most urgent first (spec §6.1), each answerable where it stands.
struct InboxView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    NavigationStack(path: $model.inboxPath) {
      List {
        Group {
          ConnectionBanner()
          if model.attention.isEmpty, model.status == .open {
            ContentUnavailableView(
              "Nothing needs you", systemImage: "checkmark.circle",
              description: Text("Sessions that ask you something appear here."))
          }
          ForEach(model.attention, id: \.key) { item in
            Section {
              NavigationLink(value: item.session.id) {
                AttentionRow(item: item)
              }
              if item.answerable || item.session.place == .background {
                AnswerControls(item: item)
              }
            }
          }
        }
        .listRowBackground(Color.row)
      }
      .grounded()
      .navigationTitle("Inbox")
      .navigationDestination(for: String.self) { id in SessionView(sessionID: id) }
      .refreshable { await model.retry() }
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
      if let text = item.headline {
        Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
      }
      if !item.answerable {
        Text(
          item.session.place == .background
            ? "In the background on your Mac: open it in its window to answer."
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
    case .askedInText:
      item.noteID == nil ? String(localized: "Asks") : String(localized: "Teammate asks")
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

extension WireAttention {
  /// One item's identity in a list: its session and its request, or its kind for an ask.
  var key: String { AppModel.key(of: self) }

  /// What it says above its controls: its text, or the tool alone where `PermissionControls`
  /// shows what it would act on, whole.
  var headline: String? {
    guard answerable, case .permission(let permission)? = pending, permission.showsTarget else {
      return text
    }
    return permission.tool
  }
}
