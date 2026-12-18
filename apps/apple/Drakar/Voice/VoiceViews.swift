import DrakarKit
import SwiftUI

extension EnvironmentValues {
  /// The tab a session's views belong to (`ProjectSession.id`), for dictation: its composer
  /// registers under it, and its question panels take the words heard for it.
  @Entry var voiceSessionID: UUID?
}

/// The composer's side of dictation: tells `VoiceCoordinator` where the caret is, how to put
/// it after the words, and how to send, for as long as the composer is on screen.
struct VoiceComposerAnchor: ViewModifier {
  let session: UUID?
  let isFocused: Bool
  let caret: () -> Int?
  let place: (Int, String) -> Void
  let submit: () -> Void
  @State private var window: NSWindow?

  func body(content: Content) -> some View {
    content
      .background(WindowReader { window = $0 })
      .onAppear(perform: register)
      .onChange(of: window) { register() }
      .onChange(of: session) { old, _ in
        if let old { VoiceCoordinator.shared.unregister(old) }
        register()
      }
      .onChange(of: isFocused) { _, focused in
        if let session { VoiceCoordinator.shared.composerFocusChanged(session, focused: focused) }
      }
      .onDisappear {
        if let session { VoiceCoordinator.shared.unregister(session) }
      }
  }

  private func register() {
    guard let session else { return }
    VoiceCoordinator.shared.register(
      session,
      .init(window: window, isFocused: isFocused, caret: caret, place: place, submit: submit))
  }
}

extension View {
  func voiceComposer(
    session: UUID?, isFocused: Bool, caret: @escaping () -> Int?,
    place: @escaping (Int, String) -> Void, submit: @escaping () -> Void
  ) -> some View {
    modifier(
      VoiceComposerAnchor(
        session: session, isFocused: isFocused, caret: caret, place: place, submit: submit))
  }
}

/// A small microphone while a dictation aimed at `session` runs: Drakar shows nothing else,
/// and macOS shows its orange dot. Nothing at all while none does.
struct DictatingIndicator: View {
  let session: UUID?

  var body: some View {
    let controller = VoiceCoordinator.shared.controller
    if let session, controller.isActive, controller.target?.session == session {
      Image(systemName: controller.phase == .finishing ? "waveform" : "mic.fill")
        .foregroundStyle(.red)
        .symbolEffect(.pulse, isActive: controller.phase == .listening)
        .help(help(controller))
        .accessibilityLabel("Dictating")
        .accessibilityIdentifier("composer.dictating")
    }
  }

  private func help(_ controller: DictationController) -> String {
    if controller.phase == .starting, controller.engine == .parakeet,
      VoiceCoordinator.shared.provider.isPreparingParakeet
    {
      return String(
        localized: "Preparing Parakeet… The first time on this Mac takes about 15 seconds.")
    }
    return switch controller.origin {
    case .menu: String(localized: "Dictating. Stops at a pause; Esc cancels.")
    case .pushToTalk, nil:
      String(
        localized: "Dictating. Release the key to place the words, Return to send too; Esc cancels."
      )
    }
  }
}

/// Session › Dictate, beside Next Session Needing You: dictates to ⌘J's pick (the shown
/// session when none needs you), no key held; ends at a pause, on the item again, or at 60
/// seconds.
struct VoiceMenuCommand: View {
  let project: Project?
  @FocusedValue(\.homeAttention) private var homeAttention
  @AppStorage(PreferenceKey.voiceEnabled) private var isEnabled = false

  var body: some View {
    let voice = VoiceCoordinator.shared
    let controller = voice.controller
    let attention = project?.anyProjectAttention ?? homeAttention
    if isEnabled {
      if controller.isActive {
        Button(controller.origin == .menu ? "Stop Dictation" : "Cancel Dictation") {
          voice.toggleFromMenu(project: project, attention: attention)
        }
      } else {
        Button(
          attention?.hasNext == true
            ? "Dictate to Next Session Needing You" : "Dictate to This Session"
        ) {
          voice.toggleFromMenu(project: project, attention: attention)
        }
        .disabled(
          !voice.canDictate || (attention?.hasNext != true && project?.selected == nil))
      }
    }
  }
}
