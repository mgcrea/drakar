# RenderKit

Swift 6.3, macOS 26 and iOS 26. No external dependencies.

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
timestamp to onPresented. Call fail("noDrawable") on acquisition failure. Keep the records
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
