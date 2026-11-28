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
}

/// Review, on the composer's toolbar: a click asks the last reviewer picked about the guessed
/// subject; its menu picks the reviewer, or a subject to review at once.
struct ReviewButton: View {
  let control: ReviewControl
  @AppStorage(PreferenceKey.reviewerAgent) private var picked = ""

  private var reviewer: AgentKind {
    AgentKind(rawValue: picked) ?? (control.sessionAgent == .claude ? .codex : .claude)
  }

  var body: some View {
    Menu {
      Section("Reviewer") {
        ForEach(AgentKind.allCases, id: \.self) { agent in
          Button {
            ReviewerChoice.remember(agent)
          } label: {
            if agent == reviewer {
              Label(agent.name, systemImage: "checkmark")
            } else {
              Text(agent.name)
            }
          }
        }
      }
      Section {
        Button("Review Work with \(reviewer.name)") { control.start(reviewer, .work) }
          .disabled(control.refusal(.work) != nil)
        Button("Review Last Answer with \(reviewer.name)") { control.start(reviewer, .answer) }
          .disabled(control.refusal(.answer) != nil)
      }
      if let refusal = control.refusal(nil) {
        Divider()
        Text(refusal)
      }
    } label: {
      Label("Review", systemImage: "checkmark.seal")
        .labelStyle(.iconOnly)
        .pill(filled: false, horizontalPadding: 4)
    } primaryAction: {
      control.start(reviewer, nil)
    }
    .pillMenu()
    .help(
      control.refusal(nil)
        ?? String(
          localized:
            "Ask \(reviewer.name) to review: the uncommitted changes, else the last answer. Hold for more."
        )
    )
    .accessibilityLabel("Review")
    .accessibilityIdentifier("composer.review")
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
