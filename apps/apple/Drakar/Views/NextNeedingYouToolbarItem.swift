import DrakarMCP
import SwiftUI

/// Session › Next Session Needing You in the toolbar: how many sessions besides the shown one
/// want the person, in any project window, and a click to go to the next. Greyed out when
/// nothing does, unread included. Beside it, how many agents work and sleep everywhere
/// (`Fleet`), and a click on those lists them all.
struct NextNeedingYouToolbarItem: View {
  /// Nil on Home.
  let project: Project?
  /// Home's own, nil in a project's window.
  var homeAttention: AnyProjectAttention? = nil

  var body: some View {
    HStack(spacing: 2) {
      next
      FleetButton()
    }
  }

  private var next: some View {
    let attention = project?.anyProjectAttention ?? homeAttention
    let waiting = attention?.waiting ?? 0
    return Button {
      attention?.next()?.show()
    } label: {
      HStack(spacing: 3) {
        Image(systemName: "arrow.down.circle")
        if waiting > 0 {
          Text(waiting, format: .number)
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .background(Capsule().fill(Theme.accent))
        }
      }
      .fixedSize()
    }
    .disabled(attention?.hasNext != true)
    .help(Self.help(waiting: waiting))
    .accessibilityLabel("Next Session Needing You")
    .accessibilityValue(waiting == 0 ? "" : Self.help(waiting: waiting))
    .accessibilityIdentifier("window.nextNeedingYou")
  }

  static func help(waiting: Int) -> String {
    switch waiting {
    case 0: String(localized: "Next session needing you (⌘J)")
    case 1: String(localized: "1 other session needs you, in any project (⌘J)")
    default: String(localized: "\(waiting) other sessions need you, in any project (⌘J)")
    }
  }
}

/// How many agents work and sleep, in every project, on this Mac and the runner; a click
/// lists every live session by what it wants of the person.
struct FleetButton: View {
  @State private var fleet = Fleet.shared
  @State private var isShowingList = false

  var body: some View {
    let counts = fleet.counts
    Button {
      isShowingList.toggle()
    } label: {
      HStack(spacing: 6) {
        if counts.working > 0 {
          Self.count(counts.working, symbol: "play.fill", tint: .green)
        }
        if counts.sleeping > 0 {
          Self.count(counts.sleeping, symbol: "moon.fill", tint: .secondary)
        }
        if counts.working == 0, counts.sleeping == 0 {
          Image(systemName: "list.bullet")
        }
      }
      .fixedSize()
    }
    .help(Self.summary(counts))
    .accessibilityLabel("All Sessions")
    .accessibilityValue(Self.summary(counts))
    .accessibilityIdentifier("window.fleet")
    .popover(isPresented: $isShowingList, arrowEdge: .bottom) {
      FleetList(fleet: fleet) { entry in
        isShowingList = false
        fleet.show(entry)
      }
    }
    .onAppear { fleet.start() }
  }

  private static func count(_ value: Int, symbol: String, tint: Color) -> some View {
    HStack(spacing: 2) {
      Image(systemName: symbol)
        .font(.system(size: 8))
        .foregroundStyle(tint)
      Text(value, format: .number)
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
    }
  }

  /// "2 need you, 3 working, 5 sleeping", the counts that are not zero; what the help and
  /// VoiceOver say.
  static func summary(_ counts: Fleet.Counts) -> String {
    var parts: [String] = []
    if counts.needsYou > 0 {
      parts.append(
        counts.needsYou == 1
          ? String(localized: "1 needs you")
          : String(localized: "\(counts.needsYou) need you"))
    }
    if counts.working > 0 { parts.append(String(localized: "\(counts.working) working")) }
    if counts.sleeping > 0 { parts.append(String(localized: "\(counts.sleeping) sleeping")) }
    guard !parts.isEmpty else { return String(localized: "No agent is running") }
    return parts.joined(separator: ", ")
  }
}

/// Every live session, grouped by what it wants: a click shows it.
struct FleetList: View {
  /// Read here, not by the button, so a change in the list redraws the popover alone.
  let fleet: Fleet
  let show: (Fleet.Entry) -> Void

  private var entries: [Fleet.Entry] { fleet.entries }

  /// The list's height unscrolled: a popover gives a scroll view no height of its own.
  static func height(of entries: [Fleet.Entry]) -> CGFloat {
    let groups = Set(entries.map(\.bucket)).count
    return CGFloat(entries.count) * 38 + CGFloat(groups) * 28 + 16
  }

  var body: some View {
    Group {
      if entries.isEmpty {
        Text("No agent is running")
          .foregroundStyle(.secondary)
          .padding(20)
      } else {
        ScrollView {
          FleetSections(entries: entries, show: show)
            .padding(8)
        }
        .frame(height: min(Self.height(of: entries), 420))
      }
    }
    .frame(width: 360)
    .accessibilityIdentifier("window.fleet.popover")
  }
}

/// Live sessions under what they want, the most first: the toolbar's popover and Home's
/// sidebar.
struct FleetSections: View {
  let entries: [Fleet.Entry]
  let show: (Fleet.Entry) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Fleet.Bucket.allCases, id: \.self) { bucket in
        let rows = entries.filter { $0.bucket == bucket }
        if !rows.isEmpty {
          VStack(alignment: .leading, spacing: 2) {
            Text("\(bucket.title) · \(rows.count)")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 8)
            ForEach(rows) { entry in
              FleetRow(entry: entry) { show(entry) }
            }
          }
        }
      }
    }
  }
}

private struct FleetRow: View {
  let entry: Fleet.Entry
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    let row = entry.row
    Button(action: action) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Circle()
          .fill(tint)
          .frame(width: 7, height: 7)
        VStack(alignment: .leading, spacing: 1) {
          Text(row.title ?? String(localized: "Untitled session"))
            .lineLimit(1)
          Text(subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 4)
        if let date = row.lastActivity {
          Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .contentShape(Rectangle())
      .background(
        RoundedRectangle(cornerRadius: 5).fill(isHovered ? Color.primary.opacity(0.08) : .clear))
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(row.waitingFor ?? stateLabel)
    .accessibilityIdentifier("window.fleet.row.\(row.id)")
  }

  private var tint: Color {
    if let state = entry.state { return state.tint }
    return switch entry.bucket {
    case .needsYou: .blue
    case .working: .green
    case .sleeping: .secondary
    }
  }

  private var stateLabel: String { entry.state?.label ?? entry.bucket.title }

  /// The project's folder name, where it runs when not in a window here, and its state.
  private var subtitle: String {
    let row = entry.row
    var parts = [URL(filePath: row.folder).lastPathComponent]
    if let runner = row.runner { parts.append(runner) }
    switch row.place {
    case .background: parts.append(String(localized: "in the background"))
    case .elsewhere: if let holder = row.heldBy { parts.append(holder) }
    case .window: break
    }
    parts.append(row.waitingFor ?? stateLabel)
    return parts.joined(separator: " · ")
  }
}
