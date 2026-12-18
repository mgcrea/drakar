import Carbon.HIToolbox
import DrakarKit
import SwiftUI

/// Settings › Voice (docs/voice.md, "In Drakar"): on or off, the recognizer, Parakeet's model,
/// Apple's language and the push-to-talk key. A build that cannot use the microphone says why
/// and keeps the switch off.
struct VoiceSettingsPane: View {
  @AppStorage(PreferenceKey.voiceEnabled) private var isEnabled = false
  @AppStorage(PreferenceKey.voicePrefersApple) private var prefersApple = false
  @AppStorage(PreferenceKey.voiceAppleLanguage) private var appleLanguage = ""
  @AppStorage(PreferenceKey.voicePushToTalkKey) private var keyData = Data()
  @State private var confirmsRemoval = false
  @State private var actionError: String?

  private var voice: VoiceCoordinator { VoiceCoordinator.shared }
  private var provider: any VoiceEngineProvider { voice.provider }

  var body: some View {
    let unavailable = provider.availability.reason
    Form {
      Section {
        Toggle("Dictate into sessions", isOn: enabled(unavailable: unavailable))
          .disabled(unavailable != nil)
          .accessibilityIdentifier("settings.voiceEnabled")
        if let unavailable {
          Label(unavailable, systemImage: "mic.slash")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("settings.voiceUnavailable")
        }
      } footer: {
        Text(
          "The microphone runs only while you dictate. Everything is recognized on this Mac."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }

      Section("Recognizer") {
        Picker("Use", selection: $prefersApple) {
          Text("Parakeet when installed").tag(false)
          Text("Always Apple").tag(true)
        }
        .accessibilityIdentifier("settings.voiceEngine")
        parakeetRow
        Picker("Apple's language", selection: $appleLanguage) {
          Text("System").tag("")
          ForEach(provider.apple.languages) { language in
            Text(language.name).tag(language.id)
          }
        }
        .disabled(!provider.apple.isAvailable)
        .accessibilityIdentifier("settings.voiceAppleLanguage")
        if let reason = provider.apple.unavailableReason {
          Text(reason).font(.caption).foregroundStyle(.secondary)
        }
      }
      .disabled(unavailable != nil)

      Section {
        LabeledContent("Push to talk") {
          VoiceKeyRecorder(keyData: $keyData)
        }
      } header: {
        Text("Keys")
      } footer: {
        Text(
          "Hold the key in a Drakar window and talk; release it to put the words at the caret. Press Return while holding to send them too, Esc to cancel. With no composer focused, the words go to the session ⌘J would show, or fill the question or deny the permission it waits on. Session › Dictate does the same with no key held, and stops at a pause."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
      .disabled(unavailable != nil)
    }
    .formStyle(.grouped)
    .task { await provider.refresh() }
    .onChange(of: isEnabled) { voice.voiceSettingsChanged() }
    .onChange(of: prefersApple) { voice.voiceSettingsChanged() }
    .onChange(of: appleLanguage) { voice.voiceSettingsChanged() }
    .confirmationDialog(
      "Remove Parakeet?", isPresented: $confirmsRemoval, titleVisibility: .visible
    ) {
      Button("Remove", role: .destructive) {
        run {
          try await provider.removeParakeet()
          voice.voiceSettingsChanged()
        }
      }
    } message: {
      Text(
        provider.parakeetRemovalWarning()
          ?? String(localized: "Dictation uses Apple's recognizer until you download it again.")
      )
    }
  }

  /// Off, whatever was stored, in a build that cannot use the microphone.
  private func enabled(unavailable: String?) -> Binding<Bool> {
    Binding(
      get: { unavailable == nil && isEnabled },
      set: { isEnabled = $0 })
  }

  @ViewBuilder private var parakeetRow: some View {
    LabeledContent {
      HStack(spacing: 8) {
        switch provider.parakeet {
        case .notInstalled, .failed:
          Button("Download") {
            run {
              try await provider.downloadParakeet()
              voice.voiceSettingsChanged()
            }
          }
          .accessibilityIdentifier("settings.voiceDownload")
        case .downloading(let progress):
          ProgressView(value: progress).frame(width: 120)
          Button("Cancel") { provider.cancelParakeetDownload() }
            .accessibilityIdentifier("settings.voiceCancelDownload")
        case .installed:
          Button("Remove…") { confirmsRemoval = true }
            .accessibilityIdentifier("settings.voiceRemove")
        case .foundInFluidAudioFolder:
          EmptyView()
        }
      }
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text("Parakeet")
        Text(parakeetStatus)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .accessibilityIdentifier("settings.voiceParakeet")
    if let actionError {
      Text(actionError).font(.caption).foregroundStyle(.orange)
    }
  }

  private var parakeetStatus: String {
    switch provider.parakeet {
    case .notInstalled where provider.sharesModels:
      String(
        localized:
          "Not installed. 483 MB from Hugging Face, shared with Cadence once downloaded. Better than Apple's, 25 languages."
      )
    case .notInstalled:
      String(
        localized:
          "Not installed. 483 MB from Hugging Face, kept in Drakar's own folder: this build can't share models with Cadence. Better than Apple's, 25 languages."
      )
    case .foundInFluidAudioFolder where provider.isPreparingParakeet,
      .installed where provider.isPreparingParakeet:
      String(localized: "Preparing Parakeet… The first time on this Mac takes about 15 seconds.")
    case .foundInFluidAudioFolder:
      String(localized: "Found in FluidAudio's folder, where another app put it. Used as it is.")
    case .installed where provider.sharesModels:
      String(localized: "Installed, shared with Cadence and the other apps that use it.")
    case .installed:
      String(localized: "Installed in Drakar's own folder.")
    case .downloading(let progress):
      String(localized: "Downloading… \(Int(progress * 100))%")
    case .failed(let message): message
    }
  }

  private func run(_ action: @escaping () async throws -> Void) {
    actionError = nil
    Task {
      do { try await action() } catch { actionError = error.localizedDescription }
    }
  }
}

/// Records the push-to-talk key: the next chord typed while recording. Escape cancels; Delete
/// with no modifier puts back ⌥⇧Space. A chord a menu item already has is refused.
private struct VoiceKeyRecorder: View {
  @Binding var keyData: Data
  @State private var recording = false
  @State private var monitor: Any?
  @State private var problem: String?

  private var key: ComposerKeyChord { VoiceSettings.key(from: keyData) }

  var body: some View {
    HStack(spacing: 8) {
      if let problem {
        Text(problem).font(.caption).foregroundStyle(.orange)
      } else if recording {
        Text("Esc cancels, ⌫ resets").font(.caption).foregroundStyle(.secondary)
      }
      Button(recording ? "Type a shortcut…" : key.display) {
        if recording { stop() } else { start() }
      }
      .accessibilityIdentifier("settings.voiceKey")
    }
    .onDisappear(perform: stop)
  }

  private func start() {
    problem = nil
    recording = true
    VoiceKeyCapture.isRecording = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      handle(event) ? nil : event
    }
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    recording = false
    VoiceKeyCapture.isRecording = false
  }

  private func handle(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(
      .capsLock)
    let bare = flags.intersection([.command, .option, .control, .shift]).isEmpty
    if event.keyCode == UInt16(kVK_Escape), bare {
      stop()
      return true
    }
    if event.keyCode == UInt16(kVK_Delete), bare {
      keyData = Data()
      problem = nil
      stop()
      return true
    }
    switch ComposerKeyChord.record(
      keyCode: event.keyCode, flags: flags, characters: event.charactersIgnoringModifiers)
    {
    case .failure(let reason):
      problem =
        reason == .needsModifier
        ? String(localized: "Include ⌘, ⌥ or ⌃") : String(localized: "That key can't be used")
    case .success(let recorded):
      if recorded.key == "return" || recorded.key == "escape" {
        problem = String(localized: "Return and Esc are taken while you dictate")
      } else if let owner = recorded.menuOwner(in: NSApp.mainMenu) {
        problem = String(localized: "Already used by \(owner)")
      } else {
        keyData = VoiceSettings.data(for: recorded)
        problem = nil
        stop()
      }
    }
    return true
  }
}
