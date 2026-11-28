import AppKit
import DrakarKit
import QuickLook
import SwiftUI

/// The images a tool's result holds: a row of thumbnails under a closed card's header, the
/// images themselves in an open card. A click opens one in Quick Look, where the arrow keys
/// go through the rest; the context menu opens, reveals or copies it, and it drags out as a
/// file.
struct ToolResultImagesView: View {
  let images: [ToolResultImage]
  let callID: String
  /// An open card's: each image as wide as the card allows, up to its own size.
  var isLarge = false

  @State private var previewed: URL?
  @State private var previewURLs: [URL] = []

  static let thumbnailHeight: CGFloat = 120
  static let thumbnailMaxWidth: CGFloat = 320
  static let largeMaxHeight: CGFloat = 400

  var body: some View {
    Group {
      if isLarge {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
            tile(image, index: index)
          }
        }
      } else {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
              tile(image, index: index)
            }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: Self.thumbnailHeight)
      }
    }
    .quickLookPreview($previewed, in: previewURLs)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tool.\(callID).images")
  }

  private func tile(_ image: ToolResultImage, index: Int) -> some View {
    Button {
      open(image)
    } label: {
      ToolResultImageTile(image: image, isLarge: isLarge)
    }
    .buttonStyle(.plain)
    .help(Self.caption(image))
    .accessibilityLabel(Self.caption(image))
    .accessibilityIdentifier("tool.\(callID).image.\(index)")
    .onDrag {
      ToolImageStore.url(for: image).flatMap(NSItemProvider.init(contentsOf:)) ?? NSItemProvider()
    }
    .contextMenu {
      Button("Quick Look") { open(image) }
      Button("Open in Preview") { ToolImageStore.openInPreview(image) }
      if let file = image.file {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
      }
      Divider()
      Button("Copy Image") { ToolImageStore.copy(image) }
    }
  }

  /// "Image, 600 × 636".
  static func caption(_ image: ToolResultImage) -> String {
    String(localized: "Image, \(image.pixelWidth) × \(image.pixelHeight)")
  }

  /// Quick Look on this image, with the card's others a press of an arrow away.
  private func open(_ image: ToolResultImage) {
    previewURLs = images.compactMap(ToolImageStore.url(for:))
    previewed = ToolImageStore.url(for: image)
  }
}

/// One image: its thumbnail in a row, or the image itself in an open card, drawn from the
/// file or the bytes once it is on screen.
private struct ToolResultImageTile: View {
  let image: ToolResultImage
  let isLarge: Bool

  @State private var full: NSImage?

  private var aspect: CGFloat {
    guard image.pixelWidth > 0, image.pixelHeight > 0 else { return 1 }
    return CGFloat(image.pixelWidth) / CGFloat(image.pixelHeight)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 6)
    Group {
      if let picture = (isLarge ? full : nil) ?? ToolImageStore.thumbnail(for: image) {
        Image(nsImage: picture).resizable()
      } else {
        Image(systemName: "photo").foregroundStyle(.secondary)
      }
    }
    .modifier(TileFrame(isLarge: isLarge, aspect: aspect, image: image))
    .clipShape(shape)
    .overlay(shape.strokeBorder(.separator))
    .contentShape(shape)
    .task(id: isLarge ? image.id : nil) {
      guard isLarge, full == nil else { return }
      full = ToolImageStore.fullImage(for: image)
    }
  }
}

/// A thumbnail at the row's height, a panorama cropped to its widest; an open card's image
/// fitted to the card, never past one point a pixel or the tallest an image may be.
private struct TileFrame: ViewModifier {
  let isLarge: Bool
  let aspect: CGFloat
  let image: ToolResultImage

  func body(content: Content) -> some View {
    if isLarge {
      let height = min(ToolResultImagesView.largeMaxHeight, CGFloat(max(image.pixelHeight, 1)))
      content
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxWidth: min(CGFloat(max(image.pixelWidth, 1)), height * aspect))
    } else {
      let height = ToolResultImagesView.thumbnailHeight
      content
        .scaledToFill()
        .frame(width: min(height * aspect, ToolResultImagesView.thumbnailMaxWidth), height: height)
    }
  }
}

/// Where the images' pictures and files come from: a decoded thumbnail kept per image, and
/// for an image the CLI saved no copy of, its bytes written once to a temporary file, which
/// Quick Look, Preview and a drag need.
@MainActor
enum ToolImageStore {
  private static let thumbnails = NSCache<NSString, NSImage>()
  private static let written = NSCache<NSString, NSURL>()

  static func thumbnail(for image: ToolResultImage) -> NSImage? {
    let key = image.id.uuidString as NSString
    if let cached = thumbnails.object(forKey: key) { return cached }
    guard let picture = NSImage(data: image.thumbnail) else { return nil }
    thumbnails.setObject(picture, forKey: key)
    return picture
  }

  static func fullImage(for image: ToolResultImage) -> NSImage? {
    if let file = image.file { return NSImage(contentsOf: file) }
    return image.data.flatMap(NSImage.init(data:))
  }

  /// The saved copy, or the bytes in a file of their own under the temporary folder.
  static func url(for image: ToolResultImage) -> URL? {
    if let file = image.file { return file }
    guard let data = image.data else { return nil }
    let key = image.id.uuidString as NSString
    if let url = written.object(forKey: key) as URL?,
      FileManager.default.fileExists(atPath: url.path)
    {
      return url
    }
    let folder = FileManager.default.temporaryDirectory
      .appending(path: "Tool Images", directoryHint: .isDirectory)
      .appending(path: image.id.uuidString, directoryHint: .isDirectory)
    let url = folder.appending(path: "Image.\(image.fileExtension)")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    } catch {
      return nil
    }
    written.setObject(url as NSURL, forKey: key)
    return url
  }

  static func openInPreview(_ image: ToolResultImage) {
    guard let url = url(for: image) else { return }
    if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview")
    {
      NSWorkspace.shared.open(
        [url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    } else {
      NSWorkspace.shared.open(url)
    }
  }

  static func copy(_ image: ToolResultImage) {
    guard let picture = fullImage(for: image) else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([picture])
  }
}
