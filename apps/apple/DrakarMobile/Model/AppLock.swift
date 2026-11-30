import LocalAuthentication
import Observation
import SwiftUI

/// Face ID (or the passcode) before the app shows anything, when the person turns it on
/// (spec §6.1, §8): at launch, and when the app comes back after `grace` away. Away, a cover
/// hides the app, so the app switcher's snapshot shows nothing either. The connection keeps
/// running under the cover.
@MainActor @Observable final class AppLock {
  static let enabledKey = "drakar.mobile.appLock"
  static let grace: TimeInterval = 5 * 60

  private(set) var isLocked: Bool
  /// The app is not in front: covered, unlocked or not.
  private(set) var isCovered = false
  private(set) var failure: String?
  @ObservationIgnored private var leftAt: Date?
  @ObservationIgnored private let defaults: UserDefaults

  var isEnabled: Bool {
    didSet {
      defaults.set(isEnabled, forKey: Self.enabledKey)
      if !isEnabled { isLocked = false }
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isEnabled = defaults.bool(forKey: Self.enabledKey)
    isLocked = defaults.bool(forKey: Self.enabledKey)
  }

  func phaseChanged(to phase: ScenePhase) {
    switch phase {
    case .active:
      isCovered = false
      if let leftAt, isEnabled, Date().timeIntervalSince(leftAt) >= Self.grace { isLocked = true }
      leftAt = nil
      if isLocked { Task { await unlock() } }
    case .inactive, .background:
      if isEnabled { isCovered = true }
      if leftAt == nil, phase == .background { leftAt = .now }
    @unknown default:
      break
    }
  }

  func unlock() async {
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
      // No passcode set: nothing to ask with, so nothing to lock with.
      isLocked = false
      return
    }
    do {
      try await context.evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: String(localized: "Unlock Drakar"))
      isLocked = false
      failure = nil
    } catch {
      failure = error.localizedDescription
    }
  }
}

/// What covers the app while it is locked or away.
struct LockCover: View {
  @Environment(AppLock.self) private var lock

  var body: some View {
    ZStack {
      Rectangle().fill(.background)
      VStack(spacing: 16) {
        Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
        Text("Drakar").font(.title2.bold())
        if lock.isLocked, !lock.isCovered {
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
