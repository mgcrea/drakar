import AppKit
import SwiftTerm

/// ⌘F searches whatever has the keys, as in VS Code: the editor while its text (or its find
/// box) has them, else the shown session's transcript, from the composer, the transcript's
/// text, the tabs or the sidebar.
///
/// The keys are caught before the menus: the Edit menu's Find items go to the first
/// responder, and the composer's field editor would take them and find nothing. Clicking
/// those items reaches the editor's text view (`CodeNSTextView`) or the window's delegate
/// (`WindowCloseGuard`), which route them here too.
enum FindRouting {
  enum Action {
    case show, showReplace, next, previous, useSelection, replace, replaceAll, hide
    case toggleMatchCase, toggleWholeWord, toggleRegex

    /// The Find menu's items, by `NSTextFinder.Action`'s tags (the same as
    /// `NSFindPanelAction`'s for those both have).
    init?(tag: Int) {
      switch tag {
      case 1: self = .show
      case 2: self = .next
      case 3: self = .previous
      case 4: self = .replaceAll
      case 5: self = .replace
      case 7: self = .useSelection
      case 11: self = .hide
      case 12: self = .showReplace
      default: return nil
      }
    }
  }

  /// `rendered` is a Markdown file the editor shows rendered, searched as a transcript is;
  /// `html` an HTML file's page, searched by WebKit.
  enum Pane: Equatable { case editor, transcript, rendered, html }

  private nonisolated(unsafe) static var monitor: Any?

