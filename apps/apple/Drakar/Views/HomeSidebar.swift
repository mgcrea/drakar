import SwiftUI

/// The sidebar while the window shows Home: every live session, in every project, by what it
/// wants of the person, over the same column a project's own sidebar takes. A click shows the
/// session in its project's window. The toolbar's count lists the same ones (`FleetButton`).
struct HomeSidebar: View {
  @State private var fleet = Fleet.shared

  var body: some View {
    let entries = fleet.entries
    VStack(spacing: 0) {
      header
      Divider()
      if entries.isEmpty {
        // Nothing until the first read: not yet known to be none.
        Text(fleet.hasRead ? "No agent is running" : "")
          .foregroundStyle(.secondary)
          .padding(20)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          FleetSections(entries: entries) { fleet.show($0) }
            .padding(8)
        }
      }
    }
    .onAppear { fleet.start() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("home.sidebar")
  }

  /// Spaced as a project's top pane header (`PaneHeader`), which takes its place.
  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "bubble.left.and.bubble.right")
        .foregroundStyle(.secondary)
        .frame(width: 18)
      Text("Live Sessions")
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .font(.headline)
    .padding(.horizontal, 12)
    .padding(.top, 8)
    .padding(.bottom, 11)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

/// The inspector's column while the window shows Home, so that it keeps its place between a
/// project and Home: there is nothing to inspect until a project is open.
struct HomeInspector: View {
  /// As `InspectorView.isShown`.
  let isShown: Bool
  @SceneStorage("drakar.inspectorTab") private var tab = InspectorTab.session

  var body: some View {
    ContentUnavailableView(
      "No Project Open", systemImage: "sidebar.right",
      description: Text("Open a project to see its session, skills and connectors.")
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .toolbar {
      if isShown {
        ToolbarItem { InspectorTabPicker(tab: $tab).disabled(true) }
      }
    }
  }
}
