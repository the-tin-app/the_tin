import AVFoundation
import SwiftUI

/// Whether the camera was refused. A refused camera gives no error and no frames: the viewfinder
/// just stays black, under a line asking you to frame a card in it.
enum CameraAccess {
    enum Off: Equatable {
        /// The person said no. iOS never asks twice, so Settings is the only way back.
        case refused
        /// Screen Time or a work profile. Our page in Settings can't change that.
        case restricted
    }

    static func off(_ status: AVAuthorizationStatus) -> Off? {
        switch status {
        case .denied: return .refused
        case .restricted: return .restricted
        default: return nil   // allowed, or iOS is about to ask
        }
    }

    static var current: Off? { off(AVCaptureDevice.authorizationStatus(for: .video)) }
}

/// Says the camera is off and how to turn it on.
struct CameraOffNotice: View {
    let why: CameraAccess.Off
    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label("The camera is off for The Tin", systemImage: "video.slash")
        } description: {
            Text(why == .refused
                 ? "Turn on Camera in Settings, then come back here."
                 : "This device doesn't allow The Tin to use the camera. Check Screen Time, or ask whoever manages the device.")
        } actions: {
            if why == .refused, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }.buttonStyle(.borderedProminent)
            }
        }
    }
}

extension View {
    /// Keeps `off` true to the permission: on appearing, and when the app becomes active again,
    /// which is also what happens when iOS's own "allow the camera?" alert is answered.
    func tracksCameraAccess(_ off: Binding<CameraAccess.Off?>) -> some View {
        modifier(CameraAccessTracker(off: off))
    }

    /// Shows the notice in place of a viewfinder that would stay black.
    func replacedWhenCameraIsOff() -> some View { modifier(CameraOffReplacement()) }
}

private struct CameraAccessTracker: ViewModifier {
    @Binding var off: CameraAccess.Off?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { off = CameraAccess.current }
            .onChange(of: scenePhase) { if scenePhase == .active { off = CameraAccess.current } }
    }
}

private struct CameraOffReplacement: ViewModifier {
    @State private var off = CameraAccess.current

    func body(content: Content) -> some View {
        ZStack {
            if let off { CameraOffNotice(why: off) } else { content }
        }
        .tracksCameraAccess($off)
    }
}
