import SwiftUI
import VisionKit
import AVFoundation

struct InvitationCamera: UIViewControllerRepresentable {
    let complete: (String?) -> Void
    func makeCoordinator() -> ScannerDelegate { ScannerDelegate(complete) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        DispatchQueue.main.async {
            do { try scanner.startScanning() }
            catch { context.coordinator.finish(nil) }
        }
        return scanner
    }
    func updateUIViewController(_ view: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ view: DataScannerViewController, coordinator: ScannerDelegate) {
        view.stopScanning()
        coordinator.done = true
    }

    final class ScannerDelegate: NSObject, DataScannerViewControllerDelegate {
        let complete: (String?) -> Void
        var done = false
        init(_ complete: @escaping (String?) -> Void) { self.complete = complete }
        func finish(_ text: String?) {
            guard !done else { return }
            done = true
            complete(text)
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue, text.hasPrefix("NDVL1|") {
                    scanner.stopScanning()
                    finish(text)
                    return
                }
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }
    }
}
