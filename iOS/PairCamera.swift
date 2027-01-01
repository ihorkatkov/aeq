import AVFoundation
import PhotosUI
import SwiftUI
import VisionKit

/// A scan opens the invitation review. The owner sees the destination
/// and explicitly approves it before the app connects or updates Keychain.
struct PairCamera: View {
    let useLink: (String) -> Void
    @State private var showCamera = false
    @State private var image: PhotosPickerItem?
    @State private var note = ""
    @State private var requesting = false

    private func receive(_ value: String?) {
        showCamera = false
        guard let value, Pair(value, key: "") != nil else {
            useLink("")
            note = "No AEQ invitation found. Try the QR code in Stream on your Mac."
            return
        }
        note = ""
        useLink(value)
    }

    private func scan() {
        guard !requesting else { return }
        requesting = true
        Task {
            defer { requesting = false }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  DataScannerViewController.isAvailable else {
                note = "Camera unavailable. Check Camera access in Settings or paste the link."
                return
            }
            note = ""
            showCamera = true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if DataScannerViewController.isSupported {
                Button(action: scan) {
                    Label("Scan Mac QR code", systemImage: "qrcode.viewfinder")
                        .font(PlayerType.control).frame(maxWidth: .infinity, minHeight: 50)
                        .background(ice, in: Capsule()).foregroundStyle(.black)
                }.buttonStyle(.plain).disabled(requesting)
            } else {
                Label("Scan with the Camera app", systemImage: "qrcode.viewfinder").font(PlayerType.control)
                Text("Point your iPhone at the QR code in AEQ Stream and tap the link.")
                    .foregroundStyle(.white.opacity(0.82))
            }
            PhotosPicker(selection: $image, matching: .images) {
                Label("Choose a QR image", systemImage: "photo").frame(minHeight: 44)
            }.foregroundStyle(ice)
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.orange) }
        }
        .task(id: image) {
            guard let image else { return }
            let data = try? await image.loadTransferable(type: Data.self)
            let link = await Task.detached { data.flatMap(Pair.invitation(in:)) }.value
            guard !Task.isCancelled else { return }
            self.image = nil
            receive(link)
        }
        .fullScreenCover(isPresented: $showCamera) {
            NavigationStack {
                QRReader(receive: receive).ignoresSafeArea(edges: .bottom)
                    .navigationTitle("Scan Mac QR code")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showCamera = false }
                        }
                    }
            }
        }
    }
}

private struct QRReader: UIViewControllerRepresentable {
    let receive: (String?) -> Void

    func makeCoordinator() -> Reader { Reader(receive) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false)
        let reader = context.coordinator
        scanner.delegate = reader
        DispatchQueue.main.async {
            guard scanner.delegate != nil else { return }
            do { try scanner.startScanning() } catch { reader.finish(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Reader) {
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor
    final class Reader: NSObject, DataScannerViewControllerDelegate {
        private var completion: ((String?) -> Void)?
        init(_ receive: @escaping (String?) -> Void) { completion = receive }

        func finish(_ value: String?) {
            let action = completion
            completion = nil
            action?(value)
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard case .barcode(let code) = items.first else { return }
            finish(code.payloadStringValue)
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }
    }
}
