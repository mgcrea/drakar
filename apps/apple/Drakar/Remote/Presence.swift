import AppKit
import CoreGraphics
import Foundation

/// Whether the person is at this Mac (phase 3 plan, Decisions): away once no key or mouse
/// input came for the delay, or while the screen is locked.
@MainActor protocol Presence: AnyObject {
  func isAway(after delay: TimeInterval) -> Bool
  /// One element each time the screen locks or unlocks.
  func changes() -> AsyncStream<Void>
}

/// The Mac's own: idle time from the event system, the lock from the distributed
/// notifications the login window posts.
@MainActor final class SystemPresence: Presence {
  private(set) var isLocked = false
  private var observers: [NSObjectProtocol] = []
  private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

  init() {
    let center = DistributedNotificationCenter.default()
    for (name, locked) in [
      ("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false),
    ] {
      observers.append(
        center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) {
          [weak self] _ in
          MainActor.assumeIsolated { self?.set(locked: locked) }
        })
    }
  }

  isolated deinit {
    for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
  }

  private func set(locked: Bool) {
    isLocked = locked
    for listener in listeners.values { listener.yield() }
  }

  /// Seconds since the last input of any kind (`kCGAnyInputEventType`).
  static var idleSeconds: TimeInterval {
    CGEventSource.secondsSinceLastEventType(
      .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
  }

  func isAway(after delay: TimeInterval) -> Bool {
    isLocked || Self.idleSeconds >= delay
  }

  func changes() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let id = UUID()
    listeners[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in self?.listeners[id] = nil }
    }
    return stream
  }
}
