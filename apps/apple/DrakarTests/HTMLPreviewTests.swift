import AppKit
import DrakarKit
import Foundation
import SupportKitTestHost
import Testing
import WebKit

@testable import Drakar

/// An HTML file in the editor: shown as its page until asked for its source, served only from
/// its scope, its links opening tabs or the browser, and searched and closed as the editor's.
@MainActor
@Suite("HTML preview in the editor")
struct HTMLPreviewTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-html-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  private func file(_ name: String, _ text: String = "") throws -> URL {
    let url = folder.appending(path: name)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  private var root: String { Workspace(folder: folder).tree.root }

  @Test func htmlOpensAsItsPageAndKeepsItsKindApartFromMarkdown() throws {
    let workspace = Workspace(folder: folder)
    let page = try #require(workspace.open(try file("report.HTML", "<p>hi</p>")))
    #expect(page.preview == .html)
    #expect(page.showsHTMLPreview)
    #expect(!page.showsRendered)
    #expect(workspace.activeHTMLPreview === page)
    #expect(workspace.activeRendered == nil)

    workspace.toggleSource()
    #expect(page.showsSource)
    #expect(workspace.activeHTMLPreview == nil)
    workspace.toggleSource()
    #expect(page.showsHTMLPreview)

    let readme = try #require(workspace.open(try file("README.md", "# Hi\n")))
    #expect(readme.showsRendered && !readme.showsHTMLPreview)
    #expect(PreviewKind(URL(filePath: "/a/b.htm")) == .html)
    #expect(PreviewKind(URL(filePath: "/a/b.swift")) == PreviewKind.none)
  }

  @Test func aLineAskedForTurnsThePageToItsSource() throws {
    let workspace = Workspace(folder: folder)
    let url = try file("index.html", "<h1>a</h1>\n<p>b</p>\n")
    let page = try #require(workspace.open(url))
    #expect(page.showsHTMLPreview)
    _ = workspace.open(url, select: 3..<5)
    #expect(page.showsSource)
  }

  @Test func addressesRoundTripAndStayOnTheScheme() {
    let url = HTMLPreview.url(forPath: "/Users/me/My Project/a b.html")
    #expect(url.scheme == HTMLPreview.scheme)
    #expect(HTMLPreview.path(of: url) == "/Users/me/My Project/a b.html")
    let relative = URL(string: "../x/y.css", relativeTo: url)!.absoluteURL
    #expect(HTMLPreview.path(of: relative) == "/Users/me/x/y.css")
    #expect(HTMLPreview.path(of: URL(string: "https://example.com/a.html")!) == nil)
    #expect(HTMLPreview.path(of: URL(string: "drakar-preview://elsewhere/a.html")!) == nil)
  }

  @Test func aPageReadsItsProjectOrOutsideOneItsOwnFolder() throws {
    let page = try file("site/index.html")
    let style = try file("assets/style.css", "p {}")
    try file(".git/config", "secret")
    try file(".env", "TOKEN=secret")
    try file("assets/.hidden/x.css", "p {}")
    let scope = HTMLPreview.scope(forPath: page.path, projectRoot: root)
    #expect(scope == root)
    #expect(HTMLPreview.servable(style.path, scope: scope))
    // Nothing hidden: no repository, no secrets.
    #expect(!HTMLPreview.servable(folder.appending(path: ".git/config").path, scope: scope))
    #expect(!HTMLPreview.servable(folder.appending(path: ".env").path, scope: scope))
    #expect(
      !HTMLPreview.servable(folder.appending(path: "assets/.hidden/x.css").path, scope: scope))
    #expect(!HTMLPreview.servable(folder.appending(path: "assets").path, scope: scope))
    #expect(!HTMLPreview.servable(folder.appending(path: "missing.css").path, scope: scope))
    #expect(!HTMLPreview.servable("/etc/hosts", scope: scope))

    // Outside the project: the file's own folder.
    let elsewhere = FileManager.default.temporaryDirectory.appending(
      path: "drakar-html-out-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let outside = elsewhere.appending(path: "report.html").path
    let outsideScope = HTMLPreview.scope(forPath: outside, projectRoot: root)
    #expect(outsideScope == elsewhere.path(percentEncoded: false).trimmingSuffix("/"))
    #expect(!HTMLPreview.servable(style.path, scope: outsideScope))
  }