  static func install() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      handle(event) ? nil : event
    }
  }

  /// The window's workspace, for a project window.
  /// The window's workspace, while the window shows its project: a window gone back to Home
  /// keeps its guard, and Home has a ⌘F of its own.
  static func workspace(of window: NSWindow?) -> Workspace? {
    guard let window, let workspace = (window.delegate as? WindowCloseGuard)?.guardedWorkspace,
      workspace.window === window
    else { return nil }
    return workspace
  }

  /// Whether `event` was a find key for the key window, now done.
  static func handle(_ event: NSEvent) -> Bool {
    guard let window = event.window, window.isKeyWindow, window.attachedSheet == nil,
      let workspace = workspace(of: window)
    else { return false }
    // Escape in the editor's text closes its box, as in VS Code; in the box, the box does.
    if event.keyCode == 0x35,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
      window.firstResponder is CodeNSTextView, workspace.editorFind.state.isPresented
    {
      workspace.editorFind.close()
      return true
    }
    if event.keyCode == 0x35,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
      window.firstResponder is PreviewWebView, workspace.htmlFind.state.isPresented
    {
      workspace.htmlFind.close()
      return true
    }
    guard let action = action(for: event, in: workspace, window: window) else { return false }
    return perform(action, in: workspace, window: window)
  }

  /// Which find action `event` is, if any. The toggles, Replace and Escape count only while
  /// a find box of the window has the keys, where they are VS Code's; elsewhere they are
  /// left to the menus and the text.
  static func action(for event: NSEvent, in workspace: Workspace, window: NSWindow? = nil)
    -> Action?
  {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(
      [.capsLock, .numericPad, .function])
    let key = event.charactersIgnoringModifiers?.lowercased()
    let box = focusedBox(in: workspace, window: window)
    let boxHasKeys = box != nil
    switch (flags, key) {
    case ([.command], "f"): return .show
    // VS Code's Find and Replace, in the editor only: elsewhere ⌥⌘F stays Find Session.
    case ([.command, .option], "f"):
      guard let window, pane(in: workspace, window: window) == .editor else { return nil }
      return .showReplace
    case ([.command], "g"): return .next
    case ([.command, .shift], "g"): return .previous
    case ([.command], "e"): return .useSelection
    case ([.command, .option], "c") where boxHasKeys: return .toggleMatchCase
    case ([.command, .option], "w") where boxHasKeys: return .toggleWholeWord
    case ([.command, .option], "r") where boxHasKeys: return .toggleRegex
    default: break
    }
    guard let box else { return nil }
    // Return commits an input method's composition, never steps.
    if let editor = window?.firstResponder as? NSTextView, editor.hasMarkedText() { return nil }
    let isReturn = event.keyCode == 0x24 || event.keyCode == 0x4C
    switch flags {
    case [.command, .shift] where event.keyCode == 0x12: return .replace  // ⇧⌘1
    case [.command, .option] where isReturn: return .replaceAll
    case [] where isReturn:
      return box.field == .replacement ? .replace : .next
    case [.shift] where isReturn: return .previous
    default: return nil
    }
  }

  /// The find box with the keys, and which of its fields. Given the window, its first
  /// responder must be a field editor too: a focus state left behind never takes Return from
  /// the composer or the editor.
  private static func focusedBox(in workspace: Workspace, window: NSWindow? = nil) -> (
    pane: Pane, field: FindState.Field
  )? {
    if let window, (window.firstResponder as? NSTextView)?.isFieldEditor != true { return nil }
    if let field = workspace.editorFind.state.focusedField, workspace.editorFind.state.isPresented {
      return (.editor, field)
    }
    if let field = workspace.renderedFind.state.focusedField,
      workspace.renderedFind.state.isPresented,
      workspace.activeRendered != nil
    {
      return (.rendered, field)
    }
    if let field = workspace.htmlFind.state.focusedField,
      workspace.htmlFind.state.isPresented,
      workspace.activeHTMLPreview != nil
    {
      return (.html, field)
    }
    if let find = workspace.shownTranscriptFind(), find.state.isPresented,
      let field = find.state.focusedField
    {
      return (.transcript, field)
    }
    return nil
  }

  /// The pane a find in `window` is for.
  static func pane(in workspace: Workspace, window: NSWindow) -> Pane? {
    if let box = focusedBox(in: workspace, window: window) { return box.pane }
    let hasEditor = workspace.editorFind.hasTextView
    let hasTranscript = workspace.shownTranscriptFind() != nil
    let hasRendered = workspace.activeRendered != nil
    let hasHTML = workspace.activeHTMLPreview != nil
    let responder = window.firstResponder
    if responder is CodeNSTextView { return hasEditor ? .editor : nil }
    if responder is PreviewWebView { return hasHTML ? .html : nil }
    // A selection in the transcript's canvas, which is no text view.
    if responder is CanvasSelection { return hasTranscript ? .transcript : nil }
    // A terminal keeps its keys.
    if responder is TerminalView { return nil }
    // The page lost the keys to nothing that takes text, its tab still the editor's.
    if hasHTML, !(responder is NSTextView), workspace.focusedPane == .editor { return .html }
    if hasRendered {
      if let text = responder as? NSTextView {
        // A selection in the rendering, not one in the transcript beside it.
        if !text.isFieldEditor, isInRendered(text, workspace: workspace) { return .rendered }
      } else if workspace.focusedPane == .editor {
        // The rendering itself, a SwiftUI view whose keys its hosting view holds.
        return .rendered
      }
    }
    let fallback: Pane? =
      hasTranscript
      ? .transcript
      : hasEditor ? .editor : hasRendered ? .rendered : hasHTML ? .html : nil
    if responder == nil || responder === window {
      if workspace.focusedPane == .editor, hasEditor { return .editor }
      return fallback
    }
    return fallback
  }

  /// Whether `view` (a text of the rendering, selected) lies in the rendered Markdown file
  /// rather than in the transcript, whose texts are of the same kind.
  static func isInRendered(_ view: NSView, workspace: Workspace) -> Bool {
    guard let rendered = workspace.renderedView, let window = view.window,
      rendered.window === window
    else { return false }
    let visible = view.visibleRect
    guard !visible.isEmpty else { return false }
    let area = rendered.convert(rendered.bounds, to: nil)
    let shown = view.convert(visible, to: nil)
    return area.contains(CGPoint(x: shown.midX, y: shown.midY))
  }

  /// Does `action` in the pane it is for; false when there is none, so the key goes on.
  @discardableResult
  static func perform(_ action: Action, in workspace: Workspace, window: NSWindow) -> Bool {
    switch action {
    case .toggleMatchCase:
      FindOptions.shared.matchCase.toggle()
      return true
    case .toggleWholeWord:
      FindOptions.shared.wholeWord.toggle()
      return true
    case .toggleRegex:
      FindOptions.shared.regex.toggle()
      return true
    default: break
    }
    let pane = pane(in: workspace, window: window)
    switch pane {
    case .editor:
      let find = workspace.editorFind
      switch action {
      case .show: find.show(replace: false)
      case .showReplace: find.show(replace: true)
      case .next: find.next()
      case .previous: find.previous()
      case .useSelection: find.useSelection()
      case .replace: find.replace()
      case .replaceAll: find.replaceAll()
      case .hide: find.close()
      case .toggleMatchCase, .toggleWholeWord, .toggleRegex: break
      }
      return true
    case .html:
      let find = workspace.htmlFind
      switch action {
      case .show: find.show(seed: nil)
      case .next: find.next()
      case .previous: find.previous()
      case .useSelection: find.useSelection()
      case .hide: find.close()
      case .showReplace, .replace, .replaceAll, .toggleMatchCase, .toggleWholeWord, .toggleRegex:
        return false
      }
      return true
    case .transcript, .rendered:
      guard
        let find = pane == .rendered ? workspace.renderedFind : workspace.shownTranscriptFind()
      else { return false }
      let selected = selectedText(in: window)
      switch action {
      case .show: find.show(seed: selected)
      case .showReplace: return false
      case .next: find.next()
      case .previous: find.previous()
      case .useSelection:
        guard let selected else { return false }
        find.useSelection(selected)
      case .hide: find.close()
      case .replace, .replaceAll, .toggleMatchCase, .toggleWholeWord, .toggleRegex: return false
      }
      return true
    case nil:
      return false
    }
  }

  /// What is selected in the transcript's text that has the keys: none in the composer, whose
  /// text is a prompt being written.
  static func selectedText(in window: NSWindow) -> String? {
    if let canvas = window.firstResponder as? CanvasSelection { return canvas.selectedText }
    guard let textView = window.firstResponder as? NSTextView, !textView.isFieldEditor else {
      return nil
    }
    let range = textView.selectedRange()
    guard range.length > 0 else { return nil }
    return (textView.string as NSString).substring(with: range)
  }

  /// For a menu item: whether it is one of Find's, and what it does.
  static func action(forMenuItem item: Any?) -> Action? {
    guard let item = item as? NSValidatedUserInterfaceItem else { return nil }
    return Action(tag: item.tag)
  }
}
