import AppKit
import DrakarKit
import Observation
import SwiftUI

/// A window's folder as an editor: the file tree, the open tabs, and what is selected,
/// kept in step with the disk while the agent writes to it.
///
/// A runner's window has none of that (remote sessions spec §4): its folder is on the runner,
/// and this Mac's disk at the same path is another folder or none. Its workspace keeps only
/// what the window itself needs (its `NSWindow`, the pane with the keys): no tree is read,
/// nothing watched, no file opened, and no other window, the editor bridge or a file link
/// takes it for an editor of this Mac's.
@Observable
final class Workspace {
  let folder: URL
  /// The runner the folder is on (`Project.runner`); nil for this Mac's.
  let runner: String?
  private(set) var tree: FileTree
  /// The editor's tabs, in order: open files and subagents' transcripts.
  private(set) var tabs: [WorkspaceTab] = []
  private(set) var activeID: WorkspaceTab.ID?
  /// The active tab's selection as `claude` counts it, settled a moment after the last
  /// change: what the composer attaches and the bridge sends.
  private(set) var selection: EditorSelection?
  /// Why the last file could not be opened or saved.
  var problem: String?
  /// The repository status shown in the sidebar's Changes pane, kept across collapses.
  private(set) var gitStatus: GitStatus.Result?
  /// The folder `gitStatus` was read in.
  @ObservationIgnored private var gitStatusFolder: URL?
  @ObservationIgnored private var consecutiveGitUnavailable = 0
  /// The worktrees and branches shown in the sidebar's Branches pane.
  private(set) var branches: GitBranches.Result?
  @ObservationIgnored private var consecutiveBranchesUnavailable = 0
  /// Reads of `branches` begun, so that one overtaken by a later read is dropped.
  @ObservationIgnored private var branchesReads = 0
  /// The commits shown in the sidebar's History pane, of the folder the Changes pane shows.
  private(set) var history: GitHistory.Result?
  /// The folder `history` was read in.
  @ObservationIgnored private var historyFolder: URL?
  @ObservationIgnored private var consecutiveHistoryUnavailable = 0
  @ObservationIgnored private var historyReads = 0
  /// A worktree picked in the Branches pane, which the Changes pane shows until another
  /// session is.
  var changesPin: URL?
  var isQuickOpenShown = false
  /// ⌘F in the editor.
  let editorFind = EditorFind()
  /// ⌘F in a rendered Markdown file: the transcript's find, over the one rendering.
  let renderedFind = TranscriptFind()
  /// ⌘F in an HTML file's page: WebKit's own find.
  let htmlFind = HTMLFind()
  /// The shown HTML page, which hears of files changed under the folder, to load again when
  /// one of its own did.
  @ObservationIgnored weak var htmlPreviewPage: HTMLPreviewPage?
  /// Where a rendered Markdown file lies in its window, for ⌘F to tell a click in it from one
  /// in the transcript; set by the rendering while it shows.
  @ObservationIgnored weak var renderedView: NSView?
  /// ⌘F in the shown session's transcript; set by the project.
  @ObservationIgnored var shownTranscriptFind: () -> TranscriptFind? = { nil }
  /// The pane that last took the keys, kept with the window. A pane taking them is the
  /// sidebar's list no longer having them.
  var focusedPane: FocusedPane? {
    didSet { sidebarHasKeys = false }
  }
  /// The sidebar's list took the keys last, `focusedPane` saying `.sessions`, as an older
  /// Drakar reads it (`StoredProject.sidebarHasKeys`).
  private(set) var sidebarHasKeys = false

  func sidebarTookKeys() {
    focusedPane = .sessions
    sidebarHasKeys = true
  }
  /// A restored tab's text view leaves the keys where they were at the last quit, until a tab
  /// is chosen.
  @ObservationIgnored private(set) var holdsEditorFocus = false
  var isSearchShown = false
  /// What the search starts with, for the debug launch argument.
  @ObservationIgnored private(set) var searchQuery = ""
  /// What quick open starts with, for the debug launch argument.
  @ObservationIgnored private(set) var quickOpenQuery = ""
  /// The folder's files for quick open, relative to it; nil while they are being read.
  private(set) var quickOpenFiles: [String]?

  /// The window, to bring forward for `openFile`.
  @ObservationIgnored weak var window: NSWindow?
  /// When this window was last the active one: the bridge's "current editor".
  @ObservationIgnored private(set) var lastActive = Date.distantPast
  @ObservationIgnored private var watcher: FolderWatcher?
  /// The folder as FSEvents names it (symbolic links resolved), and as the tree does.
  @ObservationIgnored private let resolvedRoot: String
  @ObservationIgnored private var selectionTask: Task<Void, Never>?

