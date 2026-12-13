import AppKit
import DrakarKit
import SupportKit
import SupportKitChrome
import SwiftUI

/// Match Case, Whole Word and Regular Expression, shared by every find box and kept across
/// launches, as VS Code keeps them.
@Observable final class FindOptions {
  static let shared = FindOptions(defaults: SupportDefaults.store, sharesFindPasteboard: true)

  @ObservationIgnored private let defaults: UserDefaults
  /// Whether queries go to and come from the system's find pasteboard: not in a test, which
  /// would read and overwrite the person's.
  @ObservationIgnored private let sharesFindPasteboard: Bool
  var matchCase: Bool { didSet { defaults.set(matchCase, forKey: PreferenceKey.findMatchCase) } }
  var wholeWord: Bool { didSet { defaults.set(wholeWord, forKey: PreferenceKey.findWholeWord) } }
  var regex: Bool { didSet { defaults.set(regex, forKey: PreferenceKey.findRegex) } }

  /// A test's own `defaults`, so that it never sets the person's options.
  init(defaults: UserDefaults, sharesFindPasteboard: Bool = false) {
    self.defaults = defaults
    self.sharesFindPasteboard = sharesFindPasteboard
    matchCase = defaults.bool(forKey: PreferenceKey.findMatchCase)
    wholeWord = defaults.bool(forKey: PreferenceKey.findWholeWord)
    regex = defaults.bool(forKey: PreferenceKey.findRegex)
  }

  var options: TextFind.Options {
    TextFind.Options(matchCase: matchCase, wholeWord: wholeWord, regex: regex)
  }

  /// The system's find pasteboard: what ⌘E in Safari or Xcode put there, and what a search
  /// here leaves for them.
  var findPasteboardString: String? {
    guard sharesFindPasteboard else { return nil }
    return NSPasteboard(name: .find).string(forType: .string)
  }

  func setFindPasteboard(_ string: String) {
    guard sharesFindPasteboard, !string.isEmpty, findPasteboardString != string else { return }
    let pasteboard = NSPasteboard(name: .find)
    pasteboard.clearContents()
    pasteboard.setString(string, forType: .string)
  }
}

/// What a find box shows and edits; its controller searches.
@Observable final class FindState {
  enum Field { case query, replacement }

  /// Whether the pane has a replace row at all: the editor does, the transcript does not.
  let canReplace: Bool
  /// A web page's find, WebKit's: it matches case or not, and says whether it found the text
  /// but not how many times, so the box has no count and no Whole Word or Regex.
  let isWeb: Bool
  let options: FindOptions
  var isPresented = false
  var query = ""
  var replacement = ""
  var showsReplace = false
  private(set) var count = 0
  private(set) var current: Int?
  /// Why the query finds nothing: a regular expression that does not compile.
  private(set) var failure: String?
  /// Bumped to put the keys in the query field, its text selected.
  private(set) var focusRequest = 0
  /// The field with the keys, as the box reports it: the key routing reads it.
  var focusedField: Field?

  init(canReplace: Bool, isWeb: Bool = false, options: FindOptions = .shared) {
    self.canReplace = canReplace
    self.isWeb = isWeb
    self.options = options
  }

  func requestFocus() { focusRequest += 1 }

  func show(replace: Bool) {
    isPresented = true
    if replace && canReplace { showsReplace = true }
    requestFocus()
  }

  func setResult(count: Int, current: Int?, failure: String? = nil) {
    if self.count != count { self.count = count }
    if self.current != current { self.current = current }
    if self.failure != failure { self.failure = failure }
  }

  var label: String {
    if failure != nil { return String(localized: "No results") }
    if query.isEmpty { return "" }
    if isWeb { return count == 0 ? String(localized: "No results") : "" }
    return TextFind.countLabel(current: current, count: count)
  }

  var find: TextFind { TextFind(query, options: options.options) }
}

/// What a find box asks of the pane it searches.
@MainActor protocol FindController: AnyObject {
  var state: FindState { get }
  func queryChanged()
  func next()
  func previous()
  func close()
  func replace()
  func replaceAll()
}

/// The colours a match is drawn in: every match softly, the current one strongly, as VS Code.
enum FindColors {
  static let match = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor.systemYellow.withAlphaComponent(0.28)
      : NSColor.systemYellow.withAlphaComponent(0.4)
  }
  static let current = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor.systemOrange.withAlphaComponent(0.6)
      : NSColor.systemOrange.withAlphaComponent(0.55)
  }
}

/// VS Code's find widget: a query with Match Case, Whole Word and Regular Expression, the
/// count, ↑ ↓ and ✕, and, in the editor, a replace row behind the chevron.
struct FindBar: View {
  let controller: any FindController
  @FocusState private var focus: FindState.Field?

  private var state: FindState { controller.state }

