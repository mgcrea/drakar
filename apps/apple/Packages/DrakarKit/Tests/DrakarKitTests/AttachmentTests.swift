import CoreGraphics
import DrakarKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Files and images sent with a prompt, as the extension sends them: an `image` block, a
/// `document` holding a PDF or a text file's text, ahead of the prompt's own text.
@Suite("Attachments")
struct AttachmentTests {

  private let folder: URL

  init() throws {
    folder = FileManager.default.temporaryDirectory.appending(
      path: "drakar-attach-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// A plain image, encoded as `type`.
  private func image(width: Int, height: Int, type: UTType = .png) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.86, green: 0.12, blue: 0.12, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let cgImage = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cgImage, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private func pixelSize(_ base64: String) throws -> (Int, Int) {
    let data = try #require(Data(base64Encoded: base64))
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let properties = try #require(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (
      properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
      properties[kCGImagePropertyPixelHeight] as? Int ?? 0
    )
  }

  private func write(_ data: Data, _ name: String) throws -> URL {
    let url = folder.appending(path: name)
    try data.write(to: url)
    return url
  }

  @Test func aSmallPNGGoesAsItIs() throws {
    let png = try image(width: 64, height: 64)
    let attachment = try Attachment.image(png, name: "red.png")
    #expect(attachment.kind == .image)
    #expect(attachment.preview.thumbnail != nil)
    #expect(
      attachment.block
        == .object([
          "type": .string("image"),
          "source": .object([
            "type": .string("base64"), "media_type": .string("image/png"),
            "data": .string(png.base64EncodedString()),
          ]),
        ]))
  }

  /// A Retina screenshot is cut down to 2000 pixels on its long edge.
  @Test func aLargeImageIsScaledDown() throws {
    let attachment = try Attachment.image(try image(width: 4000, height: 3000), name: nil)
    guard case .string(let data)? = attachment.block["source"]?["data"] else {
      Issue.record("no data")
      return
    }
    let (width, height) = try pixelSize(data)
    #expect(width == 2000)
    #expect(height == 1500)
  }

  /// What a screenshot copied to the clipboard holds: TIFF, which the API does not take.
  @Test func aTIFFBecomesAPNG() throws {
    let attachment = try Attachment.image(try image(width: 32, height: 32, type: .tiff), name: nil)
    #expect(attachment.block["source"]?["media_type"] == .string("image/png"))
  }

