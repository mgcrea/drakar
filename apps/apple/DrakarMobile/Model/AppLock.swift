import LocalAuthentication
import Observation
import SwiftUI
import UIKit

/// Face ID (or the passcode) before the app shows anything, when the person turns it on
/// (spec §6.1, §8): at launch, and when the app comes back after `grace` in the background.
/// While the app is not in front, or locked, a cover hides it in a window of its own above
/// every sheet and alert, so the switcher's snapshot shows nothing and nothing presented can
/// be used under the lock. The connection keeps running under the cover.
@MainActor @Observable final class AppLock {
  static let enabledKey = "drakar.mobile.appLock"
  static let grace = Duration.seconds(5 * 60)

  private(set) var isLocked: Bool
  /// The app is not in front: covered, unlocked or not.
  private(set) var isCovered = false
  private(set) var failure: String?
  private(set) var isAuthenticating = false
  var isEnabled: Bool {
    didSet {
      defaults.set(isEnabled, forKey: Self.enabledKey)
      if !isEnabled { isLocked = false }
      updateWindow()
    }
  }

  /// On a clock the person cannot set back, which counts on while the phone sleeps.
  @ObservationIgnored private var backgroundedAt: ContinuousClock.Instant?
  /// Asked once at launch, then only on a return from the background: the system's own
  /// prompt makes the scene inactive and active again, which must not ask again.
  @ObservationIgnored private var asksOnActive: Bool
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var window: UIWindow?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let enabled = defaults.bool(forKey: Self.enabledKey)
    isEnabled = enabled
    isLocked = enabled
    asksOnActive = enabled
  }

  func phaseChanged(to phase: ScenePhase) {
    switch phase {
    case .active:
      isCovered = false
      if let backgroundedAt, isEnabled {
        if backgroundedAt.duration(to: .now) >= Self.grace { isLocked = true }
        asksOnActive = isLocked
      }
      backgroundedAt = nil
      if isLocked, asksOnActive {
        asksOnActive = false
        Task { await unlock() }
      }
    case .inactive:
      // The system's Face ID prompt passes through here; a lock already shows the cover.
      if isEnabled, !isAuthenticating { isCovered = true }
    case .background:
      if isEnabled { isCovered = true }
      if backgroundedAt == nil { backgroundedAt = .now }
    @unknown default:
      break
    }
    updateWindow()
  }

  func unlock() async {
    guard !isAuthenticating else { return }
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
      // No passcode set: nothing to ask with, so nothing to lock with.
      isLocked = false
      updateWindow()
      return
    }
    isAuthenticating = true
    defer {
      isAuthenticating = false
      updateWindow()
    }
    do {
      try await context.evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: String(localized: "Unlock Drakar"))
      isLocked = false
      failure = nil
    } catch {
      // Cancelled or failed: the cover's Unlock button asks again, nothing else does.
      failure = error.localizedDescription
    }
  }

  /// The cover's window, above the app's sheets and alerts, shown while locked or covered.
  private func updateWindow() {
    let shows = isLocked || isCovered
    if shows, window == nil,
      let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
    {
      let window = UIWindow(windowScene: scene)
      window.windowLevel = .alert + 1
      let host = UIHostingController(rootView: LockCover().environment(self))
      host.view.backgroundColor = .clear
      window.rootViewController = host
      self.window = window
    }
    // Its own window, which the app's root does not speak for; set each time, since Settings
    // may have changed while it was hidden.
    window?.overrideUserInterfaceStyle = Appearance.stored.style
    window?.isHidden = !shows
  }
}

/// What covers the app while it is locked or away.
struct LockCover: View {
  @Environment(AppLock.self) private var lock

  var body: some View {
    ZStack {
      Rectangle().fill(Color.ground)
      VStack(spacing: 16) {
        Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
        Text("Drakar").font(.title2.bold())
        if lock.isLocked, !lock.isCovered, !lock.isAuthenticating {
          Button("Unlock") { Task { await lock.unlock() } }
            .buttonStyle(.borderedProminent)
          if let failure = lock.failure {
            Text(failure).font(.footnote).foregroundStyle(.secondary)
          }
        }
      }
    }
    .ignoresSafeArea()
  }
}
