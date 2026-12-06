import DrakarRemote
import Foundation
import UserNotifications

/// Opens what the Mac sealed for this phone (spec §7): the relay and APNs carried a
/// placeholder and ciphertext; the real text, the buttons and the badge are put in here,
/// from the pairing the app keeps in the shared Keychain group. Anything it cannot open, or
/// too old, stays the placeholder with Open only. Nothing here logs what an alert says.
final class NotificationService: UNNotificationServiceExtension {
  /// The system may call `serviceExtensionTimeWillExpire` on another thread while
  /// `didReceive` still reads the Keychain: the handler is taken under this lock, once.
  private let lock = NSLock()
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var placeholder: UNNotificationContent?

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    lock.withLock {
      self.contentHandler = contentHandler
      placeholder = Self.placeholder(of: request.content)
    }
    let content = Self.placeholder(of: request.content)
    guard
      let opened = PushContent.make(
        payload: request.content.userInfo, pairing: PairingStore.load())
    else {
      return deliver(content)
    }
    content.title = opened.title
    content.body = opened.body
    content.categoryIdentifier = opened.category.rawValue
    content.threadIdentifier = opened.thread
    content.badge = NSNumber(value: opened.badge)
    content.userInfo = opened.userInfo
    deliver(content)
  }

  /// Out of time: the placeholder goes, never nothing.
  override func serviceExtensionTimeWillExpire() {
    if let placeholder = lock.withLock({ placeholder }) { deliver(placeholder) }
  }

  private func deliver(_ content: UNNotificationContent) {
    let handler = lock.withLock {
      defer { contentHandler = nil }
      return contentHandler
    }
    handler?(content)
  }

  /// What APNs brought, with Open only and without the ciphertext.
  private static func placeholder(of content: UNNotificationContent) -> UNMutableNotificationContent
  {
    let placeholder =
      (content.mutableCopy() as? UNMutableNotificationContent)
      ?? UNMutableNotificationContent()
    placeholder.categoryIdentifier = PushAlert.Category.other.rawValue
    placeholder.userInfo = [:]
    return placeholder
  }
}
