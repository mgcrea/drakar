import DrakarRemote
import UIKit
import UserNotifications

/// What the phone does with a notification (spec §7): shows nothing in the foreground, where
/// the Inbox already moved; opens its session on a tap; and answers Allow, Deny and Reply
/// from where the person is, the app woken in the background for it. A refusal, or no
/// answer in time, comes back as a notification in the same thread. Nothing here logs what a
/// notification says or what was replied.
@MainActor final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate {
  /// The time an answer has, all of it: inside the ~30 s the system gives a background app.
  static let window = Duration.seconds(25)

  private let model: AppModel

  init(model: AppModel) {
    self.model = model
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    []
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    let content = response.notification.request.content
    switch response.actionIdentifier {
    case UNNotificationDefaultActionIdentifier:
      model.open(sessionID: content.userInfo[PushContent.Key.session] as? String)
    case UNNotificationDismissActionIdentifier:
      break
    default:
      guard
        let body = PushAnswer.request(
          action: response.actionIdentifier, userInfo: content.userInfo,
          text: (response as? UNTextInputNotificationResponse)?.userText)
      else { return }
      await answer(body, title: content.title, thread: content.threadIdentifier)
    }
  }

  /// One answer's background time, given back once, by whichever of the answer and the
  /// system's deadline comes first.
  private final class Attempt {
    var task = UIBackgroundTaskIdentifier.invalid
    var done = false
  }

  /// Sends `body` within the window. Returns only once whatever the person must be told is
  /// posted: the system may suspend the app as soon as it does.
  private func answer(_ body: RequestBody, title: String, thread: String) async {
    let attempt = Attempt()
    let application = UIApplication.shared
    attempt.task = application.beginBackgroundTask(withName: "Answer from a notification") {
      MainActor.assumeIsolated {
        guard !attempt.done else { return }
        attempt.done = true
        UNUserNotificationCenter.current().add(
          Self.notice(
            String(localized: "Not sent: open Drakar to answer."), title: title, thread: thread))
        application.endBackgroundTask(attempt.task)
      }
    }
    let refusal = await model.answer(body, by: .now + Self.window)
    guard !attempt.done else { return }
    attempt.done = true
    if let refusal {
      try? await UNUserNotificationCenter.current().add(
        Self.notice(refusal, title: title, thread: thread))
    }
    application.endBackgroundTask(attempt.task)
  }

  /// What the phone tells about an answer that did not go, in its notification's thread.
  private static func notice(_ sentence: String, title: String, thread: String)
    -> UNNotificationRequest
  {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = sentence
    content.threadIdentifier = thread
    content.categoryIdentifier = PushAlert.Category.other.rawValue
    // Its session, for a tap to open; no kind, so the Inbox moving never removes it.
    if !thread.isEmpty { content.userInfo = [PushContent.Key.session: thread] }
    return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
  }
}
