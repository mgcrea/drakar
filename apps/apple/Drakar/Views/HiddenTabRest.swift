import AppKit
import SwiftUI

/// Says when a view's window has been a tab nobody sees for a while, and when it is the one
/// shown again, for a view that takes its SwiftUI content out of the window meanwhile.
///
/// Project windows are tabs of one group, and SwiftUI updates and lays out a hidden one as it
/// does the one shown; so does a view with `isHidden`. A hosting view out of the window does
/// neither, and keeps its state and scroll positions (`docs/performance.md`). It is put back
/// in the turn its tab is selected, before that is drawn, caught up on what it missed.
///
/// Tabs only. A window covered by another app's is told it is in sight once some of it already
/// is, too late to put anything back unseen.
@MainActor
final class HiddenTabRest: NSObject {
  /// How long a tab is hidden before it rests: going back and forth between two costs nothing.
  /// Changed by tests alone.
  static var delay = Duration.seconds(2)

  private let mayRest: () -> Bool
  private let rest: () -> Void
  private let wake: () -> Void
  private weak var window: NSWindow?
  private weak var group: NSWindowTabGroup?
  private var membership: NSKeyValueObservation?
  private var observations: [NSKeyValueObservation] = []
  private var pending: Task<Void, Never>?
  private(set) var isResting = false

  /// `mayRest` is asked again every `delay` until it says yes.
  init(
    mayRest: @escaping () -> Bool, rest: @escaping () -> Void, wake: @escaping () -> Void
  ) {
    self.mayRest = mayRest
    self.rest = rest
    self.wake = wake
  }

  /// The window the view is in now; nil when it is in none, or gone.
  func follow(_ window: NSWindow?) {
    guard window !== self.window || window == nil else { return }
    stop()
    self.window = window
    guard let window else { return }
    // A window in no group has none to be told by when it joins one: a tab opened behind
    // another, as those of the last quit are, is never on screen either. AppKit tells of
    // `tabGroup` at each join and leave (macOS 27.2, `HiddenTabRestTests`), though only the
    // group's own properties are documented so.
    membership = window.observe(\.tabGroup) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.look() }
    }
    // Heard by selector, which ends with this object.
    NotificationCenter.default.addObserver(
      self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification,
      object: window)
    look()
  }

  private func stop() {
    pending?.cancel()
    pending = nil
    membership = nil
    observations = []
    group = nil
    NotificationCenter.default.removeObserver(self)
  }

  /// Whether `window` is a tab behind another. The tab overview shows every tab.
  static func isHiddenTab(_ window: NSWindow) -> Bool {
    guard let group = window.tabGroup, group.windows.count > 1, !group.isOverviewVisible,
      let shown = group.selectedWindow
    else { return false }
    return shown !== window
  }

  @objc private func look() {
    guard let window else { return }
    if window.tabGroup !== group { observe(window.tabGroup) }
    guard Self.isHiddenTab(window) else {
      pending?.cancel()
      pending = nil
      guard isResting else { return }
      isResting = false
      wake()
      return
    }
    guard !isResting, pending == nil else { return }
    pending = Task { [weak self] in
      repeat {
        try? await Task.sleep(for: Self.delay)
        guard !Task.isCancelled, let self, let window = self.window else { return }
        // What is presented on it hangs from its views: later.
        if window.attachedSheet == nil, self.mayRest() {
          self.pending = nil
          guard Self.isHiddenTab(window) else { return }
          self.isResting = true
          self.rest()
          return
        }
      } while true
    }
  }

  private func wakeForOverview() {
    pending?.cancel()
    pending = nil
    guard isResting else { return }
    isResting = false
    wake()
    window?.displayIfNeeded()
    CATransaction.flush()
  }

  private func observe(_ group: NSWindowTabGroup?) {
    self.group = group
    guard let group else {
      observations = []
      return
    }
    // All three are documented as observable. A tab taken out of the group, or closed,
    // changes `windows`.
    observations = [
      group.observe(\.selectedWindow) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.look() }
      },
      // Told before it changes too: the overview's pictures of the tabs are taken by the time
      // it says it is visible, blank where a pane was out.
      group.observe(\.isOverviewVisible, options: [.prior]) { [weak self] group, change in
        let opens = change.isPrior && !group.isOverviewVisible
        MainActor.assumeIsolated { opens ? self?.wakeForOverview() : self?.look() }
      },
      group.observe(\.windows) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.look() }
      },
    ]
  }
}

/// `content` in a hosting view of its own, taken out of the window while the window is a tab
/// nobody sees (`HiddenTabRest`).
///
/// What a view tells its window stays outside: a toolbar, a scene's focused values and its
/// `@SceneStorage` do not cross a hosting view. So does work that must go on in a hidden tab,
/// since `.task` ends as the content leaves the window and starts again as it returns.
///
/// While something in it has the keys, the pane stays in the window.
///
/// Not for the session's pane. `.onAppear` runs again too, and there a plan, a question and
/// the composer take the keys as they appear: back from another tab, a digit meant for a
/// field would have approved the plan. What costs there, the transcript, already draws
/// nothing out of sight (`AgentSession.setComposerOnScreen`).
struct RestingPane<Content: View>: NSViewRepresentable {
  @ViewBuilder let content: Content

  func makeNSView(context: Context) -> RestingView {
    let host = NSHostingView(rootView: RestingRoot(content: content))
    // Sized by the pane, never sizing it.
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    return RestingView(host: host)
  }

  func updateNSView(_ view: RestingView, context: Context) {
    (view.host as? NSHostingView<RestingRoot<Content>>)?.rootView = RestingRoot(content: content)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: RestingView, context: Context)
    -> CGSize?
  { proposal.replacingUnspecifiedDimensions() }
}

/// A pane's content, themed as the window's root is.
private struct RestingRoot<Content: View>: View {
  let content: Content
  var body: some View { content.themed() }
}

/// `RestingPane`'s view: its hosting view is its only subview, while it does not rest.
final class RestingView: NSView {
  let host: NSView
  private(set) lazy var tabRest = HiddenTabRest(
    // SwiftUI drops the view that has the keys as it leaves, and would not have them back.
    mayRest: { [weak self] in self?.hasKeys == false },
    rest: { [weak self] in self?.host.removeFromSuperview() },
    wake: { [weak self] in self?.wake() })

  init(host: NSView) {
    self.host = host
    super.init(frame: .zero)
    addSubview(host)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    tabRest.follow(window)
  }

  private var hasKeys: Bool {
    (window?.firstResponder as? NSView)?.isDescendant(of: host) ?? false
  }

  private func wake() {
    guard host.superview !== self else { return }
    host.frame = bounds
    addSubview(host)
    layoutSubtreeIfNeeded()
  }
}