  init(folder: URL, runner: String? = nil) {
    self.folder = folder
    self.runner = runner
    guard runner == nil else {
      let tree = FileTree(unlisted: folder)
      self.tree = tree
      resolvedRoot = tree.root
      return
    }
    let tree = FileTree(root: folder)
    self.tree = tree
    resolvedRoot = FileTree.realPath(tree.root)
    watcher = FolderWatcher(folder: folder) { [weak self] paths in self?.filesChanged(paths) }
    Self.open.append(Weak(self))
  }

  isolated deinit {
    watcher?.stop()
  }

  /// The open files, in tab order.
  var documents: [EditorDocument] { tabs.compactMap(\.document) }

  var activeTab: WorkspaceTab? { tabs.first { $0.id == activeID } }

  /// The active tab's file; nil when no tab is active or the active one is a subagent's.
  var active: EditorDocument? { activeTab?.document }

  var unsavedDocuments: [EditorDocument] { documents.filter(\.isDirty) }

  /// Asks before the window closes with unsaved tabs; kept here, since a window holds its
  /// delegate weakly.
  @ObservationIgnored var closeGuard: WindowCloseGuard?

  /// Opens a file no text view shows (a PDF, an image) in its own app; a test's stub.
  @ObservationIgnored var openExternally: (URL) -> Void = { NSWorkspace.shared.open($0) }

  /// A file Claude Code reads the project's skills, commands or servers from changed.
  @ObservationIgnored var onCapabilityFilesChanged: (() -> Void)?
  /// A file Codex reads the project's skills from changed.
  @ObservationIgnored var onCodexSkillFilesChanged: (() -> Void)?

  // MARK: - Tabs

  /// Opens `url` in a tab, or brings its tab forward, and selects `range` (UTF-16
  /// offsets) in it if given.
  @discardableResult
  func open(_ url: URL, select range: Range<Int>? = nil) -> EditorDocument? {
    guard runner == nil else { return nil }
    let path = workspacePath(for: url)
    let document: EditorDocument
    if let existing = documents.first(where: { $0.path == path }) {
      document = existing
      // No watcher sees a file outside the folder (a plan under the account's `plans/`):
      // read it now, so an untouched tab follows the disk and an edited one asks, rather
      // than a save writing over newer text.
      if !tree.isRelevant(path) { existing.diskChanged() }
    } else {
      switch TextFile.read(URL(filePath: path)) {
      case .success(let text):
        document = EditorDocument(url: URL(filePath: path), text: text)
        insertTab(.file(document))
      case .failure(.binary):
        // A PDF, an image, an archive: no text view shows it, its own app does.
        openExternally(URL(filePath: path))
        return nil
      case .failure(.notFound) where TextFile.disconnectedVolume(of: path) != nil:
        let volume = TextFile.disconnectedVolume(of: path) ?? ""
        problem = String(
          localized:
            "\(url.lastPathComponent) is on \(volume), which is not connected. Connect \(volume) in the Finder, then try again."
        )
        return nil
      case .failure(let failure):
        problem = Self.describe(failure, name: url.lastPathComponent)
        return nil
      }
    }
    if let range { document.select(NSRange(location: range.lowerBound, length: range.count)) }
    tree.reveal(path)
    activate(document)
    return document
  }

  /// The tabs a window kept, reopened at launch: those that still read, in order, without a
  /// word about the rest, and `active` brought forward. Its text view takes the keys only
  /// when `focus` says the editor had them.
  func restore(
    _ paths: [String], active: String?, focus: FocusedPane? = nil, sidebarHasKeys: Bool = false
  ) {
    for path in paths where runner == nil && !documents.contains(where: { $0.path == path }) {
      guard case .success(let text) = TextFile.read(URL(filePath: path)) else { continue }
      tabs.append(.file(EditorDocument(url: URL(filePath: path), text: text)))
    }
    if let document = documents.first(where: { $0.path == active }) ?? documents.first {
      tree.reveal(document.path)
      activate(document)
    }
    focusedPane = focus
    self.sidebarHasKeys = sidebarHasKeys
    holdsEditorFocus = focus != .editor
  }

  func activate(_ document: EditorDocument) {
    activate(.file(document))
  }

  func activate(_ tab: WorkspaceTab) {
    holdsEditorFocus = false
    activeID = tab.id
    selectionMoved()
  }

  /// Opens a subagent's conversation in a tab, or brings its tab forward: the whole of it,
  /// lazily drawn, which its card in the transcript only shows the end of.
  func openSubagent(_ source: SubagentTab.Source) {
    open(.subagent(SubagentTab(source))) { $0.subagent?.source.isSame(as: source) == true }
  }

  /// Opens a commit's changes in a tab, or brings its tab forward.
  func openCommit(_ source: CommitTab.Source) {
    open(.commit(CommitTab(source))) { $0.commit?.source.isSame(as: source) == true }
  }

  /// Opens a changed file's diff in a tab, or brings its tab forward.
  func openChanges(_ source: ChangesTab.Source) {
    open(.changes(ChangesTab(source))) { $0.changes?.source.isSame(as: source) == true }
  }

