import DrakarKit
import SwiftUI

/// What a prompt's menu offers. The session works it out once (`of`), and each prompt takes
/// it for its message uuid (`at`): a prompt with none offers nothing; a session that can't
/// be forked from offers no fork; one Drakar doesn't drive offers no code rewind. During a
/// turn what is offered shows, the fork disabled on a prompt the turn took after it opened
/// (`Project.canForkFrom(_:at:)`), the code rewinds disabled: the turn may be writing the
/// files.
struct RewindOffer: Equatable {
  /// "Fork conversation from here".
  var fork: Bool
  /// "Rewind code to here"; also gates "Fork conversation and rewind code".
  var rewindCode: Bool
  /// Whether "Fork conversation from here" may be picked now.
  var forkEnabled = true
  /// Whether the code rewinds may be picked now: false while a turn runs. Nothing is queued.
  var rewindEnabled = true
  /// While a turn runs, the prompts it took after it opened, which no fork cuts before
  /// (`AgentSession.promptsTakenDuringTurn`); nil with none running. Read by `at`.
  var takenDuringTurn: Set<String>?

  static let nothing = RewindOffer(fork: false, rewindCode: false)

  var offersAnything: Bool { fork || rewindCode }

  /// The session's offer: `canFork` and `canRewindCode` as they read with no turn running;
  /// `takenDuringTurn` while one runs, the prompts that may not be forked from.
  static func of(canFork: Bool, canRewindCode: Bool, takenDuringTurn: Set<String>? = nil)
    -> RewindOffer
  {
    RewindOffer(
      fork: canFork, rewindCode: canRewindCode, rewindEnabled: takenDuringTurn == nil,
      takenDuringTurn: takenDuringTurn)
  }

  /// What the prompt with `messageID` offers of it: nothing without one.
  func at(_ messageID: String?) -> RewindOffer {
    guard let messageID else { return .nothing }
    var offer = self
    offer.forkEnabled = takenDuringTurn?.contains(messageID) != true
    // Resolved: the prompt redraws only when its own items change.
    offer.takenDuringTurn = nil
    return offer
  }
}

/// What a prompt's menu asks for; the session view acts on it.
enum RewindAction: Equatable {
  case fork(messageID: String, text: String)
  case rewind(messageID: String)
  case forkAndRewind(messageID: String, text: String)
}

/// Acts on a prompt menu's pick for one session. Equal per session row rather than a bare
/// closure, which SwiftUI cannot compare: every prompt reads it, and a new closure on each
/// update would redraw them all (as `OpenInEditorAction`). Each pick is checked again where
/// it acts: a fork refused (the prompt taken during a turn, not in the file) forks nothing, and a
/// rewind Drakar may not send now fails its sheet.
struct RewindMenuAction: Equatable {
  let item: ProjectSession
  let project: Project

  func callAsFunction(_ action: RewindAction) {
    let rewinds = item.session.rewinds
    switch action {
    case .fork(let messageID, let text):
      fork(from: messageID, text: text)
    case .rewind(let messageID):
      rewinds.start(Rewinds.Request(messageID: messageID, thenFork: false))
    case .forkAndRewind(let messageID, _):
      rewinds.start(Rewinds.Request(messageID: messageID, thenFork: true))
    }
  }

  /// Forks from the prompt `messageID`, its text (read from the transcript when not given)
  /// in the new session's composer. A fork not made is said in this session's conversation,
  /// `afterRewind` with the rewind that took before it (`Project.fork`).
  func fork(from messageID: String, text: String? = nil, afterRewind: Bool = false) {
    let text = text ?? promptText(messageID)
    Task { [item, project] in
      await project.fork(item, from: messageID, text: text, afterRewind: afterRewind)
    }
  }

  private func promptText(_ messageID: String) -> String {
    for entry in item.session.transcript.entries where entry.messageID == messageID {
      if case .prompt(let text) = entry.kind { return text }
    }
    return ""
  }

  static func == (a: Self, b: Self) -> Bool { a.item === b.item && a.project === b.project }
}

