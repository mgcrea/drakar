import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import DrakarKit
import SwiftUI

/// What the composer's Remote Control button needs of the session.
struct RemoteControlControl {
  let state: RemoteControlState
  /// Why it can't be turned on now (`AgentSession.remoteControlRefusal`); nil when it can.
  let refusal: String?
  let set: (Bool) -> Void

  /// Off, only where Settings › Appearance asks for the button. Connecting or on, always: it
  /// holds the link and Turn Off, for a session `/remote-control` connected too.
  func isShown(whileOff: Bool) -> Bool { whileOff || state != .off }
}

/// Remote Control, on the composer's toolbar after Fork: connects the session to
/// claude.ai/code and the Claude app, so that it can be driven from a phone while it keeps
/// running here, in the session host once Drakar quits. Off, a click turns it on; on, the
/// pill shows it in the accent colour and opens the link: a QR code for the phone, Copy,
/// Open in Browser, Turn Off. `/remote-control` typed in the composer does the same. Turn Off
/// takes only once the process can be told, so it waits out a reconnect to the host.
struct RemoteControlButton: View {
  let control: RemoteControlControl
  /// The link's popover. Opens by itself as a connection asked for here comes up (from
  /// connecting to on), never for one already on when the session was replayed.
  @State private var showsLink = false

  var body: some View {
    Group {
      switch control.state {
      case .off:
        Button("Remote Control", systemImage: Self.symbol) { control.set(true) }
          .disabled(control.refusal != nil)
          .help(
            control.refusal
              ?? String(
                localized:
                  "Remote Control: continue this session from claude.ai or the Claude app (/remote-control)"
              ))
      case .connecting:
        Button {
          control.set(false)
        } label: {
          HStack(spacing: 4) {
            ProgressView().controlSize(.mini)
            Image(systemName: Self.symbol)
          }
        }
        .help("Connecting to claude.ai… Click to cancel.")
      case .on:
        Button("Remote Control", systemImage: Self.symbol) { showsLink.toggle() }
          .foregroundStyle(Color.accentColor)
          .help(
            "Remote Control is on: this session can be driven from claude.ai and the Claude app"
          )
      }
    }
    // On the Group, which stays, rather than on the on-button, which comes into being in the
    // same update that would present it.
    .popover(isPresented: $showsLink, arrowEdge: .bottom) {
      if let link = control.state.link {
        RemoteControlPopover(link: link) {
          showsLink = false
          control.set(false)
        }
      }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(PillButtonStyle(horizontalPadding: 4))
    .accessibilityIdentifier("composer.remoteControl")
    .onChange(of: control.state) { old, new in
      if new.link == nil {
        showsLink = false
      } else if old == .connecting {
        showsLink = true
      }
    }
  }

  static let symbol = "iphone.radiowaves.left.and.right"
}

/// The link of a session under Remote Control, for the phone or another Mac.
struct RemoteControlPopover: View {
  let link: RemoteControlLink
  let turnOff: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Remote Control is on")
        .font(.headline)
      Text(
        "Scan with your phone, or open the link, to continue this session in claude.ai or the Claude app. It keeps running on this Mac."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      if let code = QRCode.image(for: link.sessionURL.absoluteString) {
        Image(nsImage: code)
          .interpolation(.none)
          .resizable()
          .frame(width: 168, height: 168)
          .padding(8)
          .background(.white, in: RoundedRectangle(cornerRadius: 8))
          .frame(maxWidth: .infinity)
          .accessibilityLabel("QR code of the session's link")
      }
      Text(link.sessionURL.absoluteString)
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .textSelection(.enabled)
      HStack {
        Button("Copy Link") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(link.sessionURL.absoluteString, forType: .string)
        }
        Button("Open in Browser") { NSWorkspace.shared.open(link.sessionURL) }
        Spacer()
        Button("Turn Off", role: .destructive, action: turnOff)
      }
      .controlSize(.small)
    }
    .padding(14)
    .frame(width: 300)
  }
}

/// A QR code drawn on this Mac by Core Image: nothing leaves it.
enum QRCode {
  static func image(for text: String, scale: CGFloat = 8) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage?.transformed(by: .init(scaleX: scale, y: scale)) else {
      return nil
    }
    let rep = NSCIImageRep(ciImage: output)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}
