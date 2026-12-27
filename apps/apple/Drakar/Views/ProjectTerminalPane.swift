import AppKit
import Carbon
import Observation
import SupportKit
import SwiftTerm
import SwiftUI

/// One shell in the terminal pane's tab strip.
@MainActor
@Observable
final class TerminalTab: Identifiable {
  let id = UUID()
  let view: LocalProcessTerminalView
  /// A command's tab is named for it ("Sign In · work"); a shell's is numbered.
  let title: String?
  /// Set once the shell has ended or failed to start.
  fileprivate(set) var status: String?

  fileprivate init(view: LocalProcessTerminalView, title: String? = nil) {
    self.view = view
    self.title = title
  }
}

/// The project window's shells, kept while the pane is hidden: one per tab, ⌘T adding one
/// and ⌘W closing it while a shell has the focus, as Terminal and VS Code do. Closing the
/// last one hides the pane.
@MainActor
@Observable
final class ProjectTerminal {
  private(set) var tabs: [TerminalTab] = []
  var selectedID: TerminalTab.ID?

  var selected: TerminalTab? {
    tabs.first { $0.id == selectedID } ?? tabs.last
  }
  /// The selected tab's shell.
  var view: LocalProcessTerminalView? { selected?.view }
  var status: String? { selected?.status }

  /// Opens a shell in a new tab after the others and shows it.
  func start(in folder: URL) {
    let view = ShellTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
    let tab = TerminalTab(view: view)
    view.onExit = { [weak tab] status in tab?.status = status }
    view.onNewTab = { [weak self] in self?.start(in: folder) }
    view.onCloseTab = { [weak self, weak tab] in
      if let self, let tab { self.close(tab) }
    }
    // SwiftTerm keeps its native renderer available when Metal initialization fails.
    try? view.setUseMetal(true)
    tabs.append(tab)
    selectedID = tab.id

    let environment = Self.terminalEnvironment(ProcessInfo.processInfo.environment)
    let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
    view.startProcess(
      executable: shell, args: ["-l", "-i"],
      environment: environment.map { "\($0.key)=\($0.value)" },
      currentDirectory: folder.path(percentEncoded: false))
  }

  /// Runs `executable` itself in a new tab and shows it, with no shell around it, so that
  /// `finished` is told its own exit status (nil when it could not start or was stopped).
  /// The tab keeps its last screen once it ends, with `exitMessage`'s line above it.
  func startCommand(
    title: String, executable: URL, arguments: [String], environment: [String: String],
    in folder: URL, exitMessage: @escaping (Int32?) -> String,
    finished: @escaping (Int32?) -> Void
  ) {
    let view = ShellTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
    let tab = TerminalTab(view: view, title: title)
    view.onExit = { [weak tab] status in tab?.status = status }
    view.exitMessage = exitMessage
    view.onFinish = finished
    view.onNewTab = { [weak self] in self?.start(in: folder) }
    view.onCloseTab = { [weak self, weak tab] in
      if let self, let tab { self.close(tab) }
    }
    try? view.setUseMetal(true)
    tabs.append(tab)
    selectedID = tab.id
    view.startProcess(
      executable: executable.path(percentEncoded: false), args: arguments,
      environment: Self.terminalEnvironment(environment).map { "\($0.key)=\($0.value)" },
      currentDirectory: folder.path(percentEncoded: false))
  }

  /// What a terminal program needs on top of `base`.
  private static func terminalEnvironment(_ base: [String: String]) -> [String: String] {
    var environment = base
    environment["TERM"] = "xterm-256color"
    environment["COLORTERM"] = "truecolor"
    environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
    return environment
  }

  /// Starts a new shell in place of the selected tab's ended one.
  func restart(in folder: URL) {
    guard let tab = selected, let index = tabs.firstIndex(where: { $0 === tab }) else {
      return start(in: folder)
    }
    start(in: folder)
    let fresh = tabs.removeLast()
    tabs[index] = fresh
    Self.end(tab)
  }

