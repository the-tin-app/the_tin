import AVFoundation
import UIKit

/// Keeps a camera picture the right way up when an iPad turns.
///
/// The app is upright only on iPhone, so the sessions are set up for that and never touched there.
/// On an iPad the preview AND what the scanner reads have to turn together: detection, the guide
/// window and the binder pockets all work in the picture's own x and y, and a sideways picture
/// still finds cards, in the wrong places (see `LensPhotoSource`'s photo callback).
@MainActor
final class CameraTurn: NSObject {
    private weak var view: UIView?
    private weak var layer: AVCaptureVideoPreviewLayer?

    init(view: UIView, layer: AVCaptureVideoPreviewLayer) {
        self.view = view
        self.layer = layer
        super.init()
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        // A half turn changes no size, so no layout pass says it happened.
        NotificationCenter.default.addObserver(self, selector: #selector(turned),
                                               name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    @objc private func turned() {
        // The device is reported before the screen has followed it.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.update()
        }
    }

    /// Call from layout as well: it's what runs when the view first appears and when it turns.
    func update() {
        guard UIDevice.current.userInterfaceIdiom == .pad, let layer, let session = layer.session,
              let orientation = view?.window?.windowScene?.interfaceOrientation,
              let angle = Self.angle(for: orientation) else { return }
        let connections = [layer.connection] + session.outputs.map { $0.connection(with: .video) }
        for case let connection? in connections
        where connection.videoRotationAngle != angle && connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    /// The back camera's sensor is landscape, its top toward the iPad's left edge held upright.
    nonisolated static func angle(for orientation: UIInterfaceOrientation) -> CGFloat? {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeRight: return 0
        case .landscapeLeft: return 180
        default: return nil
        }
    }
}
