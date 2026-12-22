import AppKit
import RenderKitScroll
import SwiftUI

/// The atlas transcript's working row. Animation changes only the small label,
/// never the geometry of the transcript or its scroll position.
@MainActor
final class CanvasWorkingIndicator: NSView {
  let agent: AgentKind
  private let style: WorkingIndicator.Style
  private let label = AtlasLabel(frame: .zero)
  private let gradient = CAGradientLayer()
  private let maskText = CATextLayer()
  private let glyphFont = NSFont.monospacedSystemFont(ofSize: 18, weight: .regular)
  private let textFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
  private var animation: Task<Void, Never>?
  private var verb: String
  private var shown = String(repeating: " ", count: WorkingIndicator.width)
  private var cursor = 0
  private var change = 0
  private var nextVerb = Date.now.addingTimeInterval(2)
  private var nextCharacter = Date.distantPast
  private var nextGlyph = Date.distantPast
  private var glyph = ""
  var status: String? {
    didSet {
      guard status != oldValue else { return }
      setAccessibilityLabel(status ?? "Working")
      cursor = 0
      nextCharacter = .distantPast
      animation?.cancel()
      animation = nil
      updateActivity()
    }
  }
  private var windowVisible = false
  var inViewport = false { didSet { updateActivity() } }
  var isAnimating: Bool { animation != nil }

  init(agent: AgentKind) {
    self.agent = agent
    style = WorkingIndicator.style(for: agent)
    verb = style.verbs.randomElement() ?? "Working"
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel("Working")
    addSubview(label)
    if agent == .agy {
      label.wantsLayer = true
      gradient.colors = WorkingIndicator.agyColors.map { NSColor($0).cgColor }
      gradient.startPoint = CGPoint(x: 0, y: 0)
      gradient.endPoint = CGPoint(x: 1, y: 1)
      maskText.font = glyphFont
      maskText.fontSize = glyphFont.pointSize
      maskText.alignmentMode = .center
      gradient.mask = maskText
      label.layer?.addSublayer(gradient)
    }
  }

  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    let width = min(240, bounds.width)
    label.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
    label.layoutSubtreeIfNeeded()
    updateGradient()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    if let window {
      center.addObserver(
        self, selector: #selector(occlusionChanged),
        name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }
    occlusionChanged()
  }

  @objc private func occlusionChanged() {
    setWindowVisible(window?.occlusionState.contains(.visible) == true)
  }

  func setWindowVisible(_ visible: Bool) {
    windowVisible = visible
    updateActivity()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updateActivity()
  }
  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateActivity()
  }

  private func updateActivity() {
    guard inViewport, windowVisible, window != nil, !isHiddenOrHasHiddenAncestor else {
      animation?.cancel()
      animation = nil
      return
    }
    guard animation == nil else { return }
    let delay = advance(at: .now)
    animation = Task { [weak self] in
      var interval = delay
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        guard let self, !Task.isCancelled else { return }
        interval = self.advance(at: .now)
      }
    }
  }

  @discardableResult
  func advance(at now: Date) -> TimeInterval {
    if now >= nextVerb {
      if let next = style.nextVerb(after: verb) {
        verb = next
        if status == nil {
          cursor = 0
          nextCharacter = now
        }
        nextVerb = now.addingTimeInterval(change == 0 ? 3 : 5)
        change += 1
      } else {
        nextVerb = .distantFuture
      }
    }
    if now >= nextCharacter {
      let target = (status ?? verb) + "..."
      shown = WorkingIndicator.step(shown: shown, target: target, cursor: cursor)
      cursor += 1
      nextCharacter =
        cursor < max(WorkingIndicator.width, target.count) + 3
        ? now.addingTimeInterval(0.04) : .distantFuture
    }
    if now >= nextGlyph {
      glyph = style.frame(at: now)
      nextGlyph = now.addingTimeInterval(style.frameInterval)
    }
    let color: NSColor
    switch agent {
    case .claude: color = NSColor(WorkingIndicator.claudeClay)
    case .codex: color = NSColor(WorkingIndicator.codexEmerald)
    case .grok, .agy: color = .labelColor
    }
    let icon = NSAttributedString(
      string: glyph, attributes: [.font: glyphFont, .foregroundColor: color])
    let text = NSAttributedString(
      string: shown, attributes: [.font: textFont, .foregroundColor: NSColor.labelColor])
    label.update(icon: agent == .agy ? nil : icon, text: text)
    updateGradient()
    return max(0.001, min(nextVerb, nextCharacter, nextGlyph).timeIntervalSince(now))
  }

  // The atlas stores one solid colour per glyph. Mask just the gradient sparkle.
  private func updateGradient() {
    guard agent == .agy else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradient.frame = label.iconRect
    maskText.contentsScale = window?.backingScaleFactor ?? 1
    maskText.frame = gradient.bounds.insetBy(dx: 0, dy: 3)
    maskText.string = glyph
    CATransaction.commit()
  }
}
