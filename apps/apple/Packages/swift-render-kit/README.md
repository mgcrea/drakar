# RenderKit

Swift 6.3, macOS 26 and iOS 26. No external dependencies.

* RenderKitList maps unique stable IDs to variable-height rows on both platforms.
  It depends only on CoreGraphics. See [list benchmarks](Benchmarks/README.md#list-index).
* RenderKitTable provides a macOS-only experimental table for fixed-height text rows.
  Only TableViewport is available on iOS. See [ledger benchmarks](Benchmarks/README.md).
* RenderKitScroll scrolls rows of any height on macOS. See below.
* RenderKitText lays out NSAttributedString with Core Text. TextLayout uses point
  coordinates with the origin at bottom left for drawing and hit testing. Keep each
  layout on its own queue.
* RenderKitMetal takes those layouts and top-left origins in points. Keep one
  GlyphRenderer per Metal device. present(_:on:scale:) encodes all rows into a
  single transparent BGRA8Unorm drawable with one instanced draw. render(_:into:scale:)
  blocks for offscreen readback. The target must belong to the same device.

The renderer uses classic Metal for compatibility. It caches 3 horizontal phases in a
2048 × 2048 coverage page. Apple Color Emoji uses
a lazy 1024 × 1024 premultiplied RGBA page (4 MiB). When either page fills, the
renderer invalidates geometry and repacks the visible rows once into fresh pages.
Outstanding command buffers retain their textures. Fall back to TextLayout.draw(in:)
when submission returns false, including other color fonts, oversized glyphs and scenes
that cannot fit a fresh atlas. Use
Core Text attributes with explicit CGColor foreground colors and horizontal runs.
Backgrounds, underline, decorations, attachments and selection belong to the client.

Run `swift test` on a Mac with Metal for reference image, packing and geometry tests.

RenderKitDiagnostics provides opt-in, per-attempt RenderFrame records. Create one
before nextDrawable(), call acquired(), and pass it to GlyphRenderer.present
using frame:. The renderer records presentation and optionally forwards the
timestamp to onPresented. On Simulator the callback is unavailable. Frames
settle at GPU completion with presentation and drop status unset. Call fail("noDrawable") on acquisition failure. Keep the records
until sample.settled or a bounded timeout. A zero presentation timestamp is a
drop. Missing timing fields are unavailable. GPU execution and wall-clock spans
can overlap. The caller controls storage and export. No text is captured.

Set GlyphRenderer.reusesRowGeometry to opt into a separate per-layout cache for
vertical scrolling. It retains up to 256 weakly keyed rows and 2 MiB of glyph
array storage. A matching layout, scale and x position can reuse geometry across
fractional and integral y translations. Baselines are rounded again at the new
origin. Transient frames participate even when whole-viewport caching is off.
reusedRowCount reports hits on the last encode. Repacking or disabling clears
the row cache.

The CanvasBench SPI translatesViewport experiment requires row geometry reuse.
It keeps one additional immutable instance buffer (up to 4 MiB) and checks the
ordered layouts, scale, horizontal positions and baseline rounding before a
nonzero whole-pixel vertical translation. Pass cacheable: false for unrelated
surfaces. Disabling translation or replacing the atlas releases that viewport.

## RenderKitScroll

CanvasScrollView lays out and mounts only the rows near the viewport. A client passes
row IDs and a closure that returns a view and its height at a width:

    scroll.drawsAhead = true      // draw past the viewport, so most moves need no layout
    scroll.detachesRows = true    // keep Metal rows out of the view tree until needed
    scroll.spreadsMounts = true   // mount hosted rows one per frame, ahead of the reader
    rows.keep { listed.contains($0) }   // whenever ids changed: drops the views of rows gone
    scroll.apply(ids: ids, jump: nil) { i, width, old in
      let row = rows.row(ids[i], inputs[i])
      return (row.view, row.update(inputs[i], width: width))
    } visible: { _ in }

Set the three switches before the first apply, and maximumRowWidth (928), rowSpacing (14),
horizontalMargin and verticalMargin (16) where a transcript's column is not what you want.
Like a transcript, it opens at the last row unless given a jump, and follows new content at
the end until the reader scrolls up. followsEnd = false opens at the first row and never
follows. It keeps the row being read in place when heights change, and jumps to a row with
jump(to:).

With detachesRows, hitTest finds the document over a row that has not been clicked. Find the
row under a point with mountedRow(atDocumentY:), not by casting the view hit.

When ids lose their first rows, as a bounded log's do, the rows left keep their views, their
heights and their place under the reader. After any other change, rows from the first that
differs are laid out again, at the heights they had, and the first one in sight that is still
listed keeps its place: older rows can be loaded above the reader.

A row is either an AtlasRow, whose text all rows draw together in one Metal surface, or
any other NSView. HostedRows makes the second kind from SwiftUI views and keeps the last
64, plus those isKept answers for, whose state only their view holds. Hosted rows cost a few
milliseconds of main thread each to mount: give plain text an AtlasRow. One that takes over
splitsMountsOver (2 ms) to measure goes into the view tree on the next move, so that no frame
pays for both. Once mounted, a hosted row is cheap to scroll unless it holds an onHover, which
makes SwiftUI update the row at every move: use onRowHover(perform:) in hosted rows. An
NSTextView in one costs about as much and has no such way out. Selection, links and
accessibility of an AtlasRow belong to the client.

A hosted row starts from an empty SwiftUI environment. To give it the canvas's, share one
HostedRowEnvironment, where the canvas is an NSViewRepresentable:

    // makeNSView, before the first apply
    rows.environment = environment
    environment.seed(context.environment)
    rows.needsTiling = { [weak scroll] in scroll?.needsLayout = true }

    // beside the canvas, in the SwiftUI body
    HostedRowEnvironmentRelay(environment: environment).equatable()

Without equatable(), every update of the parent measures every row again. needsTiling lets a
row that changes height by itself move the ones below.

Benchmark switches are read from the environment under ScrollBenchmark.prefix.
The module started as Drakar's transcript canvas, whose docs/performance.md holds the
measurements behind each default.