extension EnvironmentValues {
  /// Set by the session: what its prompts offer, before each prompt's own uuid is read
  /// (`RewindOffer.at`). Nil outside a session.
  @Entry var rewindOffer: RewindOffer? = nil
  /// Set by the session: acts on a prompt menu's pick.
  @Entry var rewindAction: RewindMenuAction? = nil
}

extension View {
  /// A prompt bubble's undo arrow, shown on hover, and the same items in its context menu.
  /// Read from the environment here, so the row around it stays `Equatable`; both values
  /// compare, so the bubble redraws only when what it offers changes.
  func rewindMenu(entryID: String, messageID: String?, text: String) -> some View {
    modifier(RewindMenu(entryID: entryID, messageID: messageID, text: text))
  }
}

private struct RewindMenu: ViewModifier {
  let entryID: String
  let messageID: String?
  let text: String

  @Environment(\.rewindOffer) private var rewindOffer
  @Environment(\.rewindAction) private var rewindAction
  @State private var isHovering = false

  func body(content: Content) -> some View {
    let offer = (rewindOffer ?? .nothing).at(messageID)
    if let messageID, let rewindAction, offer.offersAnything {
      HStack(alignment: .bottom, spacing: 6) {
        content
        Menu {
          RewindMenuItems(
            messageID: messageID, text: text, offer: offer, act: rewindAction.callAsFunction)
        } label: {
          Image(systemName: "arrow.uturn.backward")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Fork or rewind from here"))
        .accessibilityLabel(String(localized: "Fork or rewind from here"))
        .accessibilityIdentifier("prompt.rewind.\(entryID)")
        // In the accessibility tree all along, as the copy button is.
        .opacity(isHovering ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .padding(.bottom, 4)
      }
      .rowHoverTracked { isHovering = $0 }
      .contextMenu {
        RewindMenuItems(
          messageID: messageID, text: text, offer: offer, act: rewindAction.callAsFunction)
      }
    } else {
      content
    }
  }
}

/// The extension's three items, for whatever the offer allows.
private struct RewindMenuItems: View {
  let messageID: String
  let text: String
  let offer: RewindOffer
  let act: (RewindAction) -> Void

  var body: some View {
    if offer.fork {
      Button(String(localized: "Fork conversation from here")) {
        act(.fork(messageID: messageID, text: text))
      }
      .disabled(!offer.forkEnabled)
      .accessibilityIdentifier("prompt.rewind.fork")
    }
    if offer.rewindCode {
      Button(String(localized: "Rewind code to here")) {
        act(.rewind(messageID: messageID))
      }
      .disabled(!offer.rewindEnabled)
      .accessibilityIdentifier("prompt.rewind.code")
      if offer.fork {
        Button(String(localized: "Fork conversation and rewind code")) {
          act(.forkAndRewind(messageID: messageID, text: text))
        }
        .disabled(!offer.rewindEnabled)
        .accessibilityIdentifier("prompt.rewind.forkAndCode")
      }
    }
  }
}

/// A code rewind's confirmation, from the dry run to the outcome, in the extension's words.
/// Nothing is written before Rewind (or Continue) is pressed on the dry run's list. Once the
/// rewind is sent it may already be writing: the sheet stays until its outcome arrives.
struct RewindSheet: View {
  let rewinds: Rewinds
  /// Fork and rewind's Continue on a dry run that lists no files: the fork, with no rewind.
  let forkWithoutRewind: (String) -> Void

  /// The dry run's files as shown, worked out once per result: `shownPath` reads the disk.
  /// Kept through `.rewinding`, so the list stays up while the rewind runs.
  @State private var shown: (result: RewindResult, paths: [String])?

  private var thenFork: Bool { rewinds.request?.thenFork == true }

  /// The dry run on screen, from the cache only: the one ready once `onChange` seeded it, or
  /// the one being rewound.
  private var listed: (result: RewindResult, paths: [String])? {
    switch rewinds.phase {
    case .ready(let result): shown.flatMap { $0.result == result ? $0 : nil }
    case .rewinding: shown
    default: nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(thenFork ? String(localized: "Fork and rewind") : String(localized: "Rewind code"))
        .font(.headline)
        .accessibilityIdentifier("rewind.title")
      if thenFork, !isFailed {
        Text(RewindCopy.forkNote)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("rewind.forkNote")
      }
      content
      buttons
    }
    .padding(20)
    .frame(width: 480, alignment: .leading)
    // Esc and a click outside are Never mind, which waits for a rewind already sent.
    .interactiveDismissDisabled(rewinds.phase == .rewinding)
    .onChange(of: readyResult, initial: true) { _, result in
      guard let result else { return }
      shown = (result, result.filesChanged.map(rewinds.shownPath))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rewind.sheet")
  }

  private var readyResult: RewindResult? {
    if case .ready(let result) = rewinds.phase { return result }
    return nil
  }

  private var isFailed: Bool {
    if case .failed = rewinds.phase { return true }
    return false
  }

  @ViewBuilder private var content: some View {
    switch rewinds.phase {
    case .checking:
      checking
    case .ready, .rewinding:
      if let listed {
        files(of: listed.result, paths: listed.paths)
      } else {
        // The update before `onChange` seeds the cache.
        checking
      }
    case .failed(let line):
      VStack(alignment: .leading, spacing: 4) {
        Label(line, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.red)
          .accessibilityIdentifier("rewind.failure")
        if let detail = rewinds.detail {
          Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("rewind.detail")
        }
      }
    case .done, nil:
      EmptyView()
    }
  }

  private var checking: some View {
    ProgressView()
      .controlSize(.small)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("rewind.checking")
  }

  @ViewBuilder private func files(of result: RewindResult, paths: [String]) -> some View {
    if paths.isEmpty {
      Text(RewindCopy.nothingToRewind)
        .accessibilityIdentifier("rewind.nothing")
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
            Text(verbatim: path)
              .font(.callout.monospaced())
              .lineLimit(1)
              .truncationMode(.middle)
              .help(path)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 200)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("rewind.files")
      HStack(spacing: 6) {
        Text(verbatim: "+\(result.insertions)").foregroundStyle(.green)
        Text(verbatim: "\u{2212}\(result.deletions)").foregroundStyle(.red)
      }
      .font(.callout.monospacedDigit())
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("rewind.counts")
      Text(RewindCopy.warning)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("rewind.warning")
    }
  }

  @ViewBuilder private var buttons: some View {
    let isRewinding = rewinds.phase == .rewinding
    HStack {
      if isRewinding {
        ProgressView().controlSize(.small).accessibilityIdentifier("rewind.rewinding")
      }
      Spacer()
      Button(String(localized: "Never mind")) { rewinds.cancel() }
        .keyboardShortcut(.cancelAction)
        .disabled(isRewinding)
        .accessibilityIdentifier("rewind.cancel")
      primary
    }
  }

  /// Rewind (Continue for Fork and rewind) on the dry run's list, and while it waits on
  /// either request; none for a failure, or for a plain rewind with nothing to rewind. Only
  /// Fork and rewind's Continue on an empty list, which writes nothing, takes Return.
  @ViewBuilder private var primary: some View {
    let title = thenFork ? String(localized: "Continue") : String(localized: "Rewind")
    switch rewinds.phase {
    case .checking, .rewinding:
      Button(title) {}
        .disabled(true)
        .accessibilityIdentifier("rewind.confirm")
    case .ready(let result) where !result.filesChanged.isEmpty:
      // No default action: Return never writes files.
      Button(title) { rewinds.confirm() }
        .accessibilityIdentifier("rewind.confirm")
    case .ready where thenFork:
      Button(title) {
        guard let messageID = rewinds.request?.messageID else { return }
        forkWithoutRewind(messageID)
      }
      .keyboardShortcut(.defaultAction)
      .accessibilityIdentifier("rewind.confirm")
    case .ready, .failed, .done, nil:
      EmptyView()
    }
  }
}
