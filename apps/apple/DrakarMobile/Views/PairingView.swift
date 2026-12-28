import SwiftUI
import Vision
import VisionKit

/// The first screen: scan the code Settings › iPhone shows on the Mac, or look around
/// without one.
struct PairingView: View {
  @Environment(AppModel.self) private var model
  @State private var scanning = false

  var body: some View {
    VStack(spacing: 24) {
      Spacer()
      Image(systemName: "macbook.and.iphone")
        .font(.system(size: 64))
        .foregroundStyle(.tint)
      Text("Pair with your Mac")
        .font(.largeTitle.bold())
      Text(
        "On your Mac, open Drakar's Settings › iPhone and choose Pair iPhone. Then scan the code it shows."
      )
      .multilineTextAlignment(.center)
      .foregroundStyle(.secondary)
      if model.isPairing {
        ProgressView("Pairing…")
        Button("Cancel", role: .cancel) { model.cancelPairing() }
      } else {
        Button {
          scanning = true
        } label: {
          Label("Scan the Code", systemImage: "qrcode.viewfinder")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!DataScannerViewController.isSupported)
      }
      if let error = model.pairingError {
        Text(error)
          .font(.callout)
          .foregroundStyle(.red)
          .multilineTextAlignment(.center)
      }
      Spacer()
      Button("Try Without a Mac") { model.startDemo() }
        .font(.callout)
      Text("Drakar for iPhone needs Drakar on a Mac. Without one, it shows a sample.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ground)
    .sheet(isPresented: $scanning) {
      CodeScanner { url in
        scanning = false
        Task { await model.pair(with: url) }
      }
      .ignoresSafeArea()
    }
  }
}

/// VisionKit's scanner, set to QR codes, handing back the first `drakar://` one it reads.
struct CodeScanner: UIViewControllerRepresentable {
  let found: (URL) -> Void

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
      isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    try? scanner.startScanning()
    return scanner
  }

  func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

  func makeCoordinator() -> Coordinator { Coordinator(found: found) }

  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let found: (URL) -> Void
    private var done = false

    init(found: @escaping (URL) -> Void) { self.found = found }

    func dataScanner(
      _ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for case .barcode(let code) in items {
        guard !done, let text = code.payloadStringValue, let url = URL(string: text),
          url.scheme == "drakar"
        else { continue }
        done = true
        scanner.stopScanning()
        found(url)
      }
    }
  }
}
