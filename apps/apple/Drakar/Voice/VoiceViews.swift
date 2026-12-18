import DrakarKit
import SwiftUI

extension EnvironmentValues {
  /// The tab a session's views belong to (`ProjectSession.id`), for dictation: its composer
  /// registers under it, and its question panels take the words heard for it.
  @Entry var voiceSessionID: UUID?
}

/// The composer's side of dictation: tells `VoiceCoordinator` where the selection is, how to
/// put the caret after the words, how to send, and how Undo takes the words back, for as long
/// as the composer is on screen.
struct VoiceComposerAnchor: ViewModifier {
  let session: UUID?
  let isFocused: Bool
  let selection: () -> NSRange?
  let place: (Int, String) -> Void
  let submit: () -> Void
  /// Sets the draft to the second text when it is the first; whether it did.
  let undo: (_ from: String, _ to: String) -> Bool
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
      .init(
        window: window, isFocused: isFocused, selection: selection, place: place, submit: submit,
        registerUndo: { [weak window] placed, original in
          Self.registerUndo(placed: placed, original: original, in: window, set: undo)
        }))
  }

  /// One Undo for the dictated words: the draft back as it was when talking began, if it is
  /// still as the words left it; Redo puts them back. The window's undo manager, the one ⌘Z
  /// reaches from the composer's field and from the window alike.
  static func registerUndo(
    placed: String, original: String, in window: NSWindow?,
    set: @escaping (_ from: String, _ to: String) -> Bool
  ) {
    guard let manager = window?.undoManager, placed != original else { return }
    registerSwap(from: placed, to: original, in: manager, set: set)
  }

  /// Registers going from `from` to `to`, and when that is done, back again.
  private static func registerSwap(
    from: String, to: String, in manager: UndoManager,
    set: @escaping (_ from: String, _ to: String) -> Bool
  ) {
    manager.registerUndo(withTarget: manager) { manager in
      MainActor.assumeIsolated {
        guard set(from, to) else { return }
        registerSwap(from: to, to: from, in: manager, set: set)
      }
    }
    manager.setActionName(String(localized: "Dictation"))
  }
}

extension View {
  func voiceComposer(
    session: UUID?, isFocused: Bool, selection: @escaping () -> NSRange?,
    place: @escaping (Int, String) -> Void, submit: @escaping () -> Void,
    undo: @escaping (_ from: String, _ to: String) -> Bool
  ) -> some View {
    modifier(
      VoiceComposerAnchor(
        session: session, isFocused: isFocused, selection: selection, place: place,
        submit: submit, undo: undo))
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
