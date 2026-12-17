import Foundation
import Observation

/// What Next Session Needing You shows for one window, in its toolbar and the Session menu:
/// whether there is a next session to go to, and how many besides the shown one want the
/// person, in any project window. With no project, Home's: every window's sessions.
///
/// Read here rather than in the views' bodies: `Project.attentionInAnyProject` reads every
/// row of every window, the transcripts and registries of the sessions listed elsewhere
/// among them, so a view asking it was drawn again, and walked every project again, on each
/// line any agent wrote, in every window. Here the walk runs once per burst of changes, at
/// most every `delay`, and the views redraw only when what they show changes. Going to the
/// next session asks the project again, so a click never acts on a stale answer.
@Observable
final class AnyProjectAttention {
  /// Whether `Project.attentionInAnyProject` has a next session.
  private(set) var hasNext = false
  /// `Project.attentionInAnyProject`'s count.
  private(set) var waiting = 0

  /// Home's, which has no project; a window's whose `project` is gone stops reading.
  @ObservationIgnored private let isHome: Bool
  @ObservationIgnored private weak var project: Project?
  @ObservationIgnored private var pending: Task<Void, Never>?
  /// How long a change waits for the others of its burst before the walk runs again.
  @ObservationIgnored private let delay: Duration

  init(project: Project?, delay: Duration = .milliseconds(250)) {
    isHome = project == nil
    self.project = project
    self.delay = delay
    follow()
  }

  /// The session to go to, asked again at the click.
  func next() -> Project.Destination? {
    guard isHome || project != nil else { return nil }
    return Project.attentionInAnyProject(from: project).next
  }

  /// Reads the answer now and arms a read after the next change to anything it read.
  private func follow() {
    guard isHome || project != nil else { return }
    let (hasNext, waiting) = withObservationTracking {
      let answer = Project.attentionInAnyProject(from: project)
      return (answer.next != nil, answer.waiting)
    } onChange: { [weak self] in
      Task { @MainActor in self?.schedule() }
    }
    if hasNext != self.hasNext { self.hasNext = hasNext }
    if waiting != self.waiting { self.waiting = waiting }
  }

  /// One read for every change until it runs.
  private func schedule() {
    guard pending == nil else { return }
    pending = Task { [weak self, delay] in
      try? await Task.sleep(for: delay)
      guard let self else { return }
      pending = nil
      follow()
    }
  }
}
