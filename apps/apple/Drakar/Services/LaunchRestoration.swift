import AppKit
import Foundation

/// What macOS restores at a launch, and when it is done: after a restart or a crash it brings
/// the windows back itself, and Drakar's own reopening (`ReopenedWindows`, `HeldWindows`)
/// must neither run beside it nor before its windows say what they show.
///
/// A window's route says neither: the first one asked for its route while macOS was still
/// restoring had none yet, so Drakar took the launch for one with nothing restored and opened
/// the saved windows over the restored ones, three projects twice (2026-12-28, after a
/// restart). What tells is whether project windows exist once AppKit says restoring is over,
/// which it does before SwiftUI makes a launch's own first window. Measured in a small app:
/// the first window's route came up to 0.1 s after that notification, the last of them.
final class LaunchRestoration {
  static let shared = LaunchRestoration()

  /// The Drakar windows macOS restored, once it is done; nil until then.
  private(set) var restored: Int?
  /// The windows that have a route.
  private var routed: Set<UUID> = []
  /// Waited for once: a window opened later waits for nothing.
  private var isSettled = false
  private let finishLimit: Duration
  private let routeLimit: Duration
  private static let pollInterval = Duration.milliseconds(20)

  /// `finishLimit`: how long to wait for AppKit, which posts at every launch unless a window's
  /// restoration never completes. `routeLimit`: how long for the restored windows' routes,
  /// which one restored on Home without any never gets.
  init(finishLimit: Duration = .seconds(10), routeLimit: Duration = .seconds(2)) {
    self.finishLimit = finishLimit
    self.routeLimit = routeLimit
  }

  /// Called as the app is made: with nothing to restore, AppKit posts before it has finished
  /// launching.
  func watch() {
    NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishRestoringWindowsNotification, object: nil, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.finish(restoring: Self.drakarWindows) }
    }
  }

  func finish(restoring windows: Int) {
    if restored == nil { restored = windows }
  }

  /// The window `id` has its route.
  func gotRoute(_ id: UUID) {
    routed.insert(id)
  }

  /// How many Drakar windows macOS restored, once it is done; nil when the window asking went
  /// away first, which says nothing of the launch.
  func finished() async -> Int? {
    await wait(finishLimit) { self.restored != nil }
    // AppKit never said. The windows there now may be the launch's own, so none counts as
    // restored: the saved ones reopen, and one that is a restored one's double closes itself.
    if restored == nil, !Task.isCancelled { finish(restoring: 0) }
    return restored
  }

  /// Once the windows macOS restored have their routes, and so are the projects open.
  func settled() async {
    guard let count = await finished() else { return }
    await wait(routeLimit) { self.isSettled || self.routed.count >= count }
    if !Task.isCancelled { isSettled = true }
  }

  private func wait(_ limit: Duration, until isMet: () -> Bool) async {
    let deadline = ContinuousClock.now + limit
    while !isMet(), ContinuousClock.now < deadline, !Task.isCancelled {
      try? await Task.sleep(for: Self.pollInterval)
    }
  }

  /// The project and Home windows there are, never Settings, which macOS restores too: SwiftUI
  /// names a window after its scene and the value it presents.
  private static var drakarWindows: Int {
    NSApp.windows.count { isDrakarWindow($0.identifier?.rawValue) }
  }

  static func isDrakarWindow(_ identifier: String?) -> Bool {
    identifier?.contains("\(WindowRoute.self)") == true
  }
}