  /// A tab that is not a file, chosen: the one already open that `isOpen` matches, or `make`'s,
  /// inserted after the active tab. Made only when none matches.
  private func open(_ make: @autoclosure () -> WorkspaceTab, isOpen: (WorkspaceTab) -> Bool) {
    guard runner == nil else { return }
    if let existing = tabs.first(where: isOpen) {
      choose(existing)
      return
    }
    let tab = make()
    insertTab(tab)
    choose(tab)
  }

  /// A subagent's, a commit's or a diff's tab chosen, or a rendered Markdown file's: it has no
  /// text view to take the keys, so ⌘W closes it as it would a file's.
  func choose(_ tab: WorkspaceTab) {
    activate(tab)
    if tab.document?.showsSource != true { focusedPane = .editor }
  }

  /// The pane with the keys, for ⌘W: the editor's too while a text of a rendered Markdown file
  /// is selected, which takes the keys from SwiftUI's focus without telling it, or while an
  /// HTML file's page has them.
  var paneWithKeys: FocusedPane? {
    if activeHTMLPreview != nil, window?.firstResponder is PreviewWebView { return .editor }
    if activeRendered != nil, let text = window?.firstResponder as? NSTextView, !text.isFieldEditor,
      FindRouting.isInRendered(text, workspace: self)
    {
      return .editor
    }
    return focusedPane
  }

  /// The active tab's Markdown file, while it shows rendered.
  var activeRendered: EditorDocument? {
    active.flatMap { $0.showsRendered ? $0 : nil }
  }

  /// The active tab's HTML file, while it shows its page.
  var activeHTMLPreview: EditorDocument? {
    active.flatMap { $0.showsHTMLPreview ? $0 : nil }
  }

  /// ⇧⌘V: the active Markdown or HTML file between its preview and its source. Shown as a
  /// preview, it has no text view to take the keys, so the editor is kept as the pane that has
  /// them, for ⌘W.
  func toggleSource() {
    guard let document = active, document.preview != .none else { return }
    document.toggleSource()
    if document.showsPreview {
      holdsEditorFocus = false
      focusedPane = .editor
    } else {
      renderedFind.close()
      htmlFind.close()
    }
  }

  /// After the active tab, as editors open a new one.
  private func insertTab(_ tab: WorkspaceTab) {
    let index = tabs.firstIndex { $0.id == activeID }.map { $0 + 1 } ?? tabs.count
    tabs.insert(tab, at: index)
  }

  /// The tab waiting on "Save changes?".
  var closing: EditorDocument?

  /// Closes a saved tab at once, and asks about an unsaved one.
  func requestClose(_ document: EditorDocument) {
    if document.isDirty { closing = document } else { close(document) }
  }

  /// Closes a file's tab at once, and asks about an unsaved one; a subagent's closes.
  func requestClose(_ tab: WorkspaceTab) {
    switch tab {
    case .file(let document): requestClose(document)
    case .subagent, .commit, .changes: close(tab)
    }
  }

  func close(_ document: EditorDocument) {
    close(.file(document))
  }

  func close(_ tab: WorkspaceTab) {
    guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
    tabs.remove(at: index)
    if activeID == tab.id {
      activeID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
      selectionMoved()
    }
  }

  func save(_ document: EditorDocument) {
    do {
      try document.save()
    } catch {
      problem = String(
        localized: "\(document.name) could not be saved: \(error.localizedDescription)")
    }
  }

  /// Shows quick open with the folder read afresh, off the main thread: a large project
  /// takes a moment to walk.
  func showQuickOpen(query: String = "") {
    guard runner == nil else { return }
    quickOpenQuery = query
    isQuickOpenShown = true
    quickOpenFiles = nil
    let root = folder
    Task {
      let files = await Task.detached { QuickOpen.files(under: root) }.value
      quickOpenFiles = files
    }
  }

  /// Selections kept for the next prompt, beside the live one, until it is sent.
  var pinned: [EditorSelection] = []

  /// ⌥K: keeps the active tab's selection for the next prompt, so another can be made.
  func pinSelection() {
    guard let selection = active?.selection, !pinned.contains(selection) else { return }
    pinned.append(selection)
  }

  /// ⌘⌥K: a reference to the selection into the prompt of every `claude` in a terminal
  /// connected to Drakar. False when none is.
  @discardableResult
  func mentionInTerminal() -> Bool {
    guard let document = active else { return false }
    return IDEBridge.shared.mention(document.selection) > 0
  }

  func showSearch(query: String = "") {
    guard runner == nil else { return }
    searchQuery = query
    isSearchShown = true
  }

  func saveAll() {
    for document in unsavedDocuments { save(document) }
  }

  func toggle(_ row: FileTree.Row) {
    if row.node.isDirectory {
      tree.toggle(row.node.path)
    } else {
      open(URL(filePath: row.node.path))
    }
  }

