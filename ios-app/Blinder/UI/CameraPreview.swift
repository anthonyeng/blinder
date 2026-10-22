import AVFoundation
import SwiftUI

/// What the back camera sees right now, for sighted helpers and people with low vision.
///
/// The preview layer only holds a reference to the capture session; the camera actor keeps
/// configuring, starting and stopping it. This picture never leaves the phone: what is sent is
/// the pipeline's output, with faces blurred. Purely visual — the caller hides it from VoiceOver.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Changes when the stream starts or stops, so `updateUIView` runs and can rotate the
    /// preview connection, which only exists once the session has its camera input.
    let isRunning: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer?.videoGravity = .resizeAspectFill
        view.previewLayer?.session = session
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        if view.previewLayer?.session !== session {
            view.previewLayer?.session = session
        }
        view.rotateToPortrait()
    }

    /// A view whose backing layer is the preview layer, so the picture resizes with the view.
    final class PreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            rotateToPortrait()
        }

        /// The app is portrait only: rotate the preview like the frames (CameraController).
        func rotateToPortrait() {
            guard let connection = previewLayer?.connection, connection.isVideoRotationAngleSupported(90),
                  connection.videoRotationAngle != 90
            else { return }
            connection.videoRotationAngle = 90
        }
    }
}
