import Foundation
import RenderKitScroll
import SwiftUI

/// Whether this launch is a screenshot capture, asked from anywhere.
///
/// The half of screenshot mode that compiles into every build, because the guards that read
/// it live in shipping files. What it answers is decided in `DemoSeed`, which is `#if DEBUG`
/// in its entirety: in a Release build this is the constant `false`, every guard folds away,
/// and no shipped binary can be talked into anything by a launch argument (see
/// `LicenseStore`).
nonisolated enum ScreenshotMode {
  static let isEnabled: Bool = {
    #if DEBUG
      DemoSeed.isEnabled
    #else
      false
    #endif
  }()

  /// The capture's Changes stage: the sidebar's Changes section starts open.
  static let opensChanges: Bool = {
    #if DEBUG
      DemoSeed.isEnabled && DemoSeed.stage == .changes
    #else
      false
    #endif
  }()
}

extension ScreenshotMode {
  /// The clock the account picker's countdowns read in a capture: the fixture's launch,
  /// which every reset time is an offset from. `TimelineView(.everyMinute)` hands out the
  /// minute's start, so the time left would otherwise move with the second the capture
  /// landed on. Nil on any other launch.
  static let fixedNow: Date? = {
    #if DEBUG
      DemoSeed.isEnabled ? DemoSeed.launch : nil
    #else
      nil
    #endif
  }()
}

#if DEBUG
  extension ScreenshotMode {
    /// Posted by the accounts stage to open the toolbar's account picker.
    static let showAccounts = Notification.Name("DrakarScreenshotShowAccounts")
  }
#endif

/// Opens the account picker when the accounts stage asks; nothing on any other launch.
struct ScreenshotAccountsTrigger: ViewModifier {
  @Binding var isShown: Bool

  func body(content: Content) -> some View {
    #if DEBUG
      if DemoSeed.isEnabled {
        content.onReceive(NotificationCenter.default.publisher(for: ScreenshotMode.showAccounts)) {
          _ in isShown = true
        }
      } else {
        content
      }
    #else
      content
    #endif
  }
}

/// Whether this launch is a driven copy (`DrivenHome`), asked from anywhere. The constant
/// `false` in a Release build, as `ScreenshotMode` is.
nonisolated enum DrivenMode {
  static let isEnabled: Bool = {
    #if DEBUG
      DrivenHome.isEnabled
    #else
      false
    #endif
  }()
}

/// Whether this process must keep off everything that is the person's: the session host and
/// its live sessions, the runner, iCloud settings, the MCP server's port, the update check,
/// the `drakar` command link, the editor bridge and keep-awake.
///
/// Three kinds of launch: a hosted test run, which runs under the app's own bundle id, and a
/// screenshot capture or a driven copy, each a second Drakar beside the person's own. Every
/// guard asks this one question, so both take exactly the path the hosted tests already take.
nonisolated enum AppEnvironment {
  static let isHostingTests =
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

  /// A second Drakar running beside the person's, in a home of its own: a capture or a
  /// driven copy. It reaches no session host, reads no login shell, posts no notification.
  static let isSecondCopy = ScreenshotMode.isEnabled || DrivenMode.isEnabled

  static let isIsolated = isHostingTests || isSecondCopy
}

/// A capture's window: pinned to one size on the display asked for, its controls drawn as
/// in a key window. Nothing on any other launch.
struct ScreenshotStaging: ViewModifier {
  func body(content: Content) -> some View {
    #if DEBUG
      if DemoSeed.isEnabled {
        content
          .environment(\.controlActiveState, .key)
          .background(WindowReader { DemoSeed.pin($0) })
      } else {
        content
      }
    #else
      content
    #endif
  }
}

extension View {
  /// `onHover`, except in a screenshot capture, which never moves the pointer: the person's
  /// own, resting wherever they left it over the window, would put a row's or a message's
  /// hover controls in the picture on one run and not the next. Every hover in the app goes
  /// through here.
  func hoverTracked(perform action: @escaping (Bool) -> Void) -> some View {
    onHover { if !ScreenshotMode.isEnabled { action($0) } }
  }

  /// `hoverTracked` for what a transcript row holds, cheap in a row the canvas hosts too.
  func rowHoverTracked(perform action: @escaping (Bool) -> Void) -> some View {
    onRowHover { if !ScreenshotMode.isEnabled { action($0) } }
  }

  /// `onContinuousHover`, held off in a capture for `hoverTracked`'s reason.
  func continuousHoverTracked(perform action: @escaping (HoverPhase) -> Void) -> some View {
    onContinuousHover { if !ScreenshotMode.isEnabled { action($0) } }
  }
}
