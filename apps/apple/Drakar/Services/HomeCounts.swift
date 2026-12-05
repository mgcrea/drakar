import DrakarKit
import Foundation
import Observation

/// What home lists beside each project, and the folders it suggests, worked out once per
/// change of the transcript folders, the live sessions or the project list, for every
/// window's home at once. Worked out in a body, they walked every transcript folder several
/// times a redraw, and the folders change every couple of seconds while agents write.
/// Followed only while a home is on screen.
@MainActor
@Observable
final class HomeCounts {
  static let shared = HomeCounts()

  private(set) var stats: [String: ProjectStats] = [:]
  private(set) var suggestions: [FolderSuggestion] = []
  /// Tracked projects whose folder is gone, checked once per change rather than per row.
  private(set) var missing: Set<String> = []
  /// Whether a count has read the transcript folders: home sorts again when it first has.
  private(set) var hasFolders = false

  @ObservationIgnored private var shown = 0
  @ObservationIgnored private var generation = 0

  /// A home came on screen: counted now, and again on each change while one is.
  func show() {
    shown += 1
    if shown == 1 { follow() }
  }

  func hide() {
    shown = max(0, shown - 1)
    if shown == 0 { generation += 1 }
  }

  /// Counts again now: the app came forward, and a folder may have gone meanwhile.
  func refresh() {
    guard shown > 0 else { return }
    recount()
  }

  /// Counts, and again after the next change to what it read. A change while no home is
  /// shown ends the following; `generation` drops a stale one after hide and show.
  private func follow() {
    let current = generation
    let (folders, live, tracked) = withObservationTracking {
      let monitor = SessionMonitor.shared
      return (monitor.folders, monitor.liveSessions, ProjectList.shared.tracked)
    } onChange: {
      Task { @MainActor in
        let counts = HomeCounts.shared
        guard counts.generation == current, counts.shown > 0 else { return }
        counts.follow()
      }
    }
    recount(folders: folders, live: live, tracked: tracked)
  }

  private func recount() {
    let monitor = SessionMonitor.shared
    recount(
      folders: monitor.folders, live: monitor.liveSessions, tracked: ProjectList.shared.tracked)
  }

  private func recount(folders: [TranscriptFolder], live: [LiveSession], tracked: TrackedProjects) {
    let paths = tracked.paths
    let stats = ProjectStats.compute(
      projects: paths, folders: folders, live: live,
      checkout: SessionMonitor.shared.checkout(of:))
    let suggestions = FolderSuggestions.compute(
      folders: folders, tracked: paths, hidden: tracked.hidden, now: .now)
    let missing = Set(paths.filter { !FileManager.default.fileExists(atPath: $0) })
    // Unchanged values are not assigned, so the rows reading them are not drawn again.
    if stats != self.stats { self.stats = stats }
    if suggestions != self.suggestions { self.suggestions = suggestions }
    if missing != self.missing { self.missing = missing }
    if !folders.isEmpty, !hasFolders { hasFolders = true }
  }
}