  /// Ends a tab's shell and shows its neighbour.
  func close(_ tab: TerminalTab) {
    guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
    tabs.remove(at: index)
    if selectedID == tab.id {
      selectedID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
    }
    Self.end(tab)
  }

  func stop() {
    let previous = tabs
    tabs = []
    selectedID = nil
    for tab in previous { Self.end(tab) }
  }

  /// A command still running is told it stopped before its process goes, whose end the
  /// closed tab may never report.
  private static func end(_ tab: TerminalTab) {
    (tab.view as? ShellTerminalView)?.abandon()
    tab.view.terminate()
  }

  /// ⌘T and nothing else held.
  nonisolated static func isNewTabKey(_ event: NSEvent) -> Bool {
    isCommand(event, key: "t", code: kVK_ANSI_T)
  }

  /// ⌘W and nothing else held.
  nonisolated static func isCloseTabKey(_ event: NSEvent) -> Bool {
    isCommand(event, key: "w", code: kVK_ANSI_W)
  }

  private nonisolated static func isCommand(_ event: NSEvent, key: String, code: Int) -> Bool {
    event.modifierFlags.intersection([.control, .option, .shift, .command]) == .command
      && (event.keyCode == UInt16(code) || event.charactersIgnoringModifiers == key)
  }

  /// A command's own title; else "zsh", or "zsh 2" and so on once there are several.
  func title(of tab: TerminalTab) -> String {
    if let title = tab.title { return title }
    let shell = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "zsh")
      .lastPathComponent
    guard tabs.count > 1, let index = tabs.firstIndex(where: { $0 === tab }) else {
      return shell
    }
    return "\(shell) \(index + 1)"
  }
}

struct ProjectTerminalPane: View {
  let terminal: ProjectTerminal
  let folder: URL
  let hide: () -> Void
  @Preference private var fontSize: Int
  @Preference private var scrollback: Int
  @Preference private var bell: String

  /// `store` is a test's scratch suite.
  init(
    terminal: ProjectTerminal, folder: URL, store: UserDefaults = SupportDefaults.store,
    hide: @escaping () -> Void
  ) {
    self.terminal = terminal
    self.folder = folder
    self.hide = hide
    _fontSize = Preference(
      wrappedValue: TerminalDefaults.fontSize, PreferenceKey.terminalFontSize, store: store)
    _scrollback = Preference(
      wrappedValue: TerminalDefaults.scrollback, PreferenceKey.terminalScrollback, store: store)
    _bell = Preference(
      wrappedValue: TerminalDefaults.bell, PreferenceKey.terminalBell, store: store)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        if terminal.tabs.count > 1 {
          tabStrip
        } else {
          Text(terminal.selected?.title ?? String(localized: "Terminal"))
            .font(.caption.weight(.semibold))
        }
        if let status = terminal.status {
          Text(status)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Button("New Shell") { terminal.restart(in: folder) }
        }
        Spacer()
        Button {
          terminal.start(in: folder)
        } label: {
          Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .help("New Terminal (⌘T in the terminal)")
        .accessibilityLabel("New Terminal")
        Button(action: hide) {
          Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
        .help("Hide Terminal")
        .accessibilityLabel("Hide Terminal")
      }
      .padding(.horizontal, 10)
      .frame(height: 28)
      Divider()
      if let view = terminal.view {
        TerminalSurface(view: view)
          .onChange(of: fontSize, initial: true) {
            let size = CGFloat(min(max(fontSize, 8), 32))
            if view.font.pointSize != size {
              view.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            }
          }
          .onChange(of: scrollback, initial: true) {
            view.changeScrollback(min(max(scrollback, 0), 50_000))
          }
          .onChange(of: bell, initial: true) {
            view.bellStyle = BellStyle(tagName: bell) ?? .sound
          }
          .id(ObjectIdentifier(view))
      }
    }
    .task {
      if terminal.tabs.isEmpty { terminal.start(in: folder) }
    }
    // The last shell closed: the pane goes, and showing it again starts a fresh one.
    .onChange(of: terminal.tabs.isEmpty) { _, empty in
      if empty { hide() }
    }
  }

