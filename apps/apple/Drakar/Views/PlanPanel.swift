import DrakarKit
import SwiftUI

/// What is being written back about a plan. Kept with the session (`CardDisclosure`): its view
/// goes when enough other sessions are shown, in any window.
@MainActor @Observable final class PlanDraft {
  var feedback = ""
  /// The last of the plan's reviews put in the field: shown again, the panel adds none twice.
  private var filled = 0

  /// Adds a finished review to what the person wrote, or the plan's reviews so far to nothing.
  /// False when it is in already.
  func take(_ fill: PlanFeedbackFill?) -> Bool {
    guard let fill, fill.serial != filled else { return false }
    if !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      feedback += "\n\n" + fill.latest
    } else {
      feedback = filled == 0 ? fill.text : fill.latest
    }
    filled = fill.serial
    return true
  }
}

/// `ExitPlanMode`, answered in place of the composer as the extension answers it: the plan,
/// then its three choices. Run it with edits accepted, run it approving each edit, or keep
/// planning, with what to change or without, which ends the turn. 1, 2 and 3 pick a choice;
/// Return in the field sends the feedback; Esc keeps planning.
struct PlanPanel: View {
  let plan: String
  /// The model takes auto mode, so the first choice runs the plan in it rather than in
  /// acceptEdits, as the extension offers it.
  let offersAutoMode: Bool
  let approve: (_ editsManually: Bool) -> Void
  let keepPlanning: (_ feedback: String) -> Void
  /// Opens the plan's file in the side editor; nil, no button, where the session cannot be
  /// asked for it.
  var openPlan: (() -> Void)? = nil
  /// Asks other agents to review the plan (`Project.review`); nil, no button.
  var review: ReviewControl? = nil
  /// What a finished review puts in the feedback field, to send with 3 or Return.
  var fill: PlanFeedbackFill? = nil

  /// Nil keeps the panel's own.
  var draft: PlanDraft? = nil

  @State private var own = PlanDraft()
  private var written: PlanDraft { draft ?? own }
  private var feedback: String {
    get { written.feedback }
    nonmutating set { written.feedback = newValue }
  }
  @FocusState private var focus: Focus?

  private enum Focus: Hashable { case panel, feedback }

  private var hasFeedback: Bool {
    !feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("Claude's plan", systemImage: "list.bullet.clipboard")
          .font(.headline)
        Spacer()
        if let review { ReviewPlanButton(control: review) }
        if let openPlan {
          Button("Open Plan File", action: openPlan)
            .controlSize(.small)
            .help("Open the plan's file in the editor (⌥⌘P)")
            .accessibilityIdentifier("plan.open")
        }
      }
      ScrollView {
        MarkdownView(text: plan)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 320)
      .fixedSize(horizontal: false, vertical: true)
      .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
      .accessibilityIdentifier("plan.text")
      Text("Accept this plan?").font(.callout.weight(.semibold))
      VStack(alignment: .leading, spacing: 6) {
        choice(
          1,
          offersAutoMode
            ? String(localized: "Yes, and use auto mode")
            : String(localized: "Yes, and auto-accept edits"),
          id: "plan.approve", prominent: !hasFeedback
        ) { approve(false) }
        choice(2, String(localized: "Yes, and approve edits manually"), id: "plan.approveManually")
        {
          approve(true)
        }
        HStack(spacing: 8) {
          choice(
            3,
            hasFeedback
              ? String(localized: "Send feedback and keep planning")
              : String(localized: "No, keep planning"),
            id: "plan.keepPlanning", prominent: hasFeedback
          ) { keepPlanning(feedback) }
          TextField("Tell Claude what to change", text: Bindable(written).feedback, axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
            .focused($focus, equals: .feedback)
            // Empty, Return would end the turn by accident; that takes 3 or the button.
            .onSubmit { if hasFeedback { keepPlanning(feedback) } }
            .accessibilityIdentifier("plan.feedback")
        }
      }
      Text("1, 2 or 3 to choose · Esc to keep planning")
        .font(.caption)
        .foregroundStyle(.tertiary)
    }
    .padding(12)
    .focusable()
    .focusEffectDisabled()
    .focused($focus, equals: .panel)
    .onAppear {
      focus = written.take(fill) ? .feedback : .panel
    }
    // A second review used adds to the first, and to what the person wrote.
    .onChange(of: fill) { _, fill in
      if written.take(fill) { focus = .feedback }
    }
    .onKeyPress(characters: .decimalDigits, phases: .down) { press in
      guard focus != .feedback else { return .ignored }
      switch press.characters {
      case "1": approve(false)
      case "2": approve(true)
      case "3": keepPlanning(feedback)
      default: return .ignored
      }
      return .handled
    }
    .onKeyPress(.escape) {
      // In the field, Esc backs out of the note, never sends it.
      if focus == .feedback {
        feedback = ""
        focus = .panel
      } else {
        keepPlanning("")
      }
      return .handled
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Claude has a plan for you to review")
    .accessibilityIdentifier("plan.panel")
  }

  private func choice(
    _ number: Int, _ title: String, id: String, prominent: Bool = false,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        Text(title)
      }
    }
    .buttonStyle(.bordered)
    .tint(prominent ? Theme.accent : nil)
    .accessibilityIdentifier(id)
  }
}

#Preview {
  PlanPanel(
    plan: "# Add hello.txt\n\n## Steps\n1. Check it is not there.\n2. Write it.",
    offersAutoMode: false, approve: { _ in }, keepPlanning: { _ in }
  )
  .frame(width: 560)
}