  // MARK: - Selection

  /// Called by the text view on every move; settles for 150 ms before anyone is told.
  func selectionMoved() {
    selectionTask?.cancel()
    selectionTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let self else { return }
      self.selection = self.active.map { $0.selection }
      self.publishSelection()
    }
  }

  /// This window came to the front: from now on it is the editor `claude` hears about.
  func becameActive() {
    lastActive = .now
    publishSelection()
  }

  private func publishSelection() {
    guard Workspace.current === self, let selection else { return }
    IDEBridge.shared.selectionChanged(selection)
  }

  // MARK: - The disk

  /// Maps a symlink-resolved path inside the folder back onto `tree.root`, matching how
  /// `FileTree` and `EditorDocument` store paths (e.g. `/private/tmp/...` -> `/tmp/...`).
  func workspacePath(for url: URL) -> String {
    workspacePath(
      forPath: FileTree.normalized(url.absoluteURL.standardized.path(percentEncoded: false)))
  }

  private func workspacePath(forPath path: String) -> String {
    if path == resolvedRoot { return tree.root }
    if path.hasPrefix(resolvedRoot + "/") {
      return tree.root + path.dropFirst(resolvedRoot.count)
    }
    return path
  }

  /// Reads the status of the repository `folder` (the window's when nil) is in. The old
  /// status stays on screen while another folder is read, so that moving between sessions of
  /// one repository doesn't blink, and goes whatever that read brings.
  func refreshGitStatus(
    in folder: URL? = nil, using reader: (URL) async -> GitStatus.Result = GitStatus.read
  ) async {
    guard runner == nil else {
      gitStatus = .noRepository
      return
    }
    let folder = folder ?? self.folder
    let moved = folder != gitStatusFolder
    gitStatusFolder = folder
    let result = await reader(folder)
    guard !Task.isCancelled, folder == gitStatusFolder else { return }
    switch result {
    case .unavailable:
      consecutiveGitUnavailable = moved ? 1 : consecutiveGitUnavailable + 1
      // Keep the last known repository status across a single transient failure, but never
      // another folder's.
      if !moved, case .repository = gitStatus, consecutiveGitUnavailable < 2 { return }
      gitStatus = .unavailable
    case .repository, .noRepository:
      consecutiveGitUnavailable = 0
      gitStatus = result
    }
  }

  func refreshBranches(
    withChanges: Bool,
    using reader: (URL, Bool) async -> GitBranches.Result = GitBranches.read
  ) async {
    guard runner == nil else {
      branches = .noRepository
      return
    }
    branchesReads += 1
    let read = branchesReads
    let result = await reader(folder, withChanges)
    guard !Task.isCancelled, read == branchesReads else { return }
    switch result {
    case .unavailable:
      consecutiveBranchesUnavailable += 1
      if case .repository = branches, consecutiveBranchesUnavailable < 2 { return }
      branches = .unavailable
    case .repository(var found):
      consecutiveBranchesUnavailable = 0
      // Folded, the pane reads no changes: keep the counts it had.
      if !withChanges, case .repository(let kept) = branches {
        found = found.keepingChanges(of: kept)
      }
      // A worktree that went some other way (the CLI, another window) takes the pin along.
      if let pin = changesPin,
        !found.worktrees.contains(where: { $0.id == ProjectPath.normalize(pin) })
      {
        changesPin = nil
      }
      branches = .repository(found)
    case .noRepository:
      consecutiveBranchesUnavailable = 0
      branches = result
    }
  }

  /// Reads the commits of the repository `folder` is in, `limit` of them, or with
  /// `withLog` false (the pane folded) only where HEAD is and what it hasn't pushed. The log
  /// is read again only when a branch or HEAD moved, or more commits are asked for.
  func refreshHistory(in folder: URL, limit: Int = GitHistory.page, withLog: Bool) async {
    guard runner == nil else {
      history = .noRepository
      return
    }
    historyReads += 1
    let read = historyReads
    let moved = folder != historyFolder
    historyFolder = folder
    let current: () -> Bool = { [weak self] in
      !Task.isCancelled && self?.historyReads == read
    }
    let refs: GitHistory.Refs
    switch await GitHistory.readRefs(in: folder) {
    case .noRepository:
      guard current() else { return }
      consecutiveHistoryUnavailable = 0
      history = .noRepository
      return
    case .unavailable:
      guard current() else { return }
      historyUnavailable(moved: moved)
      return
    case .refs(let read):
      refs = read
    }
    guard current() else { return }
    var shown: GitHistory?
    if !moved, case .repository(let kept) = history, kept.refs == refs { shown = kept }
    if let shown, !withLog || (shown.commits != nil && shown.limit == limit) {
      consecutiveHistoryUnavailable = 0
      return
    }
    let unpushed = await GitHistory.readUnpushed(refs, in: folder)
    let behind = await GitHistory.readBehind(refs, in: folder)
    guard current() else { return }
    guard withLog else {
      // Folded: the log read last stays, if HEAD is still where it was, for unfolding.
      consecutiveHistoryUnavailable = 0
      history = .repository(
        GitHistory(
          refs: refs, commits: shown?.commits, hasMore: shown?.hasMore ?? false,
          limit: shown?.limit ?? limit, unpushed: unpushed, behind: behind))
      return
    }
    let probe = GitHistory(refs: refs, commits: nil, unpushed: unpushed)
    guard let log = await GitHistory.readLog(heads: probe.heads, limit: limit, in: folder) else {
      guard current() else { return }
      historyUnavailable(moved: moved)
      return
    }
    guard current() else { return }
    consecutiveHistoryUnavailable = 0
    history = .repository(
      GitHistory(
        refs: refs, commits: log.commits, hasMore: log.hasMore, limit: limit, unpushed: unpushed,
        behind: behind))
  }

  /// One failure keeps what was read in the same folder; a second, or another folder's,
  /// says so.
  private func historyUnavailable(moved: Bool) {
    consecutiveHistoryUnavailable = moved ? 1 : consecutiveHistoryUnavailable + 1
    if !moved, case .repository = history, consecutiveHistoryUnavailable < 2 { return }
    history = .unavailable
  }

  private func filesChanged(_ resolvedPaths: [String]) {
    // Back to the path the tree uses: FSEvents resolves `/tmp` to `/private/tmp`.
    let paths = resolvedPaths.map { workspacePath(forPath: FileTree.normalized($0)) }
      .filter(tree.isRelevant)
    guard !paths.isEmpty else { return }
    if Self.touchesCapabilities(paths, root: tree.root) { onCapabilityFilesChanged?() }
    if Self.touchesCodexSkills(paths, root: tree.root) { onCodexSkillFilesChanged?() }
    tree.refresh(changedPaths: paths)
    htmlPreviewPage?.filesChanged(paths)
    for document in documents
    where paths.contains(where: { document.path == $0 || document.path.hasPrefix($0 + "/") }) {
      document.diskChanged()
    }
  }

  /// What the CLI reads from the project itself: `.mcp.json`, and `.claude/skills/`,
  /// `.claude/commands/` and `.claude/settings*.json`. A worktree's copies are another
  /// checkout's, and a subfolder's `.mcp.json` is not the project's.
  static func touchesCapabilities(_ paths: [String], root: String) -> Bool {
    paths.contains { path in
      guard path.hasPrefix(root + "/") else { return false }
      let relative = path.dropFirst(root.count + 1)
      if relative == ".mcp.json" { return true }
      for folder in [".claude/skills", ".claude/commands"]
      where relative == folder || relative.hasPrefix(folder + "/") {
        return true
      }
      let inClaude = relative.hasPrefix(".claude/") ? relative.dropFirst(".claude/".count) : ""
      return inClaude.hasPrefix("settings") && inClaude.hasSuffix(".json")
        && !inClaude.contains("/")
    }
  }

  /// Where Codex finds the project's own skills: `.agents/skills/` and `.codex/skills/`.
  static func touchesCodexSkills(_ paths: [String], root: String) -> Bool {
    paths.contains { path in
      guard path.hasPrefix(root + "/") else { return false }
      let relative = path.dropFirst(root.count + 1)
      return [".agents/skills", ".codex/skills"].contains {
        relative == $0 || relative.hasPrefix($0 + "/")
      }
    }
  }

  static func describe(_ failure: TextFile.Failure, name: String) -> String {
    switch failure {
    case .notFound: String(localized: "\(name) does not exist.")
    case .isDirectory: String(localized: "\(name) is a folder.")
    case .tooLarge(let bytes):
      String(
        localized:
          "\(name) is too large to open (\(bytes.formatted(.byteCount(style: .file)))).")
    case .binary: String(localized: "\(name) is not a text file.")
    case .notUTF8: String(localized: "\(name) is not UTF-8 text.")
    }
  }

  // MARK: - Every window

  private struct Weak {
    weak var workspace: Workspace?
    init(_ workspace: Workspace) { self.workspace = workspace }
  }

  private static var open: [Weak] = []

  /// The open windows' workspaces, most recently active first.
  static var all: [Workspace] {
    open.removeAll { $0.workspace == nil }
    return open.compactMap(\.workspace).sorted { $0.lastActive > $1.lastActive }
  }

  /// The window the user was last in.
  static var current: Workspace? { all.first }

  /// The workspace a file belongs in: the most recent whose folder holds it, or else the
  /// most recent of all.
  static func owning(_ path: String) -> Workspace? {
    all.first { path.hasPrefix($0.tree.root + "/") } ?? current
  }

  static func document(at path: String) -> EditorDocument? {
    let path = FileTree.normalized(URL(filePath: path).standardized.path(percentEncoded: false))
    return all.lazy.flatMap(\.documents).first { $0.path == path }
  }
}

