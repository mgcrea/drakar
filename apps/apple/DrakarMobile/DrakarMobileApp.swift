import SwiftUI

/// Drakar for iPhone (docs/superpowers/specs/2026-11-29-iphone-companion-design.md): sees the
/// sessions the Mac's Drakar holds, what they want, and their transcripts. Phase 1 reads.
@main
struct DrakarMobileApp: App {
  @State private var model = AppModel()

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(model)
        .onOpenURL { url in Task { await model.pair(with: url) } }
    }
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if model.hasMac {
      TabView {
        Tab("Inbox", systemImage: "tray") { InboxView() }
          .badge(model.attention.count)
        Tab("Sessions", systemImage: "list.bullet.rectangle") { SessionsView() }
        Tab("Settings", systemImage: "gearshape") { MobileSettingsView() }
      }
    } else {
      PairingView()
    }
  }
}
