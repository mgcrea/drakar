import CoreGraphics
import CoreText
import Foundation

/// Attributed text laid out by Core Text into a box of a given width.
///
/// Coordinates are those Core Text draws in: y up, origin at the bottom-left of a box of
/// `size`. `draw(in:)` draws there, and every hit-testing method takes and returns points and
/// rects in the same space. A caller working y down flips with `y' = size.height - y`.
///
/// Keep the layout and its Core Text objects on one queue.
public final class TextLayout {
  /// One laid-out line.
  public struct Line {
    public let line: CTLine
    /// The characters of the text this line holds, its trailing newline included.
    public let range: NSRange
    /// The baseline origin, in layout coordinates.
    public let origin: CGPoint
    public let ascent: CGFloat
    public let descent: CGFloat
    public let leading: CGFloat
    /// Typographic width, trailing whitespace included.
    public let width: CGFloat

    /// The line's box: from its descent to its ascent, across its typographic width.
    public var bounds: CGRect {
      CGRect(x: origin.x, y: origin.y - descent, width: width, height: ascent + descent)
    }
  }

  public let attributedString: NSAttributedString
  /// The width asked for. Infinite or non-positive means "no wrapping".
  public let width: CGFloat
  /// The box the text was laid out in: the asked width (or the text's own when unbounded),
  /// and the height of every line, rounded up to whole points.
  public let size: CGSize
  public let frame: CTFrame
  public let lines: [Line]

  public init(_ text: NSAttributedString, width: CGFloat) {
    let text = text.copy() as! NSAttributedString
    attributedString = text
    self.width = width

    let bounded = width.isFinite && width > 0
    let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
    let constraint = CGSize(
      width: bounded ? width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter, CFRange(location: 0, length: 0), nil, constraint, nil)

    let boxWidth = bounded ? width : max(0, ceil(suggested.width))
    var boxHeight = max(0, ceil(suggested.height))
    var frame = Self.makeFrame(framesetter, width: boxWidth, height: boxHeight)
    // The suggestion is occasionally a hair short and drops the last line: grow until all
    // of the text fits.
    var step: CGFloat = 1
    var attempts = 0
    while CTFrameGetVisibleStringRange(frame).length < text.length, attempts < 16 {
      boxHeight += step
      step *= 2
      attempts += 1
      frame = Self.makeFrame(framesetter, width: boxWidth, height: boxHeight)
    }
    self.frame = frame
    size = CGSize(width: boxWidth, height: boxHeight)

    let ctLines = CTFrameGetLines(frame) as! [CTLine]
    var origins = [CGPoint](repeating: .zero, count: ctLines.count)
    if !ctLines.isEmpty {
      CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
    }
    lines = zip(ctLines, origins).map { line, origin in
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      var leading: CGFloat = 0
      let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
      let range = CTLineGetStringRange(line)
      return Line(
        line: line, range: NSRange(location: range.location, length: range.length),
        origin: origin, ascent: ascent, descent: descent, leading: leading, width: width)
    }
  }