/// One of the editor's tabs: a file, a subagent's conversation read from its own file, a
/// commit's changes, or a changed file's diff.
enum WorkspaceTab: Identifiable {
  case file(EditorDocument)
  case subagent(SubagentTab)
  case commit(CommitTab)
  case changes(ChangesTab)

  var id: UUID {
    switch self {
    case .file(let document): document.id
    case .subagent(let tab): tab.id
    case .commit(let tab): tab.id
    case .changes(let tab): tab.id
    }
  }

  var changes: ChangesTab? {
    if case .changes(let tab) = self { tab } else { nil }
  }

  var commit: CommitTab? {
    if case .commit(let tab) = self { tab } else { nil }
  }

  var document: EditorDocument? {
    if case .file(let document) = self { document } else { nil }
  }

  var subagent: SubagentTab? {
    if case .subagent(let tab) = self { tab } else { nil }
  }
}

/// A file open in a tab. The text lives in an `NSTextStorage` the text view edits in
/// place, so a keystroke in a large file copies nothing.
@Observable
final class EditorDocument: Identifiable {
  let id = UUID()
  let url: URL
  @ObservationIgnored let storage: NSTextStorage
  /// One per document: a window's shared undo manager would undo another tab's typing.
  @ObservationIgnored let undoManager = UndoManager()
  /// The contents last read from or written to disk.
  @ObservationIgnored private var saved: String
  private(set) var isDirty = false
  /// What the file says now, when it changed on disk under edits of the user's own.
  private(set) var conflict: String?
  private(set) var isDeleted = false
  /// The selection in UTF-16 offsets, kept while the tab is in the background.
  @ObservationIgnored private(set) var selectedRange = NSRange(location: 0, length: 0)
  /// What the file shows as besides its text: a Markdown file rendered, an HTML file as a
  /// web page, until asked for their source.
  let preview: PreviewKind
  /// Whether a file with a preview shows its text rather than the preview. Every other file
  /// always does.
  var showsSource: Bool
  /// Counts the times the text was replaced from outside the text view (the disk's version
  /// taken), for a rendering, which does not watch the storage, to draw it again.
  private(set) var revision = 0

