import CoreGraphics
import DrakarKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Images in a tool's result")
struct ToolResultImageTests {
  /// A `width`×`height` PNG, one colour.
  private static func png(width: Int, height: Int) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private static func imageBlock(_ data: Data) -> String {
    #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(data.base64EncodedString())"}}"#
  }

  private static func images(inLine line: String) throws -> (ContentBlock, [ToolResultImage]) {
    guard case .user(let user) = try StreamMessage(line: Data(line.utf8)),
      let block = user.content.first,
      case .toolResult(_, _, _, let images) = block
    else { throw Failure.noToolResult }
    return (block, images)
  }

  private enum Failure: Error { case noToolResult }

  /// An MCP tool's picture as Claude Code writes it: the image, the line naming the copy it
  /// saved, then the tool's own text. The line goes; the copy is the image's file.
  @Test func takesTheSavedCopyAndDropsItsLine() throws {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "ToolResultImageTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bytes = try Self.png(width: 600, height: 636)
    let saved = folder.appending(path: "mcp-local-parcelle-blob.png")
    try bytes.write(to: saved)
    let line =
      #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":[\#(Self.imageBlock(bytes)),{"type":"text","text":"[Image: source: \#(saved.path)]"},{"type":"text","text":"{\"height_px\":636,\"width_px\":600}"}]}]}}"#
    let (block, images) = try Self.images(inLine: line)
    guard case .toolResult(_, let content, _, _) = block else { return }
    #expect(content == #"{"height_px":636,"width_px":600}"#)
    let image = try #require(images.first)
    #expect(images.count == 1)
    #expect(image.file?.path == saved.path)
    #expect(image.data == nil)
    #expect(image.pixelWidth == 600 && image.pixelHeight == 636)
    #expect(image.mediaType == "image/png")
    // A thumbnail no larger than its edge, of the image's shape.
    let source = try #require(CGImageSourceCreateWithData(image.thumbnail as CFData, nil))
    let thumbnail = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(thumbnail.height == 480 && thumbnail.width < 480)
  }

  /// A `Read` of a screenshot names no file: the image keeps its bytes to be opened.
  @Test func keepsTheBytesWithoutASavedCopy() throws {
    let bytes = try Self.png(width: 40, height: 20)
    let line =
      #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":[\#(Self.imageBlock(bytes))]}]}}"#
    let (block, images) = try Self.images(inLine: line)
    guard case .toolResult(_, let content, _, _) = block else { return }
    #expect(content.isEmpty)
    #expect(images.first?.file == nil)
    #expect(images.first?.data == bytes)
    #expect(images.first?.pixelWidth == 40)
  }

  /// A copy since deleted is no file to open: the bytes stay instead.
  @Test func keepsTheBytesWhenTheSavedCopyIsGone() throws {
    let bytes = try Self.png(width: 8, height: 8)
    let line =
      #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":[\#(Self.imageBlock(bytes)),{"type":"text","text":"[Image: source: /nonexistent/gone.png]"}]}]}}"#
    let (block, images) = try Self.images(inLine: line)
    guard case .toolResult(_, let content, _, _) = block else { return }
    #expect(content.isEmpty)
    #expect(images.first?.file == nil)
    #expect(images.first?.data == bytes)
  }

  /// A PDF's pages: the text first, then an image per page, in order.
  @Test func readsEveryPage() throws {
    let first = try Self.png(width: 10, height: 14)
    let second = try Self.png(width: 14, height: 10)
    let line =
      #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":[{"type":"text","text":"PDF pages extracted: 2 page(s)"},\#(Self.imageBlock(first)),\#(Self.imageBlock(second))]}]}}"#
    let (block, images) = try Self.images(inLine: line)
    guard case .toolResult(_, let content, _, _) = block else { return }
    #expect(content == "PDF pages extracted: 2 page(s)")
    #expect(images.map(\.pixelWidth) == [10, 14])
  }

  /// Bytes ImageIO cannot read are no image, and a line naming one the result does not hold
  /// stays as text.
  @Test func skipsWhatIsNoImage() throws {
    let line =
      #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"bm90IGFuIGltYWdl"}},{"type":"text","text":"[Image: source: /tmp/x.png]"}]}]}}"#
    let (block, images) = try Self.images(inLine: line)
    guard case .toolResult(_, let content, _, _) = block else { return }
    #expect(images.isEmpty)
    #expect(content == "[Image: source: /tmp/x.png]")
  }

  /// The translator hands the images on with the result.
  @Test func reachesTheTranscriptsResult() throws {
    let bytes = try Self.png(width: 12, height: 12)
    var translator = ClaudeTranslator()
    let message = try StreamMessage(
      line: Data(
        #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result","content":[\#(Self.imageBlock(bytes))]}]}}"#
          .utf8))
    let results = translator.translate(message, at: nil).compactMap {
      event -> Transcript.ToolResult? in
      if case .toolResult(_, let result) = event { return result }
      return nil
    }
    #expect(results.first?.images.count == 1)
  }
}
