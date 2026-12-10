import DrakarKit
import SwiftUI

/// What the composer's Review button, and the plan panel's, need of the window
/// (docs/superpowers/specs/2026-11-28-review-design.md).
struct ReviewControl {
  /// The session's own agent, which the default reviewer differs from.
  let sessionAgent: AgentKind
  /// Why a review of the subject (nil, the guess) can't start now, at the agent (nil, any);
  /// nil when it can.
  let refusal: (ReviewSubject.Kind?, AgentKind?) -> String?
  /// Starts a review at the agent, on the subject (nil, the guess).
  let start: (AgentKind, ReviewSubject.Kind?) -> Void
  /// Starts a review on the subject at each of `allAgents`.
  var startAll: (ReviewSubject.Kind?) -> Void = { _ in }
  /// What Review with All Agents asks: every agent installed but the session's own.
  var allAgents: () -> [AgentKind] = { [] }
  /// How many files the conversation edited, which a review of the work is scoped to.
  var workFiles: () -> Int = { 0 }

  /// The agent reviews go to: the last one picked, else another than the session's.
  func reviewer(picked: String) -> AgentKind {
    AgentKind(rawValue: picked) ?? (sessionAgent == .claude ? .codex : .claude)
  }
}

/// Review, on the composer's toolbar, a menu as the provider pill is: each agent reviews the
/// guessed subject, or all of them at once; the submenus review one subject; the last agent
/// picked is ticked. ⌥-click skips the menu: the ticked agent reviews the guessed subject.
struct ReviewButton: View {
  let control: ReviewControl
  @AppStorage(PreferenceKey.reviewerAgent) private var picked = ""
  @AppStorage(PreferenceKey.reviewSendsBack) private var sendsBack = true

  private var reviewer: AgentKind { control.reviewer(picked: picked) }

  var body: some View {
    let refusal = control.refusal(nil, nil)
    Menu {
      Section("Review with") {
        ReviewAgentItems(control: control, subject: nil, reviewer: reviewer)
      }
      Section {
        Menu(workTitle) {
          ReviewAgentItems(control: control, subject: .work, reviewer: reviewer)
        }
        Menu("Review Last Answer") {
          ReviewAgentItems(control: control, subject: .answer, reviewer: reviewer)
        }
        Menu("Answer Last Question") {
          ReviewAgentItems(control: control, subject: .question, reviewer: reviewer)
        }
      }
      Section {
        Menu("Brainstorm the Draft") {
          ReviewAgentItems(control: control, subject: .brainstorm, reviewer: reviewer)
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
      if control.refusal(nil, reviewer) == nil {
        OptionClickCatcher { control.start(reviewer, nil) }
      }
    }
    .help(
      refusal
        ?? String(
          localized:
            "Ask another agent to review: a waiting plan, else the question the last turn asked, else this conversation's uncommitted changes, else the last answer. Brainstorm the Draft asks other agents about what you typed. ⌥-click to review with \(reviewer.name) now."
        )
    )
    .task { await InstalledAgents.shared.refresh() }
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
}

/// Review Plan, on the plan panel: a click asks the ticked agent, the menu any agent or all
/// of them.
struct ReviewPlanButton: View {
  let control: ReviewControl
  @AppStorage(PreferenceKey.reviewerAgent) private var picked = ""

  var body: some View {
    let ticked = control.reviewer(picked: picked)
    let refusal = control.refusal(.plan, nil)
    // The ticked agent, else, it reviewing already, the first other one free to join.
    let reviewer = ([ticked] + AgentKind.allCases).first { agent in
      agent != control.sessionAgent || agent == ticked
        ? InstalledAgents.shared.has(agent) && control.refusal(.plan, agent) == nil : false
    }
    Menu {
      ReviewAgentItems(control: control, subject: .plan, reviewer: ticked)
    } label: {
      Label("Review Plan", systemImage: "checkmark.seal")
    } primaryAction: {
      if let reviewer { control.start(reviewer, .plan) }
    }
    .menuStyle(.button)
    .fixedSize()
    .controlSize(.small)
    .disabled(refusal != nil)
    .help(
      refusal
        ?? reviewer.map { String(localized: "Ask \($0.name) to review this plan first") }
        ?? String(localized: "Every agent is reviewing this plan already.")
    )
    .task { await InstalledAgents.shared.refresh() }
    .accessibilityIdentifier("plan.review")
  }
}

/// A Review menu's agents for one subject: All Agents when two or more others are
/// installed, then each agent, the ticked one marked, one not installed or already reviewing
/// disabled.
private struct ReviewAgentItems: View {
  let control: ReviewControl
  let subject: ReviewSubject.Kind?
  let reviewer: AgentKind

  var body: some View {
    let all = control.allAgents()
    if all.count >= 2 {
      Button("All Agents") { control.startAll(subject) }
        .disabled(all.allSatisfy { control.refusal(subject, $0) != nil })
      Divider()
    }
    ForEach(AgentKind.allCases, id: \.self) { agent in
      let installed = InstalledAgents.shared.has(agent)
      Button {
        control.start(agent, subject)
      } label: {
        let name = installed ? agent.name : String(localized: "\(agent.name) (not installed)")
        if agent == reviewer {
          Label(name, systemImage: "checkmark")
        } else {
          Text(name)
        }
      }
      .disabled(!installed || control.refusal(subject, agent) != nil)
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

/// Above the composer while a session's reviews run or wait to be used: one card each, and
/// over two or more how many are done, with Use All.
struct ReviewCards: View {
  let reviews: [(link: ReviewLink, state: ReviewState)]
  let use: (ReviewLink) -> Void
  let useAll: () -> Void
  let open: (ReviewLink) -> Void
  let dismiss: (ReviewLink) -> Void

  var body: some View {
    VStack(spacing: 0) {
      if reviews.count > 1 {
        let done = reviews.filter { !$0.state.isUnsettled }.count
        let ready = reviews.filter { if case .ready = $0.state { true } else { false } }.count
        HStack(spacing: 8) {
          Text(
            reviews.first?.link.subject.asksForIdeas == true
              ? "\(done) of \(reviews.count) answers in"
              : "\(done) of \(reviews.count) reviews done"
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          Spacer(minLength: 8)
          if ready > 1 {
            Button("Use All", action: useAll)
              .help("Put every finished review in the composer, to trim and send")
              .accessibilityIdentifier("review.useAll")
          }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.top, 7)
      }
      ForEach(reviews, id: \.link.reviewerID) { review in
        ReviewCard(
          agent: review.link.agent, ideas: review.link.subject.asksForIdeas, state: review.state,
          use: { use(review.link) },
          open: { open(review.link) }, dismiss: { dismiss(review.link) })
      }
    }
  }
}

/// One review's card: what the reviewer is doing, or its verdict, and what to do with it.
struct ReviewCard: View {
  let agent: AgentKind
  /// It answers a question or a brainstorm rather than reviews.
  var ideas = false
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
        text(
          ideas
            ? String(localized: "\(agent.name) is thinking it through…")
            : String(localized: "Reviewing with \(agent.name)…"))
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
