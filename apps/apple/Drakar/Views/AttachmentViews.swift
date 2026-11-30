import DrakarKit
import SwiftUI

/// An attachment at a glance: an image's thumbnail, or a document's icon and name.
struct AttachmentBadge: View {
  let preview: AttachmentPreview
  var size: CGFloat = 28

  var body: some View {
    switch preview.kind {
    case .image:
      Group {
        if let data = preview.thumbnail, let image = NSImage(data: data) {
          Image(nsImage: image)
            .resizable()
            .scaledToFill()
        } else {
          Image(systemName: "photo").foregroundStyle(.secondary)
        }
      }
      .frame(width: size, height: size)
      .clipShape(RoundedRectangle(cornerRadius: 4))
      .help(preview.name ?? String(localized: "Image"))
      .accessibilityLabel(preview.name ?? String(localized: "Image"))
    case .pdf, .text:
      Label(
        preview.name ?? String(localized: "Document"),
        systemImage: preview.kind == .pdf ? "doc.richtext" : "doc.plaintext"
      )
      .font(.caption)
      .lineLimit(1)
      .padding(.horizontal, 4)
    }
  }
}

/// A prompt's attachments, in a row above its text. A text document whose text came back
/// with the prompt opens to be read.
struct AttachmentRow: View {
  let previews: [AttachmentPreview]
  var size: CGFloat = 64
  @State private var reading: Reading?

  private struct Reading: Identifiable {
    let id = UUID()
    let preview: AttachmentPreview
  }

  var body: some View {
    HStack(spacing: 6) {
      ForEach(Array(previews.enumerated()), id: \.offset) { _, preview in
        if preview.kind == .text, preview.text != nil {
          Button {
            reading = Reading(preview: preview)
          } label: {
            chip(preview)
          }
          .buttonStyle(.plain)
          .help(String(localized: "Read \(preview.name ?? String(localized: "Document"))"))
          .pointerStyle(.link)
        } else {
          chip(preview)
        }
      }
    }
    .accessibilityIdentifier("prompt.attachments")
    .sheet(item: $reading) { reading in
      AttachmentReader(preview: reading.preview)
    }
  }

  private func chip(_ preview: AttachmentPreview) -> some View {
    AttachmentBadge(preview: preview, size: size)
      .padding(preview.kind == .image ? 0 : 4)
      .background(
        preview.kind == .image
          ? AnyShapeStyle(.clear) : AnyShapeStyle(.quaternary.opacity(0.6)),
        in: RoundedRectangle(cornerRadius: 6)
      )
      .contentShape(RoundedRectangle(cornerRadius: 6))
  }
}

/// A text attachment read in a sheet: Markdown rendered as the transcript renders it,
/// anything else as it was sent.
struct AttachmentReader: View {
  let preview: AttachmentPreview
  @Environment(\.dismiss) private var dismiss

  private var text: String { preview.text ?? "" }
  private var name: String { preview.name ?? String(localized: "Document") }
  private var isMarkdown: Bool {
    ["md", "markdown"].contains(URL(filePath: name).pathExtension.lowercased())
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(name, systemImage: "doc.plaintext")
          .font(.headline)
          .lineLimit(1)
        Spacer()
        Button("Copy", systemImage: "doc.on.doc") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
        }
        Button("Done") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
      .padding(12)
      Divider()
      ScrollView {
        Group {
          if isMarkdown {
            MarkdownView(text: text)
          } else {
            Text(text)
              .font(.system(.body, design: .monospaced))
              .textSelection(.enabled)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
      }
    }
    .frame(minWidth: 560, idealWidth: 720, minHeight: 400, idealHeight: 640)
    // The transcript's find marks are the prompt's, not this document's.
    .environment(\.transcriptFindMarks, nil)
    .accessibilityIdentifier("attachment.reader")
  }
}
