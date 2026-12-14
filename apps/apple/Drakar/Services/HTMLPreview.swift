import DrakarKit
import Foundation
import UniformTypeIdentifiers

/// What a file in the editor can be shown as besides its text.
nonisolated enum PreviewKind: Equatable {
  case none, markdown, html

  static let htmlExtensions: Set<String> = ["html", "htm"]

  init(_ url: URL) {
    if MarkdownDocument.isMarkdown(url) {
      self = .markdown
    } else if Self.htmlExtensions.contains(url.pathExtension.lowercased()) {
      self = .html
    } else {
      self = .none
    }
  }
}

/// The rules an HTML file's preview runs by, apart from WebKit so that they can be tested.
///
/// The page is served under a scheme of Drakar's own, never as `file:`: every load it makes
/// comes to `HTMLPreviewView`'s scheme handler, which answers only from the page's text (the
/// tab's, saved or not) and the files of its scope, and nothing else is fetched. SECURITY.md
/// says why that is four locks rather than one.
nonisolated enum HTMLPreview {
  static let scheme = "drakar-preview"
  /// One host for every page, so that a page and its files are one origin.
  static let host = "local"

  /// The page's address for the file at `path` (absolute).
  static func url(forPath path: String) -> URL {
    var components = URLComponents()
    components.scheme = scheme
    components.host = host
    components.path = path
    return components.url ?? URL(string: "\(scheme)://\(host)/")!
  }

  /// The file an address of the scheme names, absolute and standardized; nil for any other.
  static func path(of url: URL) -> String? {
    guard url.scheme == scheme, url.host() == host else { return nil }
    let path = url.path(percentEncoded: false)
    guard path.hasPrefix("/") else { return nil }
    return (path as NSString).standardizingPath
  }

  /// The folder a page may read from, with what is under it: its project's, for a file in
  /// the project, else the file's own folder (a report in `/tmp` with its pictures beside
  /// it). Nil for a page in the home folder or above it, which loads nothing but itself: the
  /// whole of `~` is not a page's to read. Paths as given, symbolic links unresolved:
  /// `servable` resolves them.
  static func scope(forPath path: String, projectRoot: String?, home: String = NSHomeDirectory())
    -> String?
  {
    let home = realPath(home)
    func isHomeOrAbove(_ resolved: String) -> Bool {
      resolved == "/" || resolved == home || home.hasPrefix(resolved + "/")
    }
    // A project that is the home folder, or one above it, gives a page no more than a file
    // outside any project has.
    if let projectRoot {
      let root = realPath(projectRoot)
      if !isHomeOrAbove(root), realPath(path).hasPrefix(root + "/") { return projectRoot }
    }
    let folder = (path as NSString).deletingLastPathComponent
    if isHomeOrAbove(realPath(folder)) { return nil }
    return folder
  }

  /// Whether the file at `path` is one the page may load: a regular file inside `scope` once
  /// symbolic links are resolved, so that neither `..` nor a link leads out of it, and none
  /// of whose names under the scope is hidden (`.git`, `.env`, `.ssh`).
  static func servable(_ path: String, scope: String?) -> Bool {
    guard let scope else { return false }
    let resolved = realPath(path)
    let root = realPath(scope)
    guard resolved.hasPrefix(root + "/") else { return false }
    let inside = resolved.dropFirst(root.count + 1).split(separator: "/")
    guard !inside.contains(where: { $0.hasPrefix(".") }) else { return false }
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory)
      && !isDirectory.boolValue
  }

  static func realPath(_ path: String) -> String {
    URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
  }

  static func mimeType(forPath path: String) -> String {
    let ext = (path as NSString).pathExtension.lowercased()
    if PreviewKind.htmlExtensions.contains(ext) { return "text/html" }
    // A module script needs a JavaScript type, which some systems leave out.
    if ext == "js" || ext == "mjs" { return "text/javascript" }
    return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
  }

  /// Sent with every answer. The page and its files load from the scheme, `data:` and
  /// `blob:`; `fetch`, XHR, WebSocket and beacons go nowhere else; forms post nowhere.
  /// Inline and evaluated scripts run: generated reports need them. WebKit enforces a policy
  /// sent in a scheme handler's `HTTPURLResponse` headers (seen 2026-12-13, macOS 27: the
  /// bar's count comes from its `securitypolicyviolation` events).
  static let contentSecurityPolicy = [
    "default-src \(scheme): data: blob: 'unsafe-inline' 'unsafe-eval'",
    "connect-src \(scheme): data: blob:",
    "form-action 'none'",
    "base-uri \(scheme):",
  ].joined(separator: "; ")

  static var headers: [String: String] {
    [
      "Content-Security-Policy": contentSecurityPolicy,
      // No name lookups for the links on the page.
      "X-DNS-Prefetch-Control": "off",
      "Cache-Control": "no-store",
    ]
  }

  /// The content blocker: every load blocked, then those of the scheme, `data:`, `blob:` and
  /// `about:` let through. One rule per scheme: WebKit's rules know no alternation.
  static let contentRules: String = {
    let block = #"{"trigger":{"url-filter":".*"},"action":{"type":"block"}}"#
    let allowed = [scheme, "data", "blob", "about"].map {
      #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"ignore-previous-rules"}}"#
    }
    return "[" + ([block] + allowed).joined(separator: ",") + "]"
  }()

  static let contentRulesIdentifier = "drakar.html-preview.offline.1"

  /// Run first in every frame WebKit runs user scripts in: WebRTC's peer connections reach
  /// the network by a path neither the content blocker nor the policy watches (ICE, STUN,
  /// TURN), so the page has none. A frame's first empty document gets no user script, so
  /// this is the second lock: `peerConnectionPreference` turns them off in WebKit itself.
  /// Policy violations, the loads refused, are counted for the bar over the page.
  static let startScript = """
    (() => {
      for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel",
                          "RTCRtpSender", "RTCRtpReceiver", "RTCRtpTransceiver",
                          "RTCIceCandidate", "RTCSessionDescription"]) {
        try {
          Object.defineProperty(window, name, { value: undefined, writable: false, configurable: false });
        } catch (e) {}
      }
      document.addEventListener("securitypolicyviolation", (event) => {
        try { window.webkit.messageHandlers.\(blockedHandler).postMessage(String(event.blockedURI || "")); } catch (e) {}
      });
    })();
    """

  static let blockedHandler = "drakarBlocked"

  /// WebKit's own switch for WebRTC's peer connections (`-[WKPreferences
  /// _setPeerConnectionEnabled:]`), set off by key-value coding. A WebKit without it shows no
  /// page rather than one that might reach the network.
  static let peerConnectionPreference = "peerConnectionEnabled"
  static let peerConnectionSetter = "_setPeerConnectionEnabled:"

  /// How long after a real click or key press of the person's a page may open something
  /// outside the preview: a script's `link.click()` counts as a link click to WebKit.
  static let userActionWindow: TimeInterval = 1

  /// What a navigation the page asks for becomes.
  enum Navigation: Equatable {
    /// Loads in place: the page itself (a reload, its own `#anchor`), or a frame's.
    case allow
    /// Another file: opened in its own tab, as a Markdown link opens one.
    case openFile(String)
    /// A web or mail address: handed to the default browser or mail app.
    case openExternally(URL)
    case cancel
  }

  /// `url`, asked for by the page shown for `documentPath`. A main-frame load that the person
  /// did not click (a script setting `location`) opens nothing outside the preview.
  static func navigation(
    to url: URL, isMainFrame: Bool, isUserAction: Bool, documentPath: String
  ) -> Navigation {
    if let path = path(of: url) {
      if !isMainFrame || path == (documentPath as NSString).standardizingPath { return .allow }
      return isUserAction ? .openFile(path) : .cancel
    }
    switch url.scheme?.lowercased() {
    case "about", "data", "blob":
      return isMainFrame ? .cancel : .allow
    case "http", "https", "mailto":
      return isMainFrame && isUserAction ? .openExternally(url) : .cancel
    default:
      return .cancel
    }
  }

  /// Whether a change to `changedPaths` (files or folders, as the folder watcher reports
  /// them) touches the page or a file it loaded.
  static func touches(_ changedPaths: [String], loaded: Set<String>) -> Bool {
    changedPaths.contains { changed in
      loaded.contains { $0 == changed || $0.hasPrefix(changed + "/") }
    }
  }
}
