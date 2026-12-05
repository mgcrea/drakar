import DrakarRemote
import SupportKit
import SwiftUI

/// Settings › iPhone (spec §2, §8): pair a phone with a QR code, see which are paired and
/// revoke one, and where the relay is. Nothing connects until a phone is paired or being
/// paired, and the sentences here are where somebody learns what pairing hands over.
struct PhoneSettingsPane: View {
  @State private var relayDraft = ""
  @State private var confirmingForget = false
  @AppStorage(NotifySettings.modeKey, store: SupportDefaults.store)
  private var notifyMode = NotifySettings.Mode.away
  @AppStorage(NotifySettings.delayKey, store: SupportDefaults.store) private var notifyDelay = 2
  @AppStorage(NotifySettings.offersKey, store: SupportDefaults.store) private var notifyOffers =
    false
  private var link: RemoteLink { .shared }

  var body: some View {
    Form {
      Section {
        if let pairing = link.pairing {
          PairingCodeView(pairing: pairing) { link.cancelPairing() }
        } else {
          Button("Pair iPhone…") { link.beginPairing() }
        }
        statusLine
      } header: {
        Text("Drakar for iPhone")
      } footer: {
        Text(
          "Drakar for iPhone shows your sessions, what they ask you and their transcripts, and answers and steers them, from anywhere. Your Mac and your phone talk through Drakar's relay, end to end encrypted: the relay carries what it cannot read. Pairing opens that connection; nothing connects while no phone is paired."
        )
      }

      Section {
        if link.devices.isEmpty {
          Text("No phone is paired.").foregroundStyle(.secondary)
        }
        ForEach(link.devices) { device in
          HStack {
            Image(systemName: "iphone")
            VStack(alignment: .leading) {
              Text(device.name)
              Text(
                link.connected.contains(device.id)
                  ? String(localized: "Connected")
                  : String(
                    localized:
                      "Paired \(device.paired.formatted(date: .abbreviated, time: .omitted))")
              )
              .font(.caption)
              .foregroundStyle(.secondary)
              if let push = Self.pushSentence(link.pushes[device.id]) {
                Text(push)
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
            Spacer()
            Button("Revoke", role: .destructive) { link.revoke(device.id) }
          }
          Toggle(
            "Send work",
            isOn: Binding(
              get: { device.sendsWork }, set: { link.set(device.id, sendsWork: $0) }))
          Toggle(
            "Answer permission prompts",
            isOn: Binding(
              get: { device.answersPermissions },
              set: { link.set(device.id, answersPermissions: $0) }))
        }
      } header: {
        Text("Paired")
      } footer: {
        if !link.devices.isEmpty {
          Text(
            "Send work lets the phone start sessions, send messages, stop and end them. Answering questions and forms is always on. A paired iPhone acts as you: revoke it if it is lost."
          )
        }
      }

      if !link.devices.isEmpty { notifySection }

      Section {
        LabeledContent("Relay") {
          TextField("", text: $relayDraft, prompt: Text(RemoteLink.defaultRelayHost))
            .onSubmit { link.relayHost = relayDraft.trimmingCharacters(in: .whitespaces) }
            .disabled(!link.devices.isEmpty || link.pairing != nil)
        }
        Button("Forget All Phones…", role: .destructive) { confirmingForget = true }
          .disabled(link.devices.isEmpty)
      } header: {
        Text("Advanced")
      } footer: {
        Text(
          "Drakar's relay is open source; you can run your own and name it here before pairing. Notifications come only through Drakar's. Forget All revokes every phone and gives this Mac a new identity."
        )
      }
    }
    .formStyle(.grouped)
    .onAppear { relayDraft = link.relayHost == RemoteLink.defaultRelayHost ? "" : link.relayHost }
    .confirmationDialog(
      "Forget every paired phone?", isPresented: $confirmingForget, titleVisibility: .visible
    ) {
      Button("Forget All", role: .destructive) { link.forgetAll() }
    } message: {
      Text("Each phone will have to be paired again.")
    }
  }

  /// When the phones are told that a session wants the person (phase 3 plan, Decisions).
  private var notifySection: some View {
    Section {
      Picker("Notify", selection: $notifyMode) {
        Text("When I'm away from this Mac").tag(NotifySettings.Mode.away)
        Text("Always").tag(NotifySettings.Mode.always)
        Text("Never").tag(NotifySettings.Mode.never)
      }
      if notifyMode == .away {
        Stepper(value: $notifyDelay, in: NotifySettings.delayRange) {
          Text(Self.delaySentence(minutes: notifyDelay))
        }
      }
      Toggle("When a session offers something", isOn: $notifyOffers)
        .disabled(notifyMode == .never)
    } header: {
      Text("Notifications")
    } footer: {
      Text(Self.notifyFooter)
    }
  }

  nonisolated static let notifyFooter = String(
    localized:
      "Your phone is told when a session asks permission, asks a question, has a plan to review or an MCP server's form to fill in, ends its turn asking you something, or ends a turn you sent from the phone. The text is encrypted for the phone alone. A relay other than Drakar's sends no notifications."
  )

  nonisolated static func delaySentence(minutes: Int) -> String {
    minutes == 1
      ? String(localized: "Away after 1 minute without input, or when the screen locks")
      : String(localized: "Away after \(minutes) minutes without input, or when the screen locks")
  }

  /// How a phone's last notification went, for its row; nil before any.
  static func pushSentence(_ push: RemoteLink.LastPush?, now: Date = Date()) -> String? {
    guard let push else { return nil }
    switch push.status {
    case .sent:
      let when =
        Calendar.current.isDate(push.date, inSameDayAs: now)
        ? push.date.formatted(date: .omitted, time: .shortened)
        : push.date.formatted(date: .abbreviated, time: .shortened)
      return String(localized: "Last notification at \(when).")
    case .noToken: return String(localized: "Notifications are off on this phone.")
    case .limited: return String(localized: "Too many notifications today; more tomorrow.")
    case .refused: return String(localized: "The last notification didn't go through.")
    case .unavailable:
      return String(localized: "Drakar's relay sends notifications; this one doesn't.")
    case .unknown: return nil
    }
  }

  @ViewBuilder private var statusLine: some View {
    switch link.status {
    case .off: EmptyView()
    case .connecting: Label("Connecting to the relay…", systemImage: "circle.dotted")
    case .connected: Label("Connected to the relay", systemImage: "checkmark.circle")
    case .waiting(let reason):
      Label(
        String(localized: "Can't reach the relay: \(reason)"),
        systemImage: "exclamationmark.triangle"
      )
      .foregroundStyle(.orange)
    }
    if let problem = link.problem {
      Text(problem).font(.caption).foregroundStyle(.orange)
    }
  }
}

/// The QR code a phone scans, with how long it stays good.
private struct PairingCodeView: View {
  let pairing: RemoteLink.Pairing
  let cancel: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      if let image = QRCode.image(for: pairing.code.url.absoluteString, scale: 6) {
        Image(nsImage: image)
          .interpolation(.none)
          .resizable()
          .frame(width: 180, height: 180)
          .accessibilityLabel("Pairing code")
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("Scan with Drakar on your iPhone")
          .font(.headline)
        Text(
          "Open Drakar for iPhone and choose Pair with a Mac, or scan this code with the Camera."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let left = max(0, Int(pairing.expires.timeIntervalSince(context.date)))
          Text("Good for \(left / 60):\(String(format: "%02d", left % 60))")
            .monospacedDigit()
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Button("Cancel", action: cancel)
      }
    }
    .padding(.vertical, 4)
  }
}
