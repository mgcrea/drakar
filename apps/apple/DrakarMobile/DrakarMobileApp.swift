import DrakarRemote
import SwiftUI

/// Drakar for iPhone (docs/superpowers/specs/2026-11-29-iphone-companion-design.md): sees the
/// sessions the Mac's Drakar holds, what they want, and their transcripts, and answers and
/// steers them.
@main
struct DrakarMobileApp: App {
  /// Holds the model: a notification's action may launch the app before any scene.
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var lock = AppLock()
  @Environment(\.scenePhase) private var phase

  var body: some Scene {
    WindowGroup {
      RootView()
        // Until the cover's own window exists, at launch.
        .overlay { if lock.isLocked { LockCover() } }
        .environment(delegate.model)
        .environment(lock)
        .onChange(of: phase, initial: true) { _, phase in
          lock.phaseChanged(to: phase)
          if phase == .active { delegate.model.becameActive() }
        }
        // A link from outside pairs only once the person says so: anyone can make one.
        .onOpenURL { url in delegate.model.offer(url) }
        .appearance()
    }
  }
}

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    content
      .id(model.pairing?.deviceID)
      // Replacing a pairing happens over the paired tabs: PairingView, which shows both
      // otherwise, is not on screen.
      .overlay {
        if model.hasMac && model.isPairing {
          VStack(spacing: 12) {
            ProgressView("Pairing…")
            Button("Cancel", role: .cancel) { model.cancelPairing() }
          }
          .padding()
          .background(.regularMaterial, in: .rect(cornerRadius: 12))
        }
      }
      .alert(
        "Couldn't Pair",
        isPresented: Binding(
          get: { model.hasMac && model.pairingError != nil },
          set: { if !$0 { model.dismissPairingError() } })
      ) {
        Button("OK", role: .cancel) { model.dismissPairingError() }
      } message: {
        Text(model.pairingError ?? "")
      }
      .alert(
        model.pairing == nil ? "Pair with this Mac?" : "Replace your paired Mac?",
        isPresented: Binding(
          get: { model.offeredPairing != nil }, set: { if !$0 { model.declineOffer() } }),
        presenting: model.offeredPairing
      ) { _ in
        Button(
          model.pairing == nil ? "Pair" : "Replace", role: model.pairing == nil ? nil : .destructive
        ) {
          model.acceptOffer()
        }
        Button("Cancel", role: .cancel) { model.declineOffer() }
      } message: { code in
        Text(
          model.pairing == nil
            ? "A link asks to pair this phone with a Mac through \(code.relayHost). Pair only with a code your own Mac shows."
            : "A link asks to pair this phone with another Mac through \(code.relayHost), in place of \(model.macName). Replace only if your own Mac shows this code."
        )
      }
  }

  @ViewBuilder private var content: some View {
    if model.hasMac {
      @Bindable var model = model
      TabView(selection: $model.tab) {
        Tab("Inbox", systemImage: "tray", value: .inbox) { InboxView() }
          .badge(model.attention.count)
        Tab("Sessions", systemImage: "list.bullet.rectangle", value: .sessions) { SessionsView() }
        Tab("Settings", systemImage: "gearshape", value: AppModel.Tab.settings) {
          MobileSettingsView()
        }
      }
    } else {
      PairingView()
    }
  }
}
