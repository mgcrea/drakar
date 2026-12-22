#if os(macOS)
import AppKit
import SwiftUI

/// The SwiftUI environment around a canvas, handed to the rows it hosts: a hosting view
/// starts from an empty one.
@MainActor @Observable public final class HostedRowEnvironment {
  public private(set) var values = EnvironmentValues()
  @ObservationIgnored private var isSet = false
  /// Counts the changes, so a height measured under older values is measured again.
  @ObservationIgnored fileprivate(set) var serial = 0

  public init() {}

  /// For the first rows, made before the relay beside the canvas reports anything.
  public func seed(_ values: EnvironmentValues) {
    if !isSet { set(values) }
  }

  public func set(_ values: EnvironmentValues) {
    isSet = true
    serial += 1
    self.values = values
  }
}

/// Follows the environment without following the content. Put it beside the canvas, with
/// `.equatable()`: a canvas can be updated many times a second, and this view has no input
/// that changes, so SwiftUI updates it for the environment only.
public struct HostedRowEnvironmentRelay: NSViewRepresentable, Equatable {
  let environment: HostedRowEnvironment

  public init(environment: HostedRowEnvironment) { self.environment = environment }

  public nonisolated static func == (a: Self, b: Self) -> Bool { a.environment === b.environment }

  public final class Marker: NSView {
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  public func makeNSView(context: Context) -> Marker { Marker() }
  public func updateNSView(_ view: Marker, context: Context) {
    environment.set(context.environment)
  }
}

/// Asks for a row's own height. Anything lower is a frame to fill.
private let unbounded: CGFloat = 1_000_000

/// Fills the height it is given with its content at the top. The canvas learns a row's new
/// height a moment after the row has it; centered, the content would jump in between.
private struct TopAligned: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = natural(proposal.width, subviews)
    guard let height = proposal.height, height > 0, height < unbounded else { return size }
    return CGSize(width: size.width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
  }

  private func natural(_ width: CGFloat?, _ subviews: Subviews) -> CGSize {
    let size = subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    return CGSize(width: width ?? size.width, height: size.height)
  }
}

public struct HostedRowContent<Content: View>: View {
  /// What the row shows, for a test or a benchmark that walks the view tree.
  public let row: Content
  let environment: HostedRowEnvironment
  /// The environment's serial this was made for. A new one makes SwiftUI read the values again
  /// before a row off screen is measured.
  let serial: Int
  let resized: (CGFloat) -> Void

  public var body: some View {
    TopAligned {
      row
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          resized($0)
        }
    }
    .environment(\.isHostedRow, true)
    .environment(\.self, environment.values)
  }
}

/// A row the canvas does not draw itself: a SwiftUI view, in a hosting view the canvas places.
/// Its buttons, menus, selection and accessibility are SwiftUI's.
@MainActor public final class HostedRow<Inputs: Equatable, Content: View> {
  private let controller: NSHostingController<HostedRowContent<Content>>
  private let environment: HostedRowEnvironment
  private let content: (Inputs) -> Content
  public var view: NSView { controller.view }
  public private(set) var inputs: Inputs
  public private(set) var height: CGFloat = 0
  private var width: CGFloat = 0
  /// How many times the row was laid out for its height, for a test or a benchmark.
  public private(set) var measurements = 0
  /// Asks the canvas to lay out again. Set while the row is in it.
  var needsTiling: () -> Void = {}

  init(
    _ inputs: Inputs, environment: HostedRowEnvironment, content: @escaping (Inputs) -> Content
  ) {
    self.inputs = inputs
    self.environment = environment
    self.content = content
    controller = NSHostingController(
      rootView: HostedRowContent(
        row: content(inputs), environment: environment, serial: environment.serial,
        resized: { _ in }))
    // The canvas sets the frame. Without these the host adds constraints to the window, and
    // insets its content under the toolbar.
    controller.sizingOptions = []
    controller.safeAreaRegions = []
    controller.rootView = root()
  }

  private func root() -> HostedRowContent<Content> {
    HostedRowContent(
      row: content(inputs), environment: environment, serial: environment.serial,
      resized: { [weak self] in self?.resized($0) })
  }

  /// Returns the height at `width`, measuring only when something that could change it did.
  /// Call it from the canvas's measure closure.
  public func update(_ next: Inputs, width: CGFloat) -> CGFloat {
    let changed = next != inputs || controller.rootView.serial != environment.serial
    if changed {
      inputs = next
      controller.rootView = root()
    }
    if changed || width != self.width || height == 0
      // Coming back: what the rows share and observe may differ.
      || view.superview == nil
    {
      self.width = width
      measurements += 1
      height = ceil(controller.sizeThatFits(in: CGSize(width: width, height: unbounded)).height)
    }
    return height
  }

  private func resized(_ next: CGFloat) {
    let next = ceil(next)
    // Laid out at another width, before the canvas placed it.
    guard next > 0, abs(view.frame.width - width) < 0.5, abs(next - height) > 0.5 else { return }
    height = next
    // Reported from inside the row's own layout, which must finish first.
    RunLoop.main.perform(inModes: [.common]) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        // A row mounted ahead of the reader is stacked by its frame, which no pass sets.
        self.view.setFrameSize(NSSize(width: self.view.frame.width, height: self.height))
        self.needsTiling()
      }
    }
  }
}

/// The hosted rows of one canvas, on screen and recently off it.
///
/// `Inputs` is what a row shows: equal inputs leave the row alone. Closures don't compare, so
/// keep callbacks out of it, in an object `content` captures.
@MainActor public final class HostedRows<Inputs: Equatable, Content: View> {
  /// How many rows to keep past which those off screen are dropped, least recently shown first.
  public var limit = 64
  /// Shared with the relay beside the canvas. Set before the first row.
  public var environment = HostedRowEnvironment()
  /// Asks the canvas to lay out again, when a row's height changed by itself.
  public var needsTiling: () -> Void = {}
  /// A row to keep past the limit, for state only its view holds. Asked at each eviction.
  public var isKept: (String) -> Bool = { _ in false }
  private let content: (Inputs) -> Content
  private var rows: [String: HostedRow<Inputs, Content>] = [:]
  /// Oldest first.
  private var used: [String] = []
  /// Rows made since this was, for a test or a benchmark.
  public private(set) var made = 0
  public var count: Int { rows.count }

  /// `content` returns one view. It is no view builder: of several, only the first would show.
  public init(content: @escaping (Inputs) -> Content) { self.content = content }

  public func row(_ id: String, _ inputs: Inputs) -> HostedRow<Inputs, Content> {
    if let slot = used.lastIndex(of: id) { used.remove(at: slot) }
    used.append(id)
    if let row = rows[id] { return row }
    made += 1
    let row = HostedRow(inputs, environment: environment, content: content)
    row.needsTiling = { [weak self] in self?.needsTiling() }
    rows[id] = row
    evict(keeping: id)
    return row
  }

  /// Drops the rows no longer listed.
  public func keep(listed: (String) -> Bool) {
    for id in used where !listed(id) { drop(id) }
  }

  /// Drops the least recently shown past the limit. Rows on screen stay.
  private func evict(keeping new: String) {
    for id in used where id != new {
      guard rows.count > limit else { return }
      guard let row = rows[id], row.view.superview == nil, !isKept(id) else { continue }
      drop(id)
    }
  }

  private func drop(_ id: String) {
    rows.removeValue(forKey: id)
    used.removeAll { $0 == id }
  }
}
#endif