  static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static var attributes: [NSAttributedString.Key: Any] {
    [.font: font, .foregroundColor: NSColor.textColor]
  }

  init(url: URL, text: String) {
    self.url = url
    saved = text
    storage = NSTextStorage(string: text, attributes: Self.attributes)
    preview = PreviewKind(url)
    showsSource = preview == .none
  }

  var isMarkdown: Bool { preview == .markdown }
  var isHTML: Bool { preview == .html }

  /// A preview on screen rather than text.
  var showsPreview: Bool { !showsSource }
  /// Rendered Markdown on screen.
  var showsRendered: Bool { isMarkdown && showsPreview }
  /// An HTML file's page on screen.
  var showsHTMLPreview: Bool { isHTML && showsPreview }

  /// Preview ⇄ source, for the tab bar's toggle and ⇧⌘V. A file in conflict with the disk
  /// stays on its source, where the banner's choice can be seen against the text.
  func toggleSource() {
    guard preview != .none, conflict == nil else { return }
    showsSource.toggle()
  }

  var path: String { url.path(percentEncoded: false) }
  var name: String { url.lastPathComponent }
  var lineCount: Int { storage.string.reduce(into: 1) { if $1 == "\n" { $0 += 1 } } }

  /// What the agent is told is selected: nothing of a rendered file, whose text selection the
  /// person cannot see.
  var selection: EditorSelection {
    let range =
      showsPreview
      ? selectedRange.location..<selectedRange.location
      : selectedRange.location..<NSMaxRange(selectedRange)
    return EditorSelection(filePath: path, contents: storage.string, range: range)
  }

  /// The text view on screen for this document, if its tab is the active one.
  private var textView: NSTextView? { storage.layoutManagers.first?.firstTextView }

  func edited() {
    if !isDirty { isDirty = true }
  }

  func selectionDidChange(_ range: NSRange) {
    selectedRange = range
  }

  /// Selects `range` and scrolls to it, now if the tab is showing, else when it shows. A
  /// rendered Markdown file turns to its source: a line or a passage was asked for.
  func select(_ range: NSRange) {
    if !showsSource { showsSource = true }
    restore(range)
  }

  /// Selects `range` without turning a rendering to its source, as a reload keeps the caret.
  private func restore(_ range: NSRange) {
    let range = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
    selectedRange = range
    if let textView {
      textView.setSelectedRange(range)
      textView.scrollRangeToVisible(range)
    }
  }

  /// Written in place, through a symbolic link to its target, so the file keeps its
  /// permissions (a script stays executable) and a link stays a link.
  func save() throws {
    let text = storage.string
    try Data(text.utf8).write(to: url.resolvingSymlinksInPath())
    saved = text
    isDirty = false
    conflict = nil
    isDeleted = false
  }

