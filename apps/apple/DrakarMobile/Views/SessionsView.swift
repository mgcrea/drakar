import DrakarRemote
import SwiftUI

/// Every live session the Mac knows of, by project: this Mac's, then the runner's. The
/// sessions working for another (reviewers, team workers) fold under its row, as the Mac's
/// tab strip folds them, behind a line that opens them (`SessionFolding`).
struct SessionsView: View {
  @Environment(AppModel.self) private var model
  @State private var starting = false
  /// The rows whose folded children are shown.
  @State private var expanded: Set<String> = []

  private func groups(_ roots: [WireSession]) -> [(key: String, sessions: [WireSession])] {
    let grouped = Dictionary(grouping: roots) { session in
      session.runner.map { "\(session.project) · \($0)" } ?? session.project
    }
    return grouped.map { (key: $0.key, sessions: $0.value) }
      .sorted {
        ($0.sessions.first?.runner != nil ? 1 : 0, $0.key) < (
          $1.sessions.first?.runner != nil ? 1 : 0, $1.key
        )
      }
  }

  var body: some View {
    @Bindable var model = model
    NavigationStack(path: $model.sessionsPath) {
      List {
        Group {
          ConnectionBanner()
          if model.sessions.isEmpty, model.status == .open {
            ContentUnavailableView(
              "No sessions", systemImage: "rectangle.stack",
              description: Text("Sessions open in Drakar on \(model.macName) appear here."))
          }
          let folding = SessionFolding(model.sessions)
          ForEach(groups(folding.roots), id: \.key) { group in
            Section(group.key) {
              ForEach(group.sessions) { session in
                FoldedSessionRows(
                  session: session, folding: folding, depth: 0, expanded: $expanded)
              }
            }
          }
        }
        .listRowBackground(Color.row)
      }
      .grounded()
      .navigationTitle("Sessions")
      .navigationDestination(for: String.self) { id in SessionView(sessionID: id) }
      .refreshable { await model.refresh() }
      .toolbar {
        if model.writeRefusal == nil {
          Button("New Session", systemImage: "plus") { starting = true }
        }
      }
      .sheet(isPresented: $starting) {
        NewSessionView { id in model.sessionsPath.append(id) }
      }
    }
  }
}

/// A session's row and, below it, the line that folds its children and, while open, their
/// rows, a step in.
private struct FoldedSessionRows: View {
  let session: WireSession
  let folding: SessionFolding
  let depth: Int
  @Binding var expanded: Set<String>

  private var isOpen: Bool { expanded.contains(session.id) }

  var body: some View {
    NavigationLink(value: session.id) { SessionRowView(session: session) }
      .padding(.leading, indent)
    if let children = folding.children[session.id], !children.isEmpty {
      Button {
        withAnimation { expanded.formSymmetricDifference([session.id]) }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .rotationEffect(.degrees(isOpen ? 90 : 0))
          Text(summary)
          Spacer()
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        // The indent inside the label, so the whole row toggles.
        .padding(.leading, indent)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityValue(isOpen ? Text("Shown") : Text("Hidden"))
      .accessibilityHint(isOpen ? Text("Hides them") : Text("Shows them"))
      if isOpen {
        ForEach(children) { child in
          FoldedSessionRows(
            session: child, folding: folding, depth: depth + 1, expanded: $expanded)
        }
      }
    }
  }

  private var indent: CGFloat { CGFloat(depth) * 16 }

  /// "3 child sessions · 1 active", or reviewers when every one reviews: all folded under
  /// this row, at any depth.
  private var summary: String {
    let folded = folding.descendants(of: session.id)
    let count = folded.count
    var parts = [
      folded.allSatisfy { $0.role == "review" }
        ? (count == 1 ? String(localized: "1 reviewer") : String(localized: "\(count) reviewers"))
        : (count == 1
          ? String(localized: "1 child session") : String(localized: "\(count) child sessions"))
    ]
    let working = folded.count { $0.state == .working }
    if working > 0 { parts.append(String(localized: "\(working) active")) }
    return parts.joined(separator: " · ")
  }
}
