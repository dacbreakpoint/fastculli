import SwiftUI
#if canImport(UIKit)
import UIKit

/// Identifiable container handed to `.sheet(item:)` when presenting iOS's native Share Sheet
/// for one or more photos (high-res Apple Photos images in Local mode, cached previews in Immich mode).
struct PhotoSharePayload: Identifiable {
    let id = UUID()
    let items: [UIImage]
}

/// Native iOS `UIActivityViewController` wrapper (AirDrop, Messages, WhatsApp, Save Image, etc.).
struct PhotoShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