  func diskChanged() {
    let disk = TextFile.read(url)
    switch TextFile.reconcile(saved: saved, current: storage.string, disk: disk) {
    case .none:
      // Back as it was last read or written: what was noted about it meanwhile is over.
      if case .success(let text) = disk, text == saved {
        isDeleted = false
        conflict = nil
      }
    case .reload(let text): take(text)
    case .conflict(let text):
      conflict = text
      isDeleted = false
      showsSource = true
    case .deleted: isDeleted = true
    }
  }

  /// The user chose the disk's version over their edits.
  func reloadFromDisk() {
    if let conflict { take(conflict) }
  }

  /// The user chose their edits: saving will overwrite the disk's version.
  func keepMine() {
    if let conflict { saved = conflict }
    conflict = nil
  }

  private func take(_ text: String) {
    if storage.string != text {
      let selection = selectedRange
      storage.replaceCharacters(
        in: NSRange(location: 0, length: storage.length),
        with: NSAttributedString(string: text, attributes: Self.attributes))
      // The history no longer matches the text: undoing into it would corrupt it.
      undoManager.removeAllActions()
      restore(selection)
      revision += 1
    }
    saved = text
    isDirty = false
    conflict = nil
    isDeleted = false
  }
}

extension FocusedValues {
  /// The focused window's workspace, for Save.
  @Entry var workspace: Workspace?
  /// The focused window's project, for the Session menu.
  @Entry var project: Project?
  /// Whether the focused window shows its sidebar, for View › Hide Sidebar.
  @Entry var sidebarShown: Binding<Bool>?
  /// Whether each of the focused window's sidebar panes is folded away, for View › Hide
  /// Sessions, Branches, Changes, History and Files. A runner's window has sessions alone.
  @Entry var sessionsCollapsed: Binding<Bool>?
  @Entry var branchesCollapsed: Binding<Bool>?
  @Entry var changesCollapsed: Binding<Bool>?
  @Entry var historyCollapsed: Binding<Bool>?
  @Entry var filesCollapsed: Binding<Bool>?
  /// Whether the focused window shows its inspector, for View › Show Inspector.
  @Entry var inspectorShown: Binding<Bool>?
  @Entry var terminalShown: Binding<Bool>?
  /// Closes the focused window's project and shows home there, for File › Close Project.
  @Entry var closeProject: (() -> Void)?
  /// Home's, while the focused window shows it, for Session › Next Session Needing You.
  @Entry var homeAttention: AnyProjectAttention?
}

/// The question before a close or a quit stops sessions mid-turn.
enum RunningSessions {
  /// What stops them: closing a window, closing its project to go back to home, or
  /// quitting the app.
  enum Action { case close, closeProject, quit }

  static func note(count: Int, action: Action = .close) -> String {
    switch (action, count == 1) {
    case (.close, true), (.closeProject, true):
      String(localized: "A session is still working. Closing stops it.")
    case (.close, false), (.closeProject, false):
      String(localized: "\(count) sessions are still working. Closing stops them.")
    case (.quit, true): String(localized: "A session is still working. Quitting stops it.")
    case (.quit, false):
      String(localized: "\(count) sessions are still working. Quitting stops them.")
    }
  }

  /// Of `sessions`, those mid-turn or with a background task that closing their window or
  /// quitting stops: the session host keeps the others working.
  static func stoppedByLeaving(_ sessions: [AgentSession]) -> Int {
    sessions.count { $0.status.isWorking && !$0.isHosted }
  }

  static func alert(count: Int, action: Action = .close) -> NSAlert {
    let alert = NSAlert()
    alert.messageText =
      switch action {
      case .quit: String(localized: "Quit while sessions are working?")
      case .close: String(localized: "Close while sessions are working?")
      case .closeProject: String(localized: "Close the project while sessions are working?")
      }
    alert.informativeText = note(count: count, action: action)
    let button =
      switch action {
      case .quit: String(localized: "Quit")
      case .close: String(localized: "Close")
      case .closeProject: String(localized: "Close Project")
      }
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: String(localized: "Cancel"))
    return alert
  }
}

