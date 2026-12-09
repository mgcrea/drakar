import DrakarKit
import SwiftUI

extension EnvironmentValues {
  /// The shown session's "Continue When It Resets"; nil outside a session that can send.
  @Entry var limitResume: LimitResume? = nil
}

/// What the card of the usage limit holding now offers.
struct LimitResume {
  /// The note of the limit holding now: an older one only says what happened.
  var entryID: String?
  var held: ProjectSession.HeldResume?
  var hold: () -> Void
  var cancel: () -> Void
  /// The Claude accounts the session could move to, to go on now rather than at the reset.
  var otherAccounts: [ClaudeAccount] = []
  var continueOn: (ClaudeAccount) -> Void = { _ in }
}

/// A turn the API refused, drawn as what it is rather than as a reply: what refused it, when
/// a usage limit lifts with a countdown, and for the limit holding now, an offer to go on by
/// itself once it does.
struct APIErrorCard: View {
  let entryID: String
  let error: APIErrorNote
  @Environment(\.limitResume) private var resume

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label {
        Text(error.title).fontWeight(.semibold)
      } icon: {
        Image(systemName: icon).foregroundStyle(tint)
      }
      FindableText(error.text, key: "failure")
        .font(.caption)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
      if let reset = error.resetsAt {
        // The offer goes with the reset it waits for, as the countdown does.
        TimelineView(.periodic(from: .now, by: 30)) { context in
          VStack(alignment: .leading, spacing: 6) {
            resetLine(reset, now: context.date)
            if let resume, resume.entryID == entryID, error.isLimit(at: context.date) {
              resumeControls(resume).padding(.top, 2)
            }
          }
        }
      }
    }
    .font(.callout)
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.25)))
    .copyOnHover(error.text)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("transcript.apiError")
  }

  private var tint: Color { error.kind == .rateLimit ? .orange : .red }

  private var icon: String {
    switch error.kind {
    case .rateLimit: "hourglass"
    case .authentication: "person.crop.circle.badge.exclamationmark"
    case .billing: "creditcard"
    case .server, .invalidRequest, .other: "exclamationmark.triangle"
    }
  }

  @ViewBuilder private func resetLine(_ reset: Date, now: Date) -> some View {
    let moment = reset.formatted(date: .abbreviated, time: .shortened)
    if reset > now {
      Label(
        "Resets in \(UsageCountdown.text(from: now, to: reset)) · \(moment)",
        systemImage: "clock"
      )
      .monospacedDigit()
      .help(reset.formatted(date: .complete, time: .shortened))
    } else {
      Label("Reset \(moment)", systemImage: "clock")
        .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func resumeControls(_ resume: LimitResume) -> some View {
    if let held = resume.held {
      HStack(spacing: 8) {
        Label(
          "Sends “\(held.text)” at \(held.at.formatted(date: .omitted, time: .shortened))",
          systemImage: "clock.arrow.circlepath"
        )
        .lineLimit(1)
        .truncationMode(.middle)
        Button("Cancel", action: resume.cancel)
          .controlSize(.small)
          .accessibilityIdentifier("apiError.cancelResume")
      }
      .font(.caption)
    } else {
      HStack(spacing: 8) {
        Button(action: resume.hold) {
          Label("Continue When It Resets", systemImage: "clock.arrow.circlepath")
        }
        .help(
          "Sends what the composer holds, or “\(ProjectSession.resumeText)” when it is empty, a minute after the limit resets"
        )
        .accessibilityIdentifier("apiError.holdResume")
        otherAccountControl(resume)
      }
      .controlSize(.small)
    }
  }

  /// Going on now under another account: a button for the only other one, a menu for
  /// several. One at its own limit is offered greyed, so the reason it cannot go is seen.
  @ViewBuilder private func otherAccountControl(_ resume: LimitResume) -> some View {
    let store = AccountStore.shared
    let help = String(
      localized:
        "Moves the session to that account and sends what the composer holds, or “\(ProjectSession.resumeText)” when it is empty"
    )
    if resume.otherAccounts.count == 1, let other = resume.otherAccounts.first {
      Button {
        resume.continueOn(other)
      } label: {
        Label(
          "Continue on \(store.profile(for: other).name)",
          systemImage: "person.crop.circle.badge.arrow.forward")
      }
      .disabled(isLimited(other))
      .help(help)
      .accessibilityIdentifier("apiError.continueOnAccount")
    } else if resume.otherAccounts.count > 1 {
      Menu {
        ForEach(resume.otherAccounts, id: \.key) { other in
          let profile = store.profile(for: other)
          Button(profile.plan.map { "\(profile.name) (\($0))" } ?? profile.name) {
            resume.continueOn(other)
          }
          .disabled(isLimited(other))
        }
      } label: {
        Label("Continue on Another Account", systemImage: "person.crop.circle.badge.arrow.forward")
      }
      .fixedSize()
      .help(help)
      .accessibilityIdentifier("apiError.continueOnAccount")
    }
  }

  private func isLimited(_ account: ClaudeAccount) -> Bool {
    SessionMoves.prefersMoving([AccountStore.shared.usage(for: account)], now: .now)
  }
}
