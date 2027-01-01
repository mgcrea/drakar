import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image in a tool's result: an MCP tool's picture, a `Read` of an image, a PDF's pages.
/// Claude Code puts the image in the result as a base64 `image` block and, for an MCP tool's,
/// also saves it under the session's `tool-results` folder and names that file in a text block
/// of its own, `[Image: source: <path>]`, which the transcript shows as the image instead.
public struct ToolResultImage: Sendable, Identifiable {
  /// Made when the result is read: two reads of one result are two images to SwiftUI, which
  /// is all equality needs, and it keeps comparing transcripts off the bytes.
  public let id = UUID()
  /// PNG, at most `thumbnailEdge` pixels on the long edge, upright.
  public let thumbnail: Data
  public let pixelWidth: Int
  public let pixelHeight: Int
  /// `image/jpeg`, `image/png`…
  public let mediaType: String
  /// The file the CLI saved it to, when it names one that is there.
  public let file: URL?
  /// The image's own bytes, kept only when there is no file to open. Out of the app's memory,
  /// as the thumbnail is (`FileBackedData`).
  public let data: Data?

  static let thumbnailEdge = 480
  static let sourcePrefix = "[Image: source: "

  public init(
    thumbnail: Data, pixelWidth: Int, pixelHeight: Int, mediaType: String, file: URL?,
    data: Data?
  ) {
    self.thumbnail = thumbnail
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.mediaType = mediaType
    self.file = file
    self.data = data
  }

  /// A file extension for `data` written out to be opened.
  public var fileExtension: String {
    UTType(mimeType: mediaType)?.preferredFilenameExtension ?? "png"
  }

  /// The images in a tool result's content blocks and the text left once the lines naming
  /// their files are taken out. An image block is Claude's `{"type":"image","source":
  /// {"type":"base64","media_type","data"}}` or MCP's and ACP's `{"type":"image","mimeType",
  /// "data"}`; the n-th `[Image: source: …]` line names the n-th image's file.
  static func split(_ blocks: [JSONValue]) -> (images: [ToolResultImage], text: String) {
    var imageBlocks: [JSONValue] = []
    var files: [(url: URL, line: String)] = []
    var texts: [String] = []
    for block in blocks {
      switch block["type"]?.stringValue {
      case "image":
        imageBlocks.append(block)
      case "text":
        guard let text = block["text"]?.stringValue else { continue }
        if let file = sourceFile(in: text) {
          files.append((file, text))
        } else {
          texts.append(text)
        }
      default:
        continue
      }
    }
    // A line naming no image the result holds stays as text.
    texts += files.dropFirst(imageBlocks.count).map(\.line)
    var images: [ToolResultImage] = []
    for (index, block) in imageBlocks.enumerated() {
      let named = index < files.count ? files[index] : nil
      let file = named.flatMap {
        FileManager.default.fileExists(atPath: $0.url.path) ? $0.url : nil
      }
      if let (bytes, mediaType) = bytes(of: block),
        let image = ToolResultImage(bytes, mediaType: mediaType, file: file)
      {
        images.append(image)
      } else if let named {
        // Nor does one naming an image that cannot be read.
        texts.append(named.line)
      }
    }
    return (images, texts.joined(separator: "\n"))
  }

  /// Nil when ImageIO cannot read the bytes.
  init?(_ bytes: Data, mediaType: String, file: URL?) {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      CGImageSourceGetCount(source) > 0
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Self.thumbnailEdge,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let png = Self.png(image)
    else { return nil }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    var width = properties?[kCGImagePropertyPixelWidth] as? Int ?? image.width
    var height = properties?[kCGImagePropertyPixelHeight] as? Int ?? image.height
    // Turned upright, as the thumbnail is.
    if let orientation = properties?[kCGImagePropertyOrientation] as? Int, orientation >= 5 {
      swap(&width, &height)
    }
    let parts = FileBackedData.parts(file == nil ? [png, bytes] : [png])
    self.init(
      thumbnail: parts[0], pixelWidth: width, pixelHeight: height, mediaType: mediaType,
      file: file, data: file == nil ? parts[1] : nil)
  }

  private static func bytes(of block: JSONValue) -> (Data, String)? {
    let source = block["source"]
    let base64: String?
    let mediaType: String?
    if let source, source["type"]?.stringValue == "base64" {
      base64 = source["data"]?.stringValue
      mediaType = source["media_type"]?.stringValue
    } else {
      base64 = block["data"]?.stringValue
      mediaType = block["mimeType"]?.stringValue
    }
    guard let base64, let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
    else { return nil }
    return (data, mediaType ?? "image/png")
  }

  /// The path in a `[Image: source: <path>]` text block, alone in it.
  static func sourceFile(in text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix(sourcePrefix), trimmed.hasSuffix("]") else { return nil }
    let path = trimmed.dropFirst(sourcePrefix.count).dropLast()
    guard path.hasPrefix("/"), !path.contains("\n") else { return nil }
    return URL(filePath: String(path))
  }

  private static func png(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }
}

extension ToolResultImage: Equatable {
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}