  /// A small screenshot from the clipboard is converted, never blown up to the limit.
  @Test func aSmallImageIsNotScaledUp() throws {
    let attachment = try Attachment.image(
      try image(width: 300, height: 200, type: .tiff), name: nil)
    guard case .string(let data)? = attachment.block["source"]?["data"] else {
      Issue.record("no data")
      return
    }
    let (width, height) = try pixelSize(data)
    #expect(width == 300)
    #expect(height == 200)
    let thumbnail = try #require(attachment.preview.thumbnail)
    let source = try #require(CGImageSourceCreateWithData(thumbnail as CFData, nil))
    let properties = try #require(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyPixelWidth] as? Int == 256)
    let tiny = try Attachment.image(try image(width: 16, height: 16), name: nil)
    let tinyThumbnail = try #require(tiny.preview.thumbnail)
    let tinySource = try #require(CGImageSourceCreateWithData(tinyThumbnail as CFData, nil))
    let tinyProperties = try #require(
      CGImageSourceCopyPropertiesAtIndex(tinySource, 0, nil) as? [CFString: Any])
    #expect(tinyProperties[kCGImagePropertyPixelWidth] as? Int == 16)
  }

  /// A print-ready CMYK JPEG is made RGB before it goes.
  @Test func aCMYKImageIsReencoded() throws {
    let context = try #require(
      CGContext(
        data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceCMYK(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.setFillColor(CGColor(genericCMYKCyan: 1, magenta: 0, yellow: 0, black: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    let cmyk = try #require(context.makeImage())
    CGImageDestinationAddImage(destination, cmyk, nil)
    #expect(CGImageDestinationFinalize(destination))
    let attachment = try Attachment.image(data as Data, name: "print.jpg")
    #expect(attachment.block["source"]?["media_type"] == .string("image/png"))
  }

  @Test func aTextFileGoesAsItsText() throws {
    let url = try write(Data("The secret word is ptarmigan.".utf8), "notes.txt")
    let attachment = try Attachment.file(at: url)
    #expect(attachment.kind == .text)
    #expect(attachment.preview.name == "notes.txt")
    #expect(attachment.preview.text == "The secret word is ptarmigan.")
    #expect(
      attachment.block
        == .object([
          "type": .string("document"), "title": .string("notes.txt"),
          "source": .object([
            "type": .string("text"), "media_type": .string("text/plain"),
            "data": .string("The secret word is ptarmigan."),
          ]),
        ]))
  }

  /// No extension, but text all the same.
  @Test func aMakefileIsText() throws {
    let url = try write(Data("build:\n\tswift build\n".utf8), "Makefile")
    #expect(try Attachment.file(at: url).kind == .text)
  }

  @Test func aPDFGoesAsADocument() throws {
    let pdf = Data("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".utf8)
    let attachment = try Attachment.file(at: try write(pdf, "spec.pdf"))
    #expect(attachment.kind == .pdf)
    #expect(
      attachment.block
        == .object([
          "type": .string("document"), "title": .string("spec.pdf"),
          "source": .object([
            "type": .string("base64"), "media_type": .string("application/pdf"),
            "data": .string(pdf.base64EncodedString()),
          ]),
        ]))
  }

  @Test func refusesWhatItCannotSend() throws {
    #expect(throws: AttachmentError.unsupported("blob.bin")) {
      try Attachment.file(at: try write(Data([0, 1, 2, 0, 255]), "blob.bin"))
    }
    #expect(throws: AttachmentError.empty("empty.txt")) {
      try Attachment.file(at: try write(Data(), "empty.txt"))
    }
    #expect(throws: AttachmentError.tooLarge("big.txt")) {
      try Attachment.file(at: try write(Data(repeating: 65, count: 1_100_000), "big.txt"))
    }
    #expect(AttachmentError.empty("empty.txt").message == "Empty file skipped: empty.txt")
  }

  /// Context, then attachments, then the text; a prompt of attachments alone has no text.
  @Test func goesAheadOfThePromptsText() throws {
    let image = try Attachment.image(try image(width: 8, height: 8), name: nil)
    let message = ClientMessage.prompt(
      "What is this?", context: ["<ide_selection>x</ide_selection>"], attachments: [image.block])
    let content = try #require(message.json["message"]?["content"]?.arrayValue)
    #expect(content.map { $0["type"]?.stringValue } == ["text", "image", "text"])
    #expect(content.last?["text"] == .string("What is this?"))
    let bare = ClientMessage.prompt("", attachments: [image.block])
    #expect(
      bare.json["message"]?["content"]?.arrayValue?.map { $0["type"]?.stringValue } == ["image"])
  }

  /// Codex and Antigravity get a text file inline; its text comes back without the tags,
  /// and other text is not an attachment.
  @Test func anInlineAttachmentReadsBack() {
    let preview = AttachmentPreview(
      inline: "<attachment name=\"review.md\">\n# Verdict\n\nsound\n</attachment>")
    #expect(preview?.name == "review.md")
    #expect(preview?.text == "# Verdict\n\nsound")
    #expect(AttachmentPreview(inline: "Look at this") == nil)
  }

  /// The captured transcript line: an image, a text document, then the prompt.
  @Test func historyShowsAPromptsAttachments() throws {
    let transcript = Transcript.history(lines: try Fixture.historyWithAttachments.lines)
    let prompt = try #require(transcript.entries.first { $0.isPromptEntry })
    #expect(prompt.attachments.map(\.kind) == [.image, .text])
    #expect(prompt.attachments.first?.thumbnail != nil)
    #expect(prompt.attachments.last?.name == "notes.txt")
    #expect(prompt.attachments.last?.text == "The secret word is ptarmigan.")
  }

  @Test func aLivePromptKeepsItsPreviews() throws {
    let image = try Attachment.image(try image(width: 8, height: 8), name: "dot.png")
    var transcript = Transcript()
    transcript.addPrompt("Look", attachments: [image.preview])
    #expect(transcript.entries.last?.attachments == [image.preview])
  }

  /// A text file sent mid-turn goes inline, as a text block that reads back as the file;
  /// images and PDFs go as they are.
  @Test func putsTextFilesInline() throws {
    let png = try image(width: 4, height: 4)
    let sent = [
      try Attachment.text("# Verdict\n\nsound", name: "review.md"),
      try Attachment.image(png, name: "a.png"),
    ]
    let inlined = Attachment.withTextInline(sent)
    #expect(inlined.count == 2)
    #expect(inlined[1] == sent[1])
    #expect(inlined[0].preview == sent[0].preview)
    #expect(inlined[0].block["type"]?.stringValue == "text")
    let text = try #require(inlined[0].block["text"]?.stringValue)
    #expect(text == "<attachment name=\"review.md\">\n# Verdict\n\nsound\n</attachment>")
    let back = AttachmentPreview(inline: text)
    #expect(back?.name == "review.md")
    #expect(back?.text == "# Verdict\n\nsound")
  }

  /// An image sent mid-turn is saved and named after it, as Claude Code names one that opens
  /// a turn; other attachments go as they are.
  @Test func notesWhereEachImageWasSaved() throws {
    let png = try image(width: 4, height: 4)
    let jpeg = try image(width: 4, height: 4, type: .jpeg)
    let sent = [
      try Attachment.image(png, name: "a.png"), try Attachment.text("notes", name: "n.txt"),
      try Attachment.image(jpeg, name: "b.jpg"),
    ]
    let directory = folder.appending(path: "queued", directoryHint: .isDirectory)
    let noted = Attachment.withSourceNotes(sent, savedIn: directory)
    #expect(noted.count == 5)
    #expect(noted[0] == sent[0])
    #expect(noted[2] == sent[1])
    #expect(noted[3] == sent[2])
    let first = directory.appending(path: "1.png").path
    let second = directory.appending(path: "2.jpeg").path
    #expect(noted[1].block["text"]?.stringValue == "[Image: source: \(first)]")
    #expect(noted[4].block["text"]?.stringValue == "[Image: source: \(second)]")
    #expect(FileManager.default.contents(atPath: first) == png)
    #expect(FileManager.default.contents(atPath: second) == jpeg)
  }
}

extension Transcript.Entry {
  fileprivate var isPromptEntry: Bool {
    if case .prompt = kind { return true }
    return false
  }
}