  private var tabStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 2) {
        ForEach(terminal.tabs) { tab in
          TerminalTabButton(
            title: terminal.title(of: tab), ended: tab.status != nil,
            isSelected: tab === terminal.selected,
            select: { terminal.selectedID = tab.id },
            close: { terminal.close(tab) })
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

private struct TerminalTabButton: View {
  let title: String
  let ended: Bool
  let isSelected: Bool
  let select: () -> Void
  let close: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "terminal")
        .imageScale(.small)
      Text(title)
        .font(.caption.weight(isSelected ? .semibold : .regular))
        .strikethrough(ended)
        .lineLimit(1)
      Button(action: close) {
        Image(systemName: "xmark")
          .imageScale(.small)
      }
      .buttonStyle(.borderless)
      .opacity(hovering || isSelected ? 1 : 0)
      .help("Close Terminal")
      .accessibilityLabel("Close \(title)")
    }
    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(
      RoundedRectangle(cornerRadius: 4)
        .fill(isSelected ? Color.primary.opacity(0.08) : Color.clear)
    )
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
    .onHover { hovering = $0 }
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
  }
}

private struct TerminalSurface: NSViewRepresentable {
  static let horizontalPadding: CGFloat = 8
  let view: LocalProcessTerminalView

  func makeNSView(context: Context) -> TerminalContainerView {
    TerminalContainerView(terminalView: view, horizontalPadding: Self.horizontalPadding)
  }

  func updateNSView(_ container: TerminalContainerView, context: Context) {
    container.attach(view)
  }

  static func dismantleNSView(_ container: TerminalContainerView, coordinator: ()) {
    container.detach()
  }
}

/// Hosts `LocalProcessTerminalView` with internal horizontal padding so the margins share
/// the terminal's live background, pointer cursor, and mouse/scroll hit-testing.
private final class TerminalContainerView: NSView {
  private let horizontalPadding: CGFloat
  private(set) weak var terminalView: LocalProcessTerminalView?
  private var layerObserver: LayerBackgroundObserver?

  init(terminalView: LocalProcessTerminalView, horizontalPadding: CGFloat) {
    self.horizontalPadding = horizontalPadding
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = true
    attach(terminalView)
  }

  required init?(coder: NSCoder) { nil }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    syncBackgroundColor()
  }

  func attach(_ view: LocalProcessTerminalView) {
    let changed = terminalView !== view
    if let current = terminalView, changed, current.superview === self {
      current.removeFromSuperview()
    }
    terminalView = view
    if view.superview !== self {
      view.removeFromSuperview()
      addSubview(view)
    }
    if changed || layerObserver == nil {
      layerObserver?.cancel()
      if let targetLayer = view.layer {
        layerObserver = LayerBackgroundObserver(layer: targetLayer) { [weak self] in
          self?.syncBackgroundColor()
        }
      } else {
        layerObserver = nil
      }
    }
    needsLayout = true
    syncBackgroundColor()
  }

  func detach() {
    layerObserver?.cancel()
    layerObserver = nil
    if let terminalView, terminalView.superview === self {
      terminalView.removeFromSuperview()
    }
    terminalView = nil
  }

  private func syncBackgroundColor() {
    guard let layer, let terminalView else { return }
    if let terminalBackground = terminalView.layer?.backgroundColor,
      terminalBackground.alpha > 0
    {
      layer.backgroundColor = terminalBackground
      return
    }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer.backgroundColor = terminalView.nativeBackgroundColor.cgColor
    }
  }

  override func layout() {
    super.layout()
    guard let terminalView, terminalView.superview === self else { return }
    let inset = min(horizontalPadding, bounds.width / 2)
    terminalView.frame = bounds.insetBy(dx: inset, dy: 0)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    syncBackgroundColor()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    syncBackgroundColor()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    guard hit === self, let terminalView, !terminalView.isHidden else { return hit }
    return terminalView
  }

  override func resetCursorRects() {
    guard let terminalView else { return }
    addCursorRect(bounds, cursor: terminalView.pointerCursor(modifiers: []))
  }
}

