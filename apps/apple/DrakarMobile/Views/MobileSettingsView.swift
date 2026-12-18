import DrakarRemote
import SwiftUI

struct MobileSettingsView: View {
  @Environment(AppModel.self) private var model
  @Environment(AppLock.self) private var lock
  @State private var confirmingUnpair = false
  @Environment(\.scenePhase) private var phase
  @AppStorage(Appearance.key) private var appearance = Appearance.auto
  private var notifications: Notifications { .shared }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          Section("Mac") {
            LabeledContent("Name", value: model.macName)
            LabeledContent("Status", value: status)
            if let pairing = model.pairing {
              LabeledContent("Relay", value: pairing.relayHost)
            }
          }
          if !model.isDemo { notificationsSection }
          Section {
            Picker("Appearance", selection: $appearance) {
              ForEach(Appearance.allCases) { Text($0.label).tag($0) }
            }
          } footer: {
            Text("Automatic follows your phone.")
          }
          Section {
            Toggle(
              "App Lock",
              isOn: Binding(get: { lock.isEnabled }, set: { lock.isEnabled = $0 }))
          } footer: {
            Text(
              "Asks for Face ID or your passcode when Drakar opens, and when it comes back after 5 minutes away."
            )
          }
          Section {
            if model.isDemo {
              Button("Leave the Sample") { model.stopDemo() }
            } else {
              Button("Unpair This Phone", role: .destructive) { confirmingUnpair = true }
            }
          } footer: {
            Text(
              "Your Mac and this phone talk through Drakar's relay, end to end encrypted: the relay carries what it cannot read."
            )
          }
        }
        .listRowBackground(Color.row)
      }
      .grounded()
      .navigationTitle("Settings")
      // Back from the system's Settings, where they may have been turned on or off.
      .task(id: phase) { if phase == .active { await notifications.refresh() } }
      .confirmationDialog(
        "Unpair this phone from \(model.macName)?", isPresented: $confirmingUnpair,
        titleVisibility: .visible
      ) {
        Button("Unpair", role: .destructive) { Task { await model.unpair() } }
      }
    }
  }

  private var notificationsSection: some View {
    Section {
      switch notifications.authorization {
      case .authorized, .provisional, .ephemeral:
        LabeledContent("Notifications", value: String(localized: "On"))
      case .denied:
        LabeledContent("Notifications", value: String(localized: "Off"))
        Button("Open Settings") {
          if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            UIApplication.shared.open(url)
          }
        }
      default:
        Button("Turn On Notifications") { Task { await notifications.enable() } }
      }
    } footer: {
      Text("What notifies is set on your Mac, in Settings › iPhone.")
    }
  }

  private var status: String {
    switch model.status {
    case .open: String(localized: "Connected")
    case .connecting: String(localized: "Connecting…")
    case .macOffline: String(localized: "Mac offline")
    case .relayUnreachable: String(localized: "Relay unreachable")
    case .unpaired: String(localized: "Unpaired")
    }
  }
}