  private static func makeFrame(_ framesetter: CTFramesetter, width: CGFloat, height: CGFloat)
    -> CTFrame
  {
    let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil)
    return CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
  }

  /// Draws the text with its box at the context's origin, y up.
  public func draw(in context: CGContext) {
    context.saveGState()
    context.textMatrix = .identity
    CTFrameDraw(frame, context)
    context.restoreGState()
  }

  // MARK: - Hit testing

  /// The line nearest a height: the gap between two lines is split at its middle, and
  /// heights past the first or last line go to it. Nil only when there are no lines.
  public func lineIndex(atY y: CGFloat) -> Int? {
    guard !lines.isEmpty else { return nil }
    for index in lines.indices.dropLast() {
      let bottom = lines[index].origin.y - lines[index].descent
      let nextTop = lines[index + 1].origin.y + lines[index + 1].ascent
      if y >= (bottom + nextTop) / 2 { return index }
    }
    return lines.count - 1
  }

  /// The line holding a character index, the text's end belonging to the last line.
  public func lineIndex(forCharacterAt index: Int) -> Int? {
    guard !lines.isEmpty else { return nil }
    if index <= 0 { return 0 }
    for (lineIndex, line) in lines.enumerated() where index < NSMaxRange(line.range) {
      return lineIndex
    }
    return lines.count - 1
  }

  /// The caret position (insertion index) nearest a point, from 0 to the text's length.
  /// A point past a wrapped line's end goes before its trailing newline, never after it.
  public func characterIndex(at point: CGPoint) -> Int {
    guard let lineIndex = lineIndex(atY: point.y) else { return 0 }
    let line = lines[lineIndex]
    var index = CTLineGetStringIndexForPosition(
      line.line, CGPoint(x: point.x - line.origin.x, y: 0))
    if index == kCFNotFound { index = line.range.location }
    let lower = line.range.location
    var upper = NSMaxRange(line.range)
    if lineIndex < lines.count - 1 || endsWithNewline(line.range) {
      upper = max(lower, upper - trailingNewlineLength(line.range))
    }
    return min(max(index, lower), upper)
  }

  /// The character whose glyph box holds a point, or nil when the point is outside every
  /// line's box or on no character.
  public func characterIndexOfGlyph(at point: CGPoint) -> Int? {
    guard let lineIndex = lineIndex(atY: point.y) else { return nil }
    let line = lines[lineIndex]
    guard line.bounds.contains(point) else { return nil }
    let x = point.x - line.origin.x
    let runs = CTLineGetGlyphRuns(line.line) as! [CTRun]
    for run in runs {
      let count = CTRunGetGlyphCount(run)
      guard count > 0 else { continue }
      var positions = [CGPoint](repeating: .zero, count: count)
      var advances = [CGSize](repeating: .zero, count: count)
      var indices = [CFIndex](repeating: 0, count: count)
      CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
      CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
      CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
      for glyph in 0..<count {
        let start = positions[glyph].x
        let end = start + advances[glyph].width
        if x >= min(start, end), x < max(start, end) { return indices[glyph] }
      }
    }
    return nil
  }

  /// The caret for an insertion index: zero wide, as tall as its line, at the primary
  /// offset (the leading edge in the text's direction at that index).
  public func caretRect(forCharacterAt index: Int) -> CGRect {
    let index = min(max(index, 0), attributedString.length)
    guard let lineIndex = lineIndex(forCharacterAt: index) else {
      return CGRect(x: 0, y: size.height, width: 0, height: 0)
    }
    let line = lines[lineIndex]
    // The end of a text whose last character is a newline sits on an empty line below.
    if index == attributedString.length, index > 0, endsWithNewline(line.range),
      lineIndex == lines.count - 1
    {
      let height = line.ascent + line.descent + line.leading
      return CGRect(
        x: 0, y: line.origin.y - height - line.descent, width: 0,
        height: line.ascent + line.descent)
    }
    let x = CTLineGetOffsetForStringIndex(line.line, index, nil)
    return CGRect(
      x: line.origin.x + x, y: line.origin.y - line.descent, width: 0,
      height: line.ascent + line.descent)
  }

  /// The boxes covering a range of characters, one per line touched or more where
  /// bidirectional text splits it. Each spans its line's ascent and descent.
  public func selectionRects(for range: NSRange) -> [CGRect] {
    guard range.location >= 0, range.location < attributedString.length,
      range.length > 0, range.length <= attributedString.length - range.location
    else { return [] }
    var rects: [CGRect] = []
    for line in lines {
      let lower = max(range.location, line.range.location)
      let upper = min(NSMaxRange(range), NSMaxRange(line.range))
      guard lower < upper else { continue }
      let y = line.origin.y - line.descent
      let height = line.ascent + line.descent
      let runs = CTLineGetGlyphRuns(line.line) as! [CTRun]
      var spans: [(CGFloat, CGFloat)] = []
      for run in runs {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else { continue }
        var positions = [CGPoint](repeating: .zero, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        var indices = [CFIndex](repeating: 0, count: count)
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
        // Select the whole cluster if the range starts inside a ligature. Logical
        // string indices can run backwards or repeat within a shaped run.
        let logical = Set(indices).sorted()
        let runRange = CTRunGetStringRange(run)
        let ends = Dictionary(
          uniqueKeysWithValues:
            zip(logical, logical.dropFirst() + [runRange.location + runRange.length]))
        for glyph in 0..<count where indices[glyph] < upper && (ends[indices[glyph]] ?? 0) > lower {
          let start = positions[glyph].x
          let end = start + advances[glyph].width
          spans.append((min(start, end), max(start, end)))
        }
      }
      // Join touching spans, so a left-to-right selection is one box per line.
      spans.sort { $0.0 < $1.0 }
      var merged: [(CGFloat, CGFloat)] = []
      for span in spans {
        if let last = merged.last, span.0 <= last.1 + 0.5 {
          merged[merged.count - 1].1 = max(last.1, span.1)
        } else {
          merged.append(span)
        }
      }
      if merged.isEmpty {
        // Only a newline or nothing drawable selected: a sliver at the line's end.
        let x = CTLineGetOffsetForStringIndex(line.line, lower, nil)
        rects.append(CGRect(x: line.origin.x + x, y: y, width: 0, height: height))
      }
      for span in merged {
        rects.append(
          CGRect(x: line.origin.x + span.0, y: y, width: span.1 - span.0, height: height))
      }
    }
    return rects
  }

  // MARK: - Newlines

  private func trailingNewlineLength(_ range: NSRange) -> Int {
    guard range.length > 0 else { return 0 }
    let string = attributedString.string as NSString
    let last = string.character(at: NSMaxRange(range) - 1)
    guard Self.isNewline(last) else { return 0 }
    if last == 0x0A, range.length > 1, string.character(at: NSMaxRange(range) - 2) == 0x0D {
      return 2
    }
    return 1
  }

  private func endsWithNewline(_ range: NSRange) -> Bool {
    trailingNewlineLength(range) > 0
  }

  private static func isNewline(_ unit: unichar) -> Bool {
    switch unit {
    case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: true
    default: false
    }
  }
}