private nonisolated final class LayerBackgroundObserver: NSObject, @unchecked Sendable {
  private nonisolated(unsafe) static var context: UInt8 = 0
  private let lock = NSLock()
  private weak var layer: CALayer?
  private let onChange: @MainActor @Sendable () -> Void

  @MainActor
  init(layer: CALayer, onChange: @escaping @MainActor @Sendable () -> Void) {
    self.layer = layer
    self.onChange = onChange
    super.init()
    layer.addObserver(
      self, forKeyPath: "backgroundColor", options: [.new], context: &Self.context)
  }

  func cancel() {
    lock.lock()
    let target = layer
    layer = nil
    lock.unlock()
    target?.removeObserver(self, forKeyPath: "backgroundColor", context: &Self.context)
  }

  deinit {
    cancel()
  }

  override func observeValue(
    forKeyPath keyPath: String?, of object: Any?,
    change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
  ) {
    guard context == &Self.context else {
      super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
      return
    }
    let handler = onChange
    if Thread.isMainThread {
      MainActor.assumeIsolated { handler() }
    } else {
      DispatchQueue.main.async { handler() }
    }
  }
}

private final class ShellTerminalView: LocalProcessTerminalView {
  var onExit: ((String) -> Void)?
  /// A command tab's: its exit status, nil when it could not start or was stopped.
  var onFinish: ((Int32?) -> Void)?
  /// A command tab's line for its end, in place of the shell's.
  var exitMessage: ((Int32?) -> String)?

  /// Its tab is closing: a command not yet ended counts as stopped.
  func abandon() {
    onFinish?(nil)
    onFinish = nil
  }
  /// ⌘T while this shell has the focus: a new terminal tab rather than File › New Session.
  var onNewTab: (() -> Void)?
  /// ⌘W while this shell has the focus: closes its tab rather than the session's.
  var onCloseTab: (() -> Void)?
  private var keyMonitor: Any?

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    super.viewWillMove(toWindow: newWindow)
    guard newWindow != nil else { return }
    // A monitor, because the menu's ⌘T (New Session) and ⌘W (close the session tab) would
    // otherwise take the key first.
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let window = self.window, event.window === window,
        window.firstResponder === self, window.attachedSheet == nil
      else { return event }
      let action: (() -> Void)?
      if ProjectTerminal.isNewTabKey(event) {
        action = self.onNewTab
      } else if ProjectTerminal.isCloseTabKey(event) {
        action = self.onCloseTab
      } else {
        return event
      }
      guard let action else { return event }
      if !event.isARepeat { action() }
      return nil
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window else { return }
    Task { @MainActor [weak self, weak window] in
      guard let self, let window, self.window === window else { return }
      window.makeFirstResponder(self)
    }
  }

  override func mouseDown(with event: NSEvent) {
    // Metal-backed SwiftTerm inserts a layer view that declines first responder and
    // forwards clicks up the responder chain without reclaiming focus itself.
    if window?.firstResponder !== self {
      window?.makeFirstResponder(self)
    }
    super.mouseDown(with: event)
  }

  override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
    super.processTerminated(source, exitCode: exitCode)
    if let exitMessage {
      onExit?(exitMessage(exitCode))
      onFinish?(exitCode)
      onFinish = nil
    } else if let exitCode, exitCode != 0 {
      onExit?(String(localized: "Shell exited with status \(exitCode)"))
    } else {
      onExit?(String(localized: "Shell ended"))
    }
  }

  override func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
    super.processFailedToStart(source, error: error)
    if let exitMessage {
      onExit?(exitMessage(nil))
      onFinish?(nil)
      onFinish = nil
      return
    }
    onExit?(String(localized: "Couldn’t start the shell"))
  }
}