/// The question before End Session ends a runner's sessions, asked whether or not they are
/// mid-turn: nothing resumes one from this Mac once ended (remote sessions spec §4).
enum EndingOnRunner {
  /// `titles`: the sessions' names, one per session ended.
  static func alert(titles: [String]) -> NSAlert {
    let alert = NSAlert()
    if titles.count == 1 {
      alert.messageText = String(localized: "End “\(titles[0])”?")
      alert.informativeText = String(localized: "This conversation can't be resumed from this Mac.")
    } else {
      alert.messageText = String(localized: "End \(titles.count) sessions?")
      alert.informativeText = String(
        localized: "These conversations can't be resumed from this Mac.")
    }
    alert.addButton(
      withTitle: titles.count == 1
        ? String(localized: "End Session") : String(localized: "End Sessions"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    return alert
  }
}

/// "Save changes?" for one window’s unsaved tabs, or every window’s at quit.
enum UnsavedChanges {
  enum Choice { case save, discard, cancel }

  static func alert(for documents: [EditorDocument]) -> NSAlert {
    let alert = NSAlert()
    alert.messageText =
      documents.count == 1
      ? String(localized: "Do you want to save the changes you made to \(documents[0].name)?")
      : String(localized: "Do you want to save the changes you made to \(documents.count) files?")
    alert.informativeText = String(localized: "Your changes will be lost if you don’t save them.")
    alert.addButton(
      withTitle: documents.count == 1 ? String(localized: "Save") : String(localized: "Save All"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    let discard = alert.addButton(withTitle: String(localized: "Don’t Save"))
    discard.hasDestructiveAction = true
    return alert
  }

  static func choice(_ response: NSApplication.ModalResponse) -> Choice {
    switch response {
    case .alertFirstButtonReturn: .save
    case .alertThirdButtonReturn: .discard
    default: .cancel
    }
  }
}

/// Stands in front of the delegate SwiftUI gives a window, to ask before it closes with
/// unsaved tabs, and forwards every other message to SwiftUI's.
final class WindowCloseGuard: NSObject, NSWindowDelegate {
  /// Read by the runtime's forwarding, which is nonisolated in its signature but only
  /// ever asked on the main thread, where window delegates are messaged.
  nonisolated(unsafe) private weak var original: NSWindowDelegate?
  private weak var workspace: Workspace?
  private var running: () -> Int

  /// The workspace of the window guarded, for what else needs the window's: ⌘F's routing.
  var guardedWorkspace: Workspace? { workspace }
  /// Shows the alert as a sheet on the window; a test swaps in one that answers without
  /// putting anything on screen.
  var present: (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void = {
    $0.beginSheetModal(for: $1, completionHandler: $2)
  }

  /// Guards `window` for `workspace`. A window that went back to home and opened another
  /// project keeps its guard, which takes the new project's workspace.
  static func install(on window: NSWindow, for workspace: Workspace, running: @escaping () -> Int) {
    if let existing = window.delegate as? WindowCloseGuard {
      existing.workspace = workspace
      existing.running = running
      workspace.closeGuard = existing
      return
    }
    let closeGuard = WindowCloseGuard(
      original: window.delegate, workspace: workspace, running: running)
    workspace.closeGuard = closeGuard
    window.delegate = closeGuard
  }

  private init(original: NSWindowDelegate?, workspace: Workspace, running: @escaping () -> Int) {
    self.original = original
    self.workspace = workspace
    self.running = running
  }

  nonisolated override func responds(to selector: Selector!) -> Bool {
    super.responds(to: selector) || original?.responds(to: selector) == true
  }

  nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
    original
  }

  /// The Edit menu's Find items, clicked while nothing in the window takes them: last in the
  /// responder chain, the window's delegate routes them to the pane they are for.
  @objc func performTextFinderAction(_ sender: Any?) {
    performFind(sender)
  }

  @objc func performFindPanelAction(_ sender: Any?) {
    performFind(sender)
  }

  private func performFind(_ sender: Any?) {
    guard let workspace, let window = workspace.window ?? NSApp.keyWindow,
      let action = FindRouting.action(forMenuItem: sender)
    else { return }
    FindRouting.perform(action, in: workspace, window: window)
  }

  @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard
      item.action == #selector(performTextFinderAction(_:))
        || item.action == #selector(performFindPanelAction(_:))
    else {
      // Asked for the items whose actions are forwarded to SwiftUI's delegate: its answer.
      return (original as AnyObject?)?.validateMenuItem?(item) ?? true
    }
    return FindRouting.Action(tag: item.tag) != nil
  }

  func windowShouldClose(_ window: NSWindow) -> Bool {
    let unsaved = workspace?.unsavedDocuments ?? []
    let runningCount = running()
    guard let workspace, !unsaved.isEmpty || runningCount > 0 else {
      return original?.windowShouldClose?(window) ?? true
    }
    if unsaved.isEmpty {
      present(RunningSessions.alert(count: runningCount), window) { response in
        if response == .alertFirstButtonReturn { window.close() }
      }
      return false
    }
    let alert = UnsavedChanges.alert(for: unsaved)
    if runningCount > 0 {
      alert.informativeText += "\n\n" + RunningSessions.note(count: runningCount)
    }
    present(alert, window) { response in
      switch UnsavedChanges.choice(response) {
      case .save:
        workspace.saveAll()
        if workspace.unsavedDocuments.isEmpty { window.close() }
      case .discard: window.close()
      case .cancel: break
      }
    }
    return false
  }
}
