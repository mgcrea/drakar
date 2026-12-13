import AppKit
import DrakarKit
import Network
import SwiftUI
import WebKit

/// An HTML file in the editor, shown as a web page: its text as the tab holds it, saved or
/// not, and the files of its project (or, outside one, of its folder) that it loads. Nothing
/// is fetched from the network (`HTMLPreview`); what the page tried to fetch is counted in a
/// bar over it. Its links open files in tabs beside it and web addresses in the browser. It
/// loads again when the file changes on disk, or one of the files it loaded does.
struct HTMLPreviewView: View {
  let document: EditorDocument
  let workspace: Workspace
  @State private var model = HTMLPreviewModel()

  var body: some View {
    VStack(spacing: 0) {
      if !model.blocked.isEmpty {
        BlockedBar(blocked: model.blocked)
        Divider()
      }
      if let failure = model.failure {
        ContentUnavailableView(
          "No Preview", systemImage: "exclamationmark.triangle", description: Text(failure))
      } else if let rules = model.rules {
        HTMLWebView(document: document, workspace: workspace, model: model, rules: rules)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .overlay(alignment: .topTrailing) {
      if workspace.htmlFind.state.isPresented {
        FindBar(controller: workspace.htmlFind)
          .padding(.top, 4)
          .padding(.trailing, 18)
      }
    }
    .task { await model.loadRules() }
  }
}

/// What the page tried to fetch and was refused.
private struct BlockedBar: View {
  let blocked: [String]

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "network.slash")
      Text("Remote content blocked (\(blocked.count))")
      Spacer(minLength: 0)
    }
    .font(.callout)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(.background.secondary)
    .help(
      Text("Drakar’s preview loads nothing from the network. Refused:\n")
        + Text(blocked.prefix(12).joined(separator: "\n"))
    )
    .accessibilityIdentifier("htmlPreview.blocked")
  }
}

@MainActor @Observable final class HTMLPreviewModel {
  /// Addresses the page tried to load and was refused, each once, in order.
  private(set) var blocked: [String] = []
  /// Why there is no page: the content blocker did not compile, and the page is not loaded
  /// without it.
  private(set) var failure: String?
  private(set) var rules: WKContentRuleList?

  func loadRules() async {
    guard rules == nil, failure == nil else { return }
    do {
      rules = try await Self.compiledRules()
    } catch {
      failure = String(
        localized:
          "The preview’s network blocker could not be set up: \(error.localizedDescription)"
      )
    }
  }

  @ObservationIgnored private var seen: Set<String> = []
  /// The most kept: the page posts the reports, and could post without end.
  static let blockedLimit = 100

  func refused(_ address: String) {
    let address = address.isEmpty ? String(localized: "(unnamed)") : address
    guard blocked.count < Self.blockedLimit, seen.insert(address).inserted else { return }
    blocked.append(address)
  }

  func pageStarted() {
    seen = []
    if !blocked.isEmpty { blocked = [] }
  }

  func pageFailed(_ reason: String) {
    failure = reason
  }

  private static var compiled: WKContentRuleList?

  /// Compiled once per launch, into WebKit's own store.
  private static func compiledRules() async throws -> WKContentRuleList {
    if let compiled { return compiled }
    guard let store = WKContentRuleListStore.default() else {
      throw CocoaError(.featureUnsupported)
    }
    // No page without WebKit's peer connection switch either.
    guard WKPreferences().responds(to: NSSelectorFromString(HTMLPreview.peerConnectionSetter))
    else { throw CocoaError(.featureUnsupported) }
    let list = try await store.compileContentRuleList(
      forIdentifier: HTMLPreview.contentRulesIdentifier,
      encodedContentRuleList: HTMLPreview.contentRules)
    guard let list else { throw CocoaError(.featureUnsupported) }
    compiled = list
    return list
  }
}

/// The web view, which takes the editor's part of the keys: a click in it or its taking them
/// makes the editor the pane with the keys, for ⌘W and ⌘F.
final class PreviewWebView: WKWebView {
  var tookKeys: () -> Void = {}
  /// When the person last clicked in the page or pressed a key in it.
  private(set) var lastUserAction = Date.distantPast

