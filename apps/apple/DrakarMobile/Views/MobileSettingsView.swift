import DrakarRemote
import SwiftUI

struct MobileSettingsView: View {
  @Environment(AppModel.self) private var model
  @Environment(AppLock.self) private var lock
  @State private var confirmingUnpair = false

  var body: some View {
    NavigationStack {
      Form {
        Section("Mac") {
          LabeledContent("Name", value: model.macName)
          LabeledContent("Status", value: status)
          if let pairing = model.pairing {
            LabeledContent("Relay", value: pairing.relayHost)
          }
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
      .navigationTitle("Settings")
      .confirmationDialog(
        "Unpair this phone from \(model.macName)?", isPresented: $confirmingUnpair,
        titleVisibility: .visible
      ) {
        Button("Unpair", role: .destructive) { Task { await model.unpair() } }
      }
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
