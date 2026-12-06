import DrakarKit
import SwiftUI

/// What the composer's Review button needs of the window
/// (docs/superpowers/specs/2026-11-28-review-design.md).
struct ReviewControl {
  /// The session's own agent, which the default reviewer differs from.
  let sessionAgent: AgentKind
  /// Why a review of the subject (nil, the guess) can't start now; nil when it can.
  let refusal: (ReviewSubject.Kind?) -> String?
  /// Starts a review at the agent, on the subject (nil, the guess).
  let start: (AgentKind, ReviewSubject.Kind?) -> Void
  /// How many files the conversation edited, which a review of the work is scoped to.
  var workFiles: () -> Int = { 0 }
}

/// Review, on the composer's toolbar, a menu as the provider pill is: each agent reviews the
/// guessed subject; the submenus review one subject; the last agent picked is ticked.
/// ⌥-click skips the menu: the ticked agent reviews the guessed subject.
struct ReviewButton: View {
  let control: ReviewControl
  @AppStorage(PreferenceKey.reviewerAgent) private var picked = ""
  @AppStorage(PreferenceKey.reviewSendsBack) private var sendsBack = true

  private var reviewer: AgentKind {
    AgentKind(rawValue: picked) ?? (control.sessionAgent == .claude ? .codex : .claude)
  }

  var body: some View {
    let refusal = control.refusal(nil)
    Menu {
      Section("Review with") {
        agents(subject: nil, refused: refusal != nil)
      }
      Section {
        Menu(workTitle) { agents(subject: .work, refused: control.refusal(.work) != nil) }
        Menu("Review Last Answer") {
          agents(subject: .answer, refused: control.refusal(.answer) != nil)
        }
      }
      Section {
        Toggle("Send Review Back Automatically", isOn: $sendsBack)
      }
      if let refusal {
        Divider()
        Text(refusal)
      }
    } label: {
      Label("Review", systemImage: "checkmark.seal")
        .labelStyle(.iconOnly)
        .pill(filled: false, horizontalPadding: 4)
    }
    .pillMenu()
    .overlay {
      if refusal == nil {
        OptionClickCatcher { control.start(reviewer, nil) }
      }
    }
    .help(
      refusal
        ?? String(
          localized:
            "Ask another agent to review: a waiting plan, else this conversation's uncommitted changes, else the last answer. ⌥-click to review with \(reviewer.name) now."
        )
    )
    .accessibilityLabel("Review")
    .accessibilityIdentifier("composer.review")
  }

  /// "Review Work", with the files it is scoped to when the conversation edited some.
  private var workTitle: String {
    switch control.workFiles() {
    case 0: String(localized: "Review Work")
    case 1: String(localized: "Review Work (1 file)")
    case let count: String(localized: "Review Work (\(count) files)")
    }
  }

  private func agents(subject: ReviewSubject.Kind?, refused: Bool) -> some View {
    ForEach(AgentKind.allCases, id: \.self) { agent in
      Button {
        control.start(agent, subject)
      } label: {
        if agent == reviewer {
          Label(agent.name, systemImage: "checkmark")
        } else {
          Text(agent.name)
        }
      }
      .disabled(refused)
    }
  }
}

/// Over a menu, takes an ⌥-click for its own action and lets every other click through to
/// the menu beneath.
private struct OptionClickCatcher: NSViewRepresentable {
  let action: () -> Void

  func makeNSView(context: Context) -> CatcherView { CatcherView() }

  func updateNSView(_ view: CatcherView, context: Context) { view.action = action }

  final class CatcherView: NSView {
    var action: () -> Void = {}

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.option)
      else { return nil }
      return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { action() }
  }
}

/// Above the composer while a review runs or waits to be used: what the reviewer is doing,
/// or its verdict, and what to do with it.
struct ReviewCard: View {
  let agent: AgentKind
  let state: ReviewState
  let use: () -> Void
  let open: () -> Void
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      AgentIcon(agent: agent)
      switch state {
      case .running:
        ProgressView().controlSize(.small)
        text(String(localized: "Reviewing with \(agent.name)…"))
        Spacer(minLength: 8)
        Button("Open", action: open)
        Button("Cancel", action: dismiss)
      case .needsYou:
        Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
        text(String(localized: "\(agent.name) needs you to go on with the review"))
        Spacer(minLength: 8)
        Button("Open", action: open).buttonStyle(.borderedProminent)
        Button("Cancel", action: dismiss)
      case .ready(let result):
        text(String(localized: "\(agent.name): \(result.summary)"))
        Spacer(minLength: 8)
        Button("Use", action: use)
          .buttonStyle(.borderedProminent)
          .tint(Theme.accent)
          .help("Put the review in the composer, to trim and send")
          .accessibilityIdentifier("review.use")
        Button("Open", action: open)
        Button("Dismiss", action: dismiss)
      case .failed(let message):
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        text(message)
        Spacer(minLength: 8)
        Button("Open", action: open)
        Button("Dismiss", action: dismiss)
      }
    }
    .controlSize(.small)
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("review.card")
  }

  private func text(_ string: String) -> some View {
    Text(string).font(.callout).lineLimit(1).truncationMode(.tail).help(string)
  }
}