  /// Whether the person acted on the page a moment ago, for a link to open something outside
  /// it: WebKit counts a script's `link.click()` as a link click.
  var personJustActed: Bool {
    Date.now.timeIntervalSince(lastUserAction) < HTMLPreview.userActionWindow
  }

  override func keyDown(with event: NSEvent) {
    lastUserAction = .now
    super.keyDown(with: event)
  }

  override func becomeFirstResponder() -> Bool {
    let took = super.becomeFirstResponder()
    if took { tookKeys() }
    return took
  }

  override func mouseDown(with event: NSEvent) {
    lastUserAction = .now
    tookKeys()
    super.mouseDown(with: event)
  }
}

private struct HTMLWebView: NSViewRepresentable {
  let document: EditorDocument
  let workspace: Workspace
  let model: HTMLPreviewModel
  let rules: WKContentRuleList

  func makeCoordinator() -> HTMLPreviewPage {
    HTMLPreviewPage(document: document, workspace: workspace, model: model)
  }

  func makeNSView(context: Context) -> PreviewWebView {
    let page = context.coordinator
    let view = PreviewWebView(frame: .zero, configuration: page.configuration(rules: rules))
    view.navigationDelegate = page
    view.uiDelegate = page
    // A force click would fetch the link's page for its preview.
    view.allowsLinkPreview = false
    // Safari's Web Inspector, from the page's menu: VS Code's developer tools.
    view.isInspectable = true
    view.setAccessibilityIdentifier("htmlPreview")
    view.tookKeys = { [weak workspace] in workspace?.focusedPane = .editor }
    page.webView = view
    workspace.htmlFind.webView = view
    workspace.htmlPreviewPage = page
    page.load()
    if !workspace.holdsEditorFocus {
      DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
    return view
  }

  func updateNSView(_ view: PreviewWebView, context: Context) {
    context.coordinator.revisionChanged(document.revision)
  }

  static func dismantleNSView(_ view: PreviewWebView, coordinator: HTMLPreviewPage) {
    coordinator.stop()
    if coordinator.workspace?.htmlFind.webView === view {
      coordinator.workspace?.htmlFind.webView = nil
      coordinator.workspace?.htmlFind.close()
    }
    if coordinator.workspace?.htmlPreviewPage === coordinator {
      coordinator.workspace?.htmlPreviewPage = nil
    }
  }
}

/// The page of one tab: it serves the page's loads, decides its navigations, and hears what
/// the page was refused.
@MainActor
final class HTMLPreviewPage: NSObject, WKURLSchemeHandler, WKNavigationDelegate,
  WKUIDelegate
{
  let document: EditorDocument
  weak var workspace: Workspace?
  let model: HTMLPreviewModel
  weak var webView: PreviewWebView?
  /// The files the page loaded besides itself, as the folder watcher names them.
  private var loaded: Set<String> = []
  /// The loads under way, which WebKit may stop before they are answered, each with a token
  /// of its own: a stopped load's object can be freed and its address given to the next.
  private var running: [ObjectIdentifier: (task: any WKURLSchemeTask, token: UUID)] = [:]
  /// When the web content process last ended, to stop reloading a page that keeps ending it.
  private var crashes: [Date] = []
  private var revision: Int
  /// Where the page was scrolled to before it was loaded again, to go back to.
  private var pendingScroll: (Double, Double)?
  private var reloadTask: Task<Void, Never>?

  init(document: EditorDocument, workspace: Workspace, model: HTMLPreviewModel) {
    self.document = document
    self.workspace = workspace
    self.model = model
    revision = document.revision
  }

  private var scope: String? {
    HTMLPreview.scope(forPath: document.path, projectRoot: workspace?.tree.root)
  }

  func configuration(rules: WKContentRuleList) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    // Nothing kept: no cookies, storage or cache outlive the tab.
    let store = WKWebsiteDataStore.nonPersistent()
    // The last lock: a load that got past the others goes to a proxy that is not there, on
    // this Mac, and fails, rather than out. No fallback to a direct connection.
    var proxy = ProxyConfiguration(
      httpCONNECTProxy: .hostPort(host: .ipv4(.loopback), port: 9), tlsOptions: nil)
    proxy.allowFailover = false
    store.proxyConfigurations = [proxy]
    configuration.websiteDataStore = store
    configuration.setURLSchemeHandler(self, forURLScheme: HTMLPreview.scheme)
    let content = configuration.userContentController
    content.add(rules)
    content.addUserScript(
      WKUserScript(
        source: HTMLPreview.startScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    content.add(BlockedMessages(page: self), name: HTMLPreview.blockedHandler)
    // Safe Browsing looks addresses up with Apple's servers.
    configuration.preferences.isFraudulentWebsiteWarningEnabled = false
    // No WebRTC, in WebKit itself: its ICE traffic is neither a load nor a connection the
    // policy, the blocker or the proxy sees. `compiledRules` checked the setter is there.
    configuration.preferences.setValue(false, forKey: HTMLPreview.peerConnectionPreference)
    return configuration
  }

  func load() {
    loaded = []
    webView?.load(URLRequest(url: HTMLPreview.url(forPath: document.path)))
  }

  /// Loads the page again, scrolled where it was.
  func reload() {
    guard let webView else { return }
    reloadTask?.cancel()
    reloadTask = Task { [weak self] in
      let position = try? await webView.evaluateJavaScript("[window.scrollX, window.scrollY]")
      guard let self, !Task.isCancelled else { return }
      if let numbers = position as? [NSNumber], numbers.count == 2 {
        pendingScroll = (numbers[0].doubleValue, numbers[1].doubleValue)
      }
      load()
    }
  }

  func revisionChanged(_ revision: Int) {
    guard revision != self.revision else { return }
    self.revision = revision
    reload()
  }

  func filesChanged(_ paths: [String]) {
    if HTMLPreview.touches(paths, loaded: loaded) { reload() }
  }

  func stop() {
    reloadTask?.cancel()
    webView?.stopLoading()
  }

  // MARK: - Serving

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    let id = ObjectIdentifier(task)
    let token = UUID()
    running[id] = (task, token)
    guard let url = task.request.url, let path = HTMLPreview.path(of: url) else {
      answer(task, status: 400, data: Data(), path: nil)
      return
    }
    if path == (document.path as NSString).standardizingPath {
      // The tab's text, saved or not.
      answer(task, status: 200, data: Data(document.storage.string.utf8), path: path)
      return
    }
    let scope = scope
    Task {
      let data = await Self.read(path, scope: scope)
      guard let entry = running[id], entry.token == token else { return }
      let task = entry.task
      if data != nil { loaded.insert(path) }
      answer(task, status: data == nil ? 404 : 200, data: data ?? Data(), path: path)
    }
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
    running[ObjectIdentifier(task)] = nil
  }

  /// A file of the scope, read off the main thread; nil for any other.
  @concurrent private nonisolated static func read(_ path: String, scope: String?) async -> Data? {
    guard HTMLPreview.servable(path, scope: scope) else { return nil }
    return try? Data(contentsOf: URL(filePath: path).resolvingSymlinksInPath())
  }

  private func answer(_ task: any WKURLSchemeTask, status: Int, data: Data, path: String?) {
    guard running.removeValue(forKey: ObjectIdentifier(task)) != nil, let url = task.request.url
    else { return }
    var headers = HTMLPreview.headers
    headers["Content-Type"] =
      path.map { HTMLPreview.mimeType(forPath: $0) + "; charset=utf-8" } ?? "text/plain"
    headers["Content-Length"] = String(data.count)
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
    else { return }
    task.didReceive(response)
    task.didReceive(data)
    task.didFinish()
  }

  // MARK: - Navigating

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    decisionHandler(follow(action) ? .allow : .cancel)
  }

