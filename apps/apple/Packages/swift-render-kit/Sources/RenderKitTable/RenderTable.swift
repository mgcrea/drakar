#if os(macOS)
  import AppKit
  import Metal
  import QuartzCore
  import RenderKitMetal
  import RenderKitText
  import SwiftUI

  public struct RenderColumn: Equatable, Sendable {
    public let title: String
    public let width: CGFloat
    public let trailing: Bool
    public init(_ title: String, width: CGFloat, trailing: Bool = false) {
      precondition(width >= 16 && width.isFinite)
      self.title = title
      self.width = width
      self.trailing = trailing
    }
  }

  private final class BodyDocument: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    weak var owner: RenderTableView?
    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      owner?.choose(at: convert(event.locationInWindow, from: nil).y)
    }
    override func keyDown(with event: NSEvent) {
      switch event.keyCode {
      case 125: owner?.step(1)
      case 126: owner?.step(-1)
      default: super.keyDown(with: event)
      }
    }
  }

  private final class Surface: NSView {
    let metal = CAMetalLayer()
    let renderer: GlyphRenderer?
    var onPresented: (@Sendable (CGRect, CFTimeInterval) -> Void)?
    var scene: [(TextLayout, CGPoint)] = []
    private(set) var submissions = 0
    private(set) var fallbacks = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
      let device = MTLCreateSystemDefaultDevice()
      renderer = device.flatMap { GlyphRenderer(device: $0) }
      super.init(frame: .zero)
      renderer?.reusesRowGeometry = true
      wantsLayer = true
      layerContentsRedrawPolicy = .onSetNeedsDisplay
      metal.device = device
      metal.pixelFormat = .bgra8Unorm
      metal.presentsWithTransaction = true
      metal.isOpaque = false
      metal.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
      layer?.addSublayer(metal)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let window, !bounds.isEmpty else { return }
      let scale = window.backingScaleFactor
      metal.frame = bounds
      metal.contentsScale = scale
      let size = CGSize(width: ceil(bounds.width * scale), height: ceil(bounds.height * scale))
      if metal.drawableSize != size { metal.drawableSize = size }
      let viewport = frame
      let notify: (@Sendable (CFTimeInterval) -> Void)? = onPresented.map { callback in
        { @Sendable time in callback(viewport, time) }
      }
      if let renderer, window.occlusionState.contains(.visible),
        let drawable = metal.nextDrawable(),
        renderer.present(scene, on: drawable, scale: scale, onPresented: notify)
      {
        submissions += 1
        // The transparent Metal layer can expose the previous CPU draw.
        if metal.isHidden { NSGraphicsContext.current?.cgContext.clear(bounds) }
        metal.isHidden = false
        return
      }
      metal.isHidden = true
      fallbacks += 1
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      context.clip(to: bounds)
      for (layout, point) in scene {
        context.saveGState()
        context.translateBy(x: point.x, y: point.y + layout.size.height)
        context.scaleBy(x: 1, y: -1)
        layout.draw(in: context)
        context.restoreGState()
      }
    }
  }

  /// Noninteractive text overlay for native row hosts. Coordinates are relative
  /// to the top left of the viewport. The host owns scrolling and selection.
  public final class RenderTextViewport: NSView {
    private let surface = Surface()
    public var submissions: Int { surface.submissions }
    public var fallbacks: Int { surface.fallbacks }
    public override var isFlipped: Bool { true }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = true
      surface.frame = bounds
      surface.autoresizingMask = [.width, .height]
      addSubview(surface)
    }

    required init?(coder: NSCoder) { nil }

    public override func layout() {
      super.layout()
      surface.frame = bounds
      surface.needsDisplay = true
    }

    /// One unwrapped layout per line. The viewport clips long lines.
    public func replaceLines(_ lines: [(NSAttributedString, CGPoint)]) {
      surface.scene = lines.map { (TextLayout($0.0, width: 0), $0.1) }
      surface.needsDisplay = true
    }
  }

  /// Experimental read-only table. Selection is a position in the current snapshot.
  public final class RenderTableView: NSView {
    public let scroll = NSScrollView()
    public private(set) var selectedRow: Int?
    public var onSelection: ((Int?) -> Void)?
    /// Optional Metal callback with the submitted document rect and drawable
    /// presentation time in seconds. Zero is not a valid presentation.
    /// Callbacks may run off-main and after removal.
    public var onPresented: (@Sendable (CGRect, CFTimeInterval) -> Void)? {
      get { surface.onPresented }
      set { surface.onPresented = newValue }
    }
    /// Benchmark only. Independent presentation can desynchronize AppKit overlays.
    /// Configure before attaching the view to a window.
    @_spi(LedgerBench) public func useIndependentPresentation() {
      precondition(window == nil)
      surface.metal.presentsWithTransaction = false
    }

    public var submissions: Int { surface.submissions }
    public var fallbacks: Int { surface.fallbacks }
    public var layoutCount: Int { cells.count }
    private let document = BodyDocument()
    private let surface = Surface()
    private let highlight = NSView()
    private let header = NSView()
    private var titles: [NSTextField] = []
    fileprivate var geometry: TableViewport
    private var columns: [RenderColumn]
    private var text: (Int, Int) -> String
    private struct Key: Hashable {
      let row: Int
      let column: Int
    }
    private var cells: [Key: TextLayout] = [:]
    private var lastRect = CGRect.null

    public init(
      rowCount: Int, columns: [RenderColumn], rowHeight: CGFloat = 26,
      text: @escaping (Int, Int) -> String
    ) {
      precondition(rowHeight >= 20)
      self.columns = columns
      self.text = text
      geometry = TableViewport(
        rowCount: rowCount, rowHeight: rowHeight, widths: columns.map(\.width))
      super.init(frame: .zero)
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.documentView = document
      document.owner = self
      document.addSubview(highlight)
      highlight.wantsLayer = true
      document.addSubview(surface)
      addSubview(scroll)
      addSubview(header)
      scroll.contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(refresh),
        name: NSView.boundsDidChangeNotification, object: scroll.contentView)
      reload(rowCount: rowCount, columns: columns, text: text)
    }

    required init?(coder: NSCoder) { nil }

    public func reload(rowCount: Int, columns: [RenderColumn], text: @escaping (Int, Int) -> String)
    {
      self.text = text
      self.columns = columns
      geometry = TableViewport(
        rowCount: rowCount, rowHeight: geometry.rowHeight, widths: columns.map(\.width))
      if let selectedRow, selectedRow >= rowCount { self.selectedRow = nil }
      titles.forEach { $0.removeFromSuperview() }
      titles = columns.map {
        let label = NSTextField(labelWithString: $0.title)
        label.alignment = $0.trailing ? .right : .left
        label.font = .systemFont(ofSize: 12, weight: .medium)
        header.addSubview(label)
        return label
      }
      cells.removeAll()
      lastRect = .null
      document.setFrameSize(geometry.size)
      needsLayout = true
    }

    public override func layout() {
      super.layout()
      let h = min(bounds.height, 26)
      header.frame = CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
      scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - h)
      refresh()
    }

    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      cells.removeAll()
      lastRect = .null
      needsLayout = true
    }

    /// Drop leading rows and append the same number, preserving fixed geometry.
    /// Keep a cached cell only if its entire row is unchanged at the new index.
    /// The selection follows the shift. Reconcile by ID if filtering also changed.
    public func shiftRows(by shift: Int, keep: (Int, Int) -> Bool,
                          text: @escaping (Int, Int) -> String) {
      precondition((0...geometry.rowCount).contains(shift))
      self.text = text
      if let selectedRow { select(selectedRow >= shift ? selectedRow - shift : nil) }
      var retained: [Key: TextLayout] = [:]
      for (key, layout) in cells where key.row >= shift {
        let row = key.row - shift
        if keep(key.row, row) { retained[Key(row: row, column: key.column)] = layout }
      }
      cells = retained
      lastRect = .null
      refresh()
    }

    public func select(_ row: Int?) {
      guard row != selectedRow, row.map({ (0..<geometry.rowCount).contains($0) }) ?? true else {
        return
      }
      selectedRow = row
      updateSelection()
    }

    private func updateSelection() {
      highlight.isHidden = selectedRow == nil
      if let selectedRow {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          highlight.layer?.backgroundColor =
            NSColor.controlAccentColor.withAlphaComponent(0.24).cgColor
        }
        highlight.frame = CGRect(
          x: 0, y: CGFloat(selectedRow) * geometry.rowHeight,
          width: geometry.size.width, height: geometry.rowHeight)
      }
    }

    fileprivate func choose(at y: CGFloat) {
      select(geometry.row(at: y))
      onSelection?(selectedRow)
    }

    fileprivate func step(_ delta: Int) {
      guard geometry.rowCount > 0 else { return }
      let row = min(geometry.rowCount - 1, max(0, (selectedRow ?? -1) + delta))
      select(row)
      onSelection?(row)
      document.scrollToVisible(highlight.frame)
    }

    @objc private func refresh() {
      let rect = scroll.contentView.bounds
      guard rect != lastRect, !rect.isEmpty else { return }
      let movedX = lastRect.isNull || rect.minX != lastRect.minX
      lastRect = rect
      if movedX {
        updateSelection()
        for (i, title) in titles.enumerated() {
          title.frame = CGRect(
            x: geometry.edges[i] - rect.minX + 6, y: 4, width: columns[i].width - 12, height: 18)
        }
      }
      let rows = geometry.rows(in: rect)
      let visibleColumns = geometry.columns(in: rect)
      if cells.count > max(512, rows.count * visibleColumns.count * 3) {
        cells = cells.filter { rows.contains($0.key.row) && visibleColumns.contains($0.key.column) }
      }
      var scene: [(TextLayout, CGPoint)] = []
      for row in rows {
        for col in visibleColumns {
          let key = Key(row: row, column: col)
          let column = columns[col]
          let available = column.width - 12
          if cells[key] == nil {
            cells[key] = label(text(row, col), width: available)
          }
          guard let layout = cells[key], let line = layout.lines.first else { continue }
          let x = geometry.edges[col] + 6 + (column.trailing ? available - line.width : 0)
          let y = CGFloat(row) * geometry.rowHeight + (geometry.rowHeight - layout.size.height) / 2
          scene.append((layout, CGPoint(x: x - rect.minX, y: y - rect.minY)))
        }
      }
      surface.frame = rect
      surface.scene = scene
      surface.needsDisplay = true
    }

    private func label(_ value: String, width: CGFloat) -> TextLayout {
      var color = CGColor(gray: 0, alpha: 1)
      effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.labelColor.cgColor }
      let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
      ]
      func make(_ s: String) -> TextLayout {
        TextLayout(NSAttributedString(string: s, attributes: attributes), width: 0)
      }
      let string = String(value.prefix(512)).components(separatedBy: .newlines).joined(
        separator: " ")
      let full = make(string)
      if full.size.width <= width && string.utf16.count == value.utf16.count { return full }
      var low = 0
      var high = string.count
      while low < high {
        let mid = (low + high + 1) / 2
        if make(String(string.prefix(mid)) + "…").size.width <= width {
          low = mid
        } else {
          high = mid - 1
        }
      }
      let result = make(String(string.prefix(low)) + "…")
      return result.size.width <= width ? result : make("")
    }
  }

  /// Advance revision when the data or formatting changes.
  public struct RenderTable: NSViewRepresentable {
    let rowCount: Int
    let columns: [RenderColumn]
    let revision: Int
    let text: (Int, Int) -> String
    @Binding var selection: Int?

    public init(
      rowCount: Int, columns: [RenderColumn], revision: Int, selection: Binding<Int?>,
      text: @escaping (Int, Int) -> String
    ) {
      self.rowCount = rowCount
      self.columns = columns
      self.revision = revision
      self._selection = selection
      self.text = text
    }

    public final class Coordinator { fileprivate var previous: (Int, Int, [RenderColumn])? }
    public func makeCoordinator() -> Coordinator { Coordinator() }
    public func makeNSView(context: Context) -> RenderTableView {
      RenderTableView(rowCount: rowCount, columns: columns, text: text)
    }
    public func updateNSView(_ view: RenderTableView, context: Context) {
      let next = (revision, rowCount, columns)
      if context.coordinator.previous.map({ $0 != next }) ?? true {
        view.reload(rowCount: rowCount, columns: columns, text: text)
        context.coordinator.previous = next
      }
      view.onSelection = { selection = $0 }
      if let invalid = selection, !(0..<rowCount).contains(invalid) {
        view.select(nil)
        Task { @MainActor [weak view] in
          if let view, view.geometry.rowCount <= invalid || invalid < 0, selection == invalid {
            selection = nil
          }
        }
      } else {
        view.select(selection)
      }
    }
  }
#endif
