import AVFoundation
import SwiftUI

/// Bridges `AVCaptureVideoPreviewLayer` into SwiftUI. The backing view's `layerClass`
/// is the preview layer itself, so `previewLayer` is always non-optional and typed —
/// no force-cast extension hack needed.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.turn = CameraTurn(view: view, layer: view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer } // swiftlint:disable:this force_cast
        /// Turns the picture with an iPad, here and in what the scanner reads.
        var turn: CameraTurn?

        override func layoutSubviews() {
            super.layoutSubviews()
            turn?.update()
        }
    }
}
