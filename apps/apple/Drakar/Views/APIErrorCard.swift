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
      Button(action: resume.hold) {
        Label("Continue When It Resets", systemImage: "clock.arrow.circlepath")
      }
      .controlSize(.small)
      .help(
        "Sends what the composer holds, or “\(ProjectSession.resumeText)” when it is empty, a minute after the limit resets"
      )
      .accessibilityIdentifier("apiError.holdResume")
    }
  }
}