  /// `target="_blank"` and `window.open`: never a new view, the same choices as a link.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    _ = follow(action, isMainFrame: true)
    return nil
  }

  /// Whether `action` loads in the view; what it opens elsewhere, opened.
  private func follow(_ action: WKNavigationAction, isMainFrame: Bool? = nil) -> Bool {
    guard let url = action.request.url else { return false }
    let decision = HTMLPreview.navigation(
      to: url, isMainFrame: isMainFrame ?? (action.targetFrame?.isMainFrame ?? true),
      isUserAction: action.navigationType == .linkActivated, documentPath: document.path)
    switch decision {
    case .allow: return true
    case .openFile(let path):
      // A text file of the page's own scope, in a tab: never a program or a document handed
      // to another app, and nothing the page could not have loaded.
      guard webView?.personJustActed == true, HTMLPreview.servable(path, scope: scope),
        case .success = TextFile.read(URL(filePath: path))
      else { return false }
      _ = workspace?.open(URL(filePath: path))
      return false
    case .openExternally(let url):
      guard webView?.personJustActed == true else { return false }
      NSWorkspace.shared.open(url)
      return false
    case .cancel: return false
    }
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    model.pageStarted()
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard let (x, y) = pendingScroll else { return }
    pendingScroll = nil
    webView.evaluateJavaScript("window.scrollTo(\(x), \(y))")
  }

  /// Loaded again, unless the page ended its process three times in a minute.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    crashes = crashes.filter { Date.now.timeIntervalSince($0) < 60 } + [.now]
    guard crashes.count < 3 else {
      model.pageFailed(String(localized: "The page stopped its web process again and again."))
      return
    }
    load()
  }

  fileprivate func refused(_ address: String) {
    model.refused(address)
  }
}

