import DrakarRemote
import Foundation
import Observation
import UIKit
import UserNotifications
import os

/// The phone's notifications (spec §7): asks for them once, registers with APNs at each
/// launch (the token can change), and hands the token to the connection, which tells the
/// relay. What notifies is decided on the Mac.
@MainActor @Observable final class Notifications {
  static let shared = Notifications()

  private(set) var authorization = UNAuthorizationStatus.notDetermined
  /// The APNs token in hex, once Apple gave it: in memory only.
  private(set) var token: String?
  /// Who to tell when the token arrives or changes: the connection, through the model.
  @ObservationIgnored var onToken: ((String) -> Void)?

  private static let log = Logger(subsystem: "io.mgcrea.Drakar.mobile", category: "Notifications")

  /// The buttons each kind of alert has, named as `PushAlert` names them. Every action asks
  /// to unlock the phone, Deny and Reply too: a stranger holding a locked phone must not
  /// steer a session. None opens the app; the tap does.
  static var categories: Set<UNNotificationCategory> {
    let allow = UNNotificationAction(
      identifier: PushAlert.Action.allow.rawValue, title: String(localized: "Allow"),
      options: [.authenticationRequired])
    let deny = UNNotificationAction(
      identifier: PushAlert.Action.deny.rawValue, title: String(localized: "Deny"),
      options: [.authenticationRequired, .destructive])
    let reply = UNTextInputNotificationAction(
      identifier: PushAlert.Action.reply.rawValue, title: String(localized: "Reply"),
      options: [.authenticationRequired], textInputButtonTitle: String(localized: "Send"),
      textInputPlaceholder: String(localized: "Your answer"))
    return [
      UNNotificationCategory(
        identifier: PushAlert.Category.permission.rawValue, actions: [allow, deny],
        intentIdentifiers: []),
      UNNotificationCategory(
        identifier: PushAlert.Category.reply.rawValue, actions: [reply], intentIdentifiers: []),
      UNNotificationCategory(
        identifier: PushAlert.Category.other.rawValue, actions: [], intentIdentifiers: []),
    ]
  }

  /// At launch, paired or not: the categories, and what the system says now.
  func setUp() {
    UNUserNotificationCenter.current().setNotificationCategories(Self.categories)
    Task { await refresh() }
  }

  func refresh() async {
    authorization = await UNUserNotificationCenter.current().notificationSettings()
      .authorizationStatus
  }

  /// Paired with a Mac, not the sample: asks once, then registers whenever allowed.
  func enable() async {
    await refresh()
    if authorization == .notDetermined {
      _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [
        .alert, .sound, .badge,
      ])
      await refresh()
    }
    if [.authorized, .provisional, .ephemeral].contains(authorization) {
      UIApplication.shared.registerForRemoteNotifications()
    }
  }

  func registered(_ deviceToken: Data) {
    let hex = PushRegistration.hex(deviceToken)
    guard hex != token else { return }
    token = hex
    onToken?(hex)
  }

  func failedToRegister(_ error: Error) {
    Self.log.notice("APNs registration failed: \(error.localizedDescription, privacy: .public)")
  }

  /// The Inbox as the Mac last said it: delivered notifications whose item left it go, and
  /// the badge counts what is left.
  func inboxMoved(_ attention: [WireAttention]) {
    Task {
      let center = UNUserNotificationCenter.current()
      let delivered = await center.deliveredNotifications().map {
        (id: $0.request.identifier, userInfo: $0.request.content.userInfo)
      }
      let gone = PushAnswer.gone(delivered: delivered, attention: attention)
      if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
      try? await center.setBadgeCount(attention.count)
    }
  }

  /// Unpaired: no Mac to notify this phone, so nothing for the relay to keep, and nothing
  /// delivered or counted on the badge that the phone can still open.
  func forget() {
    UIApplication.shared.unregisterForRemoteNotifications()
    token = nil
    let center = UNUserNotificationCenter.current()
    center.removeAllDeliveredNotifications()
    Task { try? await center.setBadgeCount(0) }
  }
}

/// The app delegate, for what only UIKit's delegate hears: APNs' token, and a notification's
/// action. It makes the app's one model: an action can launch the app in the background,
/// before SwiftUI builds any scene, and answers through the model's connection.
final class AppDelegate: NSObject, UIApplicationDelegate {
  let model = AppModel()
  private lazy var responder = NotificationResponder(model: model)

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    // Before launching ends, or the action that launched the app is not delivered.
    UNUserNotificationCenter.current().delegate = responder
    Notifications.shared.setUp()
    return true
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
  ) {
    Notifications.shared.registered(token)
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    Notifications.shared.failedToRegister(error)
  }
}