  @Test func aPageInTheHomeFolderOrAboveReadsNothingButItself() {
    let home = folder.path(percentEncoded: false)
    #expect(HTMLPreview.scope(forPath: home + "page.html", projectRoot: nil, home: home) == nil)
    #expect(HTMLPreview.scope(forPath: "/page.html", projectRoot: nil, home: home) == nil)
    #expect(
      HTMLPreview.scope(forPath: home + "reports/page.html", projectRoot: nil, home: home)
        == home + "reports")
    #expect(!HTMLPreview.servable(home + "notes.txt", scope: nil))
  }

  @Test func aProjectThatIsTheHomeFolderOrAboveGivesNoMoreToRead() {
    let home = folder.path(percentEncoded: false)
    // A project's root comes without the closing slash.
    let root = String(home.dropLast())
    #expect(HTMLPreview.scope(forPath: home + "page.html", projectRoot: root, home: home) == nil)
    #expect(HTMLPreview.scope(forPath: home + "page.html", projectRoot: "/", home: home) == nil)
    #expect(
      HTMLPreview.scope(forPath: home + "reports/page.html", projectRoot: root, home: home)
        == home + "reports")
  }

  @Test func aLinkOutOfTheScopeIsNotServed() throws {
    let inside = try file("site/index.html")
    let secret = FileManager.default.temporaryDirectory.appending(
      path: "drakar-html-secret-\(UUID().uuidString).txt")
    try "secret".write(to: secret, atomically: true, encoding: .utf8)
    let link = folder.appending(path: "site/leak.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
    let scope = HTMLPreview.scope(forPath: inside.path, projectRoot: root)
    #expect(!HTMLPreview.servable(link.path, scope: scope))
    let climbing = HTMLPreview.path(
      of: URL(
        string: "../../../../../../../etc/hosts", relativeTo: HTMLPreview.url(forPath: inside.path))!
        .absoluteURL)
    #expect(climbing == "/etc/hosts")
    #expect(!HTMLPreview.servable(climbing ?? "", scope: scope))
  }

  @Test func navigationsOpenTabsAndTheBrowserOnlyWhenClicked() {
    let doc = "/p/site/index.html"
    let page = HTMLPreview.url(forPath: doc)
    let anchor = URL(string: "#usage", relativeTo: page)!.absoluteURL
    let other = HTMLPreview.url(forPath: "/p/site/other.html")
    let web = URL(string: "https://example.com")!
    func go(_ url: URL, main: Bool = true, user: Bool = true) -> HTMLPreview.Navigation {
      HTMLPreview.navigation(to: url, isMainFrame: main, isUserAction: user, documentPath: doc)
    }
    #expect(go(page, user: false) == .allow)
    #expect(go(anchor) == .allow)
    #expect(go(other) == .openFile("/p/site/other.html"))
    #expect(go(other, user: false) == .cancel)
    #expect(go(other, main: false, user: false) == .allow)
    #expect(go(web) == .openExternally(web))
    #expect(go(web, user: false) == .cancel)
    #expect(go(web, main: false, user: false) == .cancel)
    #expect(go(URL(string: "about:blank")!, main: false) == .allow)
    #expect(go(URL(string: "file:///etc/hosts")!) == .cancel)
    #expect(go(URL(string: "javascript:alert(1)")!) == .cancel)
  }

  @Test func theBlockerRefusesAllButTheSchemeAndThePolicyConnectsNowhere() throws {
    let rules = try #require(
      try JSONSerialization.jsonObject(with: Data(HTMLPreview.contentRules.utf8))
        as? [[String: [String: String]]])
    #expect(rules.first?["trigger"]?["url-filter"] == ".*")
    #expect(rules.first?["action"]?["type"] == "block")
    let allowed = rules.dropFirst().compactMap { $0["trigger"]?["url-filter"] }
    #expect(allowed == ["^drakar-preview:", "^data:", "^blob:", "^about:"])
    #expect(rules.dropFirst().allSatisfy { $0["action"]?["type"] == "ignore-previous-rules" })
    #expect(HTMLPreview.headers["X-DNS-Prefetch-Control"] == "off")
  }

  /// Every directive, every source: a host, a scheme or a wildcard anywhere in the policy
  /// would let the page reach past `drakar-preview:`, whatever directive it hides in.
  @Test func thePolicyNamesNoOriginButItsOwn() {
    let sources: Set<String> = [
      "drakar-preview:", "data:", "blob:", "'unsafe-inline'", "'unsafe-eval'", "'none'",
    ]
    let directives = HTMLPreview.contentSecurityPolicy.split(separator: ";").map {
      $0.split(separator: " ").map(String.init)
    }
    let names = directives.map { $0.first }
    #expect(names == ["default-src", "connect-src", "form-action", "base-uri"])
    for directive in directives {
      let refused = directive.dropFirst().filter { !sources.contains($0) }
      #expect(refused.isEmpty, "\(directive[0]) allows \(refused)")
      #expect(directive.count > 1, "\(directive[0]) names no source")
    }
  }

  @Test func aChangeReloadsOnlyAPageThatLoadedIt() {
    let loaded: Set<String> = ["/p/assets/style.css", "/p/site/app.js"]
    #expect(HTMLPreview.touches(["/p/assets/style.css"], loaded: loaded))
    #expect(HTMLPreview.touches(["/p/site"], loaded: loaded))
    #expect(!HTMLPreview.touches(["/p/src/main.swift"], loaded: loaded))
    #expect(!HTMLPreview.touches(["/p/assets/style.css.map"], loaded: loaded))
  }

  @Test func mimeTypes() {
    #expect(HTMLPreview.mimeType(forPath: "/a/b.HTM") == "text/html")
    #expect(HTMLPreview.mimeType(forPath: "/a/b.mjs") == "text/javascript")
    #expect(HTMLPreview.mimeType(forPath: "/a/b.css") == "text/css")
    #expect(HTMLPreview.mimeType(forPath: "/a/b.png") == "image/png")
    #expect(HTMLPreview.mimeType(forPath: "/a/b.unknownthing") == "application/octet-stream")
  }

  @Test func thePageTakesTheEditorsKeysForFindAndClose() throws {
    let workspace = Workspace(folder: folder)
    try #require(workspace.open(try file("index.html", "<p>hi</p>")))
    let window = HostedWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300))
    workspace.window = window
    workspace.focusedPane = .composer
    let page = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    var tookKeys = false
    page.tookKeys = {
      tookKeys = true
      workspace.focusedPane = .editor
    }
    window.contentView?.addSubview(page)
    #expect(window.makeFirstResponder(page))
    #expect(tookKeys)
    #expect(workspace.paneWithKeys == .editor)
    #expect(FindRouting.pane(in: workspace, window: window) == .html)
    #expect(FindRouting.perform(.show, in: workspace, window: window))
    #expect(workspace.htmlFind.state.isPresented)
    #expect(!workspace.editorFind.state.isPresented)
    #expect(!workspace.renderedFind.state.isPresented)

    workspace.toggleSource()
    #expect(!workspace.htmlFind.state.isPresented)
    #expect(FindRouting.pane(in: workspace, window: window) != .html)
  }

  /// A script's `link.click()` is a link click to WebKit: only a real click or key press a
  /// moment before lets a page open a tab or the browser.
  @Test func aLinkOpensOutsideThePageOnlyRightAfterThePersonActs() throws {
    let page = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
    #expect(!page.personJustActed)
    let key = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
        keyCode: 0))
    page.keyDown(with: key)
    #expect(page.personJustActed)
  }

  @Test func theWebFindBoxSaysOnlyWhetherItFound() {
    let state = FindState(
      canReplace: false, isWeb: true, options: FindOptions(defaults: .ephemeral))
    state.query = "hello"
    state.setResult(count: 1, current: nil)
    #expect(state.label == "")
    state.setResult(count: 0, current: nil)
    #expect(state.label == String(localized: "No results"))
  }
}

extension String {
  fileprivate func trimmingSuffix(_ suffix: String) -> String {
    hasSuffix(suffix) && count > 1 ? String(dropLast(suffix.count)) : self
  }
}

extension UserDefaults {
  fileprivate static var ephemeral: UserDefaults {
    UserDefaults(suiteName: "drakar-html-\(UUID().uuidString)")!
  }
}
