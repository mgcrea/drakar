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
///
/// Every window's answer, and Home's, comes from one shared walk (`AttentionWalk`): each project's
/// rows and the window order are read once per burst for all of them, not once per window,
/// which made a burst cost windows × projects walks under as many observation trackings.
@Observable
final class AnyProjectAttention {
  /// Whether `Project.attentionInAnyProject` has a next session.
  private(set) var hasNext = false
  /// `Project.attentionInAnyProject`'s count.
  private(set) var waiting = 0
  /// `waiting` by the group its projects are in, for the toolbar's group menu.
  private(set) var waitingByGroup: [GroupSlot: Int] = [:]

  /// Home's, which has no project; a window's whose `project` is gone stops reading.
  @ObservationIgnored fileprivate let isHome: Bool
  @ObservationIgnored fileprivate weak var project: Project?
  /// How long a change waits for the others of its burst before the walk runs again.
  @ObservationIgnored fileprivate let delay: Duration

  init(project: Project?, delay: Duration = .milliseconds(250)) {
    isHome = project == nil
    self.project = project
    self.delay = delay
    AttentionWalk.shared.add(self)
  }

  /// Whether it still reads: Home's always, a window's while its project lives.
  fileprivate var isLive: Bool { isHome || project != nil }

  /// The session to go to, asked again at the click.
  func next() -> Project.Destination? {
    guard isLive else { return nil }
    return Project.attentionInAnyProject(from: project).next
  }

  fileprivate func show(hasNext: Bool, waiting: Int, byGroup: [GroupSlot: Int]) {
    if hasNext != self.hasNext { self.hasNext = hasNext }
    if waiting != self.waiting { self.waiting = waiting }
    if byGroup != waitingByGroup { waitingByGroup = byGroup }
  }
}

/// The one walk every `AnyProjectAttention` reads from: under a single observation tracking,
/// the window order and each project's rows once, then each follower's answer as
/// `Project.attentionInAnyProject(from:)` gives it, and a read again after the next change
/// to anything read, once per burst, after the shortest of the followers' delays.
private final class AttentionWalk {
  static let shared = AttentionWalk()

  private struct Follower { weak var attention: AnyProjectAttention? }
  private var followers: [Follower] = []
  private var pending: Task<Void, Never>?
  /// Which tracking is current: one armed before a newer walk still fires, and is ignored.
  private var generation = 0

  /// Follows `attention` too, its answer read now.
  func add(_ attention: AnyProjectAttention) {
    // A view can create its toolbar during rendering. Only initialize that toolbar
    // synchronously, then include it in the next shared observation.
    let answer = Project.attentionInAnyProject(from: attention.project)
    attention.show(
      hasNext: answer.next != nil, waiting: answer.waiting, byGroup: answer.byGroup)
    followers.append(Follower(attention: attention))
    schedule(generation)
  }

  /// Reads every follower's answer now and arms a read after the next change.
  private func run() {
    followers.removeAll { $0.attention?.isLive != true }
    guard !followers.isEmpty else { return }
    generation += 1
    let current = generation
    let live = followers.compactMap(\.attention)
    let answers = withObservationTracking {
      Project.attentionSummaries(for: live.map(\.project))
    } onChange: { [weak self] in
      Task { @MainActor in self?.schedule(current) }
    }
    for (attention, answer) in zip(live, answers) {
      attention.show(
        hasNext: answer.hasNext, waiting: answer.waiting, byGroup: answer.byGroup)
    }
  }

  /// One read for every change until it runs.
  private func schedule(_ armed: Int) {
    guard armed == generation, pending == nil else { return }
    let delay = followers.compactMap { $0.attention?.delay }.min() ?? .milliseconds(250)
    pending = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self else { return }
      pending = nil
      run()
    }
  }
}