  var body: some View {
    @Bindable var state = state
    @Bindable var options = state.options
    HStack(alignment: .top, spacing: 4) {
      if state.canReplace {
        Button {
          state.showsReplace.toggle()
          if !state.showsReplace, focus == .replacement { focus = .query }
        } label: {
          Image(systemName: state.showsReplace ? "chevron.down" : "chevron.right")
            .frame(width: 12, height: state.showsReplace ? 50 : 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(state.showsReplace ? "Hide Replace" : "Show Replace (⌥⌘F)")
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 4) {
          field("Find", text: $state.query, field: .query, isInvalid: state.failure != nil) {
            toggle("textformat", "Match Case (⌥⌘C)", isOn: $options.matchCase)
            if !state.isWeb {
              toggle("character.textbox", "Match Whole Word (⌥⌘W)", isOn: $options.wholeWord)
              toggle("asterisk", "Use Regular Expression (⌥⌘R)", isOn: $options.regex)
            }
          }
          .help(state.failure ?? "")
          Text(state.label)
            .font(.caption.monospacedDigit())
            .foregroundStyle(state.count == 0 && !state.query.isEmpty ? .red : .secondary)
            .frame(minWidth: state.isWeb ? 0 : 70, alignment: .leading)
            .lineLimit(1)
            .accessibilityIdentifier("find.count")
          iconButton("arrow.up", "Previous Match (⇧⌘G)", disabled: state.count == 0) {
            controller.previous()
          }
          iconButton("arrow.down", "Next Match (⌘G)", disabled: state.count == 0) {
            controller.next()
          }
          iconButton("xmark", "Close (Esc)", disabled: false) { controller.close() }
        }
        if state.canReplace && state.showsReplace {
          HStack(spacing: 4) {
            field("Replace", text: $state.replacement, field: .replacement, isInvalid: false) {
              EmptyView()
            }
            iconButton("arrow.turn.down.right", "Replace (⇧⌘1)", disabled: state.count == 0) {
              controller.replace()
            }
            iconButton(
              "arrow.triangle.2.circlepath", "Replace All (⌥⌘Return)", disabled: state.count == 0
            ) {
              controller.replaceAll()
            }
            Spacer(minLength: 0)
          }
        }
      }
    }
    .padding(5)
    .chromePanel(cornerRadius: 10)
    // Narrower in a narrow pane, rather than running over what is beside it.
    .frame(maxWidth: 420)
    .padding(.leading, 12)
    .onChange(of: state.query) { controller.queryChanged() }
    .onChange(of: options.options) { controller.queryChanged() }
    .onChange(of: state.focusRequest, initial: true) {
      focus = .query
      // The field selects its text when it takes the keys from elsewhere, not when it has
      // them already: select it outright, so typing replaces the query.
      DispatchQueue.main.async {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor,
          focus == .query
        else { return }
        editor.selectAll(nil)
      }
    }
    .onChange(of: focus) { _, field in state.focusedField = field }
    .onDisappear { state.focusedField = nil }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("find")
  }

  private func field<Accessory: View>(
    _ prompt: LocalizedStringKey, text: Binding<String>, field: FindState.Field, isInvalid: Bool,
    @ViewBuilder accessory: () -> Accessory
  ) -> some View {
    HStack(spacing: 2) {
      TextField(prompt, text: text)
        .textFieldStyle(.plain)
        .focused($focus, equals: field)
        .onKeyPress(.escape) {
          controller.close()
          return .handled
        }
        .accessibilityIdentifier(field == .query ? "find.query" : "find.replacement")
      accessory()
    }
    .padding(.horizontal, 6)
    .frame(height: 22)
    .background(.background, in: RoundedRectangle(cornerRadius: 4))
    .overlay(
      RoundedRectangle(cornerRadius: 4)
        .strokeBorder(
          isInvalid
            ? Color.red : focus == field ? Color.accentColor : Color(nsColor: .separatorColor),
          lineWidth: focus == field || isInvalid ? 1.5 : 1)
    )
    .frame(minWidth: 110, idealWidth: 250, maxWidth: 250)
  }

  private func toggle(_ symbol: String, _ help: LocalizedStringKey, isOn: Binding<Bool>)
    -> some View
  {
    Button {
      isOn.wrappedValue.toggle()
    } label: {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .medium))
        .frame(width: 18, height: 16)
        .background(
          isOn.wrappedValue ? Color.accentColor.opacity(0.25) : .clear,
          in: RoundedRectangle(cornerRadius: 3)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 3)
            .strokeBorder(isOn.wrappedValue ? Color.accentColor : .clear)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(isOn.wrappedValue ? .primary : .secondary)
    .help(help)
    .accessibilityLabel(help)
    .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
  }

  private func iconButton(
    _ symbol: String, _ help: LocalizedStringKey, disabled: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .frame(width: 20, height: 20)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .disabled(disabled)
    .help(help)
    .accessibilityLabel(help)
  }
}

/// Ticks for the matches down the trailing edge of a scrolling view, as VS Code's overview
/// ruler marks them: `marks` are fractions of the document's height, 0 at the top.
struct FindMarkStrip: View {
  let marks: [Double]
  let current: Double?

  var body: some View {
    Canvas { context, size in
      let height = size.height
      for mark in marks {
        let y = (mark * height).rounded(.down)
        context.fill(
          Path(CGRect(x: 0, y: min(y, height - 2), width: size.width, height: 2)),
          with: .color(Color(nsColor: .systemYellow).opacity(0.85)))
      }
      if let current {
        let y = (current * height).rounded(.down)
        context.fill(
          Path(CGRect(x: 0, y: min(y, height - 3), width: size.width, height: 3)),
          with: .color(Color(nsColor: .systemOrange)))
      }
    }
    .frame(width: 6)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
