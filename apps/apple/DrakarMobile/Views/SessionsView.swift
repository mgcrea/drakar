import DrakarRemote
import SwiftUI

/// Every live session the Mac knows of, by project: this Mac's, then the runner's.
struct SessionsView: View {
  @Environment(AppModel.self) private var model
  @State private var starting = false

  private var groups: [(key: String, sessions: [WireSession])] {
    let grouped = Dictionary(grouping: model.sessions) { session in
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
          ForEach(groups, id: \.key) { group in
            Section(group.key) {
              ForEach(group.sessions) { session in
                NavigationLink(value: session.id) { SessionRowView(session: session) }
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