/// The page's reports of loads refused, to the page weakly: the content controller keeps its
/// handlers.
private final class BlockedMessages: NSObject, WKScriptMessageHandler {
  weak var page: HTMLPreviewPage?

  init(page: HTMLPreviewPage) { self.page = page }

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    // The page's own text: shown in a tooltip, never acted on.
    guard let address = message.body as? String else { return }
    MainActor.assumeIsolated { page?.refused(String(address.prefix(300))) }
  }
}

/// ⌘F in an HTML page: WebKit's find, which says whether it found the text and selects it,
/// but not how many times.
@MainActor @Observable final class HTMLFind: FindController {
  let state = FindState(canReplace: false, isWeb: true)
  @ObservationIgnored weak var webView: WKWebView?
  @ObservationIgnored private var search: Task<Void, Never>?

  func show(seed: String?) {
    if let seed, !seed.isEmpty, !seed.contains(where: \.isNewline), seed.count <= 200 {
      state.query = seed
    } else if state.query.isEmpty, let shared = state.options.findPasteboardString,
      !shared.contains("\n")
    {
      state.query = shared
    }
    let wasPresented = state.isPresented
    state.show(replace: false)
    if !wasPresented { find(fromTop: true) }
  }

  /// ⌘E: the page's selection becomes the query.
  func useSelection() {
    guard let webView else { return }
    Task {
      guard
        let selected = try? await webView.evaluateJavaScript("String(window.getSelection())")
          as? String, !selected.isEmpty, !selected.contains(where: \.isNewline)
      else { return }
      state.query = selected
      state.options.setFindPasteboard(selected)
      if state.isPresented { find(fromTop: true) }
    }
  }

  func queryChanged() {
    guard state.isPresented else { return }
    state.options.setFindPasteboard(state.query)
    find(fromTop: true)
  }

  func next() { find(backwards: false) }
  func previous() { find(backwards: true) }

  func close() {
    guard state.isPresented else { return }
    state.isPresented = false
    search?.cancel()
    if let webView, let window = webView.window { window.makeFirstResponder(webView) }
  }

  func replace() {}
  func replaceAll() {}

  /// Searches from the selection on, or from the top of the page for a new query, which a
  /// typed letter must not move past the match it extends.
  private func find(backwards: Bool = false, fromTop: Bool = false) {
    guard let webView else { return }
    let query = state.query
    search?.cancel()
    guard !query.isEmpty else {
      state.setResult(count: 0, current: nil)
      return
    }
    let configuration = WKFindConfiguration()
    configuration.backwards = backwards
    configuration.caseSensitive = state.options.matchCase
    configuration.wraps = true
    search = Task {
      if fromTop {
        _ = try? await webView.evaluateJavaScript("window.getSelection().removeAllRanges()")
      }
      guard !Task.isCancelled else { return }
      let result = try? await webView.find(query, configuration: configuration)
      guard !Task.isCancelled else { return }
      state.setResult(count: result?.matchFound == true ? 1 : 0, current: nil)
    }
  }
}
