import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// The UIView owns preview coordinates and the system capture interaction;
/// the viewfinder's visible controls are SwiftUI.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession?
    let lens: AgentCameraLens
    let canCapture: Bool
    let onShutter: () -> Void
    let onFocus: (CGPoint, CGPoint) -> Void
    let onZoom: (CGFloat, Bool) -> Void

    func makeUIView(context: Context) -> PreviewView {
        PreviewView()
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.configure(session: session, lens: lens)
        view.captureInteraction.isEnabled = canCapture && session != nil
        view.onShutter = onShutter
        view.onFocus = onFocus
        view.onZoom = onZoom
    }

    static func dismantleUIView(_ view: PreviewView, coordinator: ()) {
        view.captureInteraction.isEnabled = false
        view.onShutter = nil
        view.onFocus = nil
        view.onZoom = nil
        view.configure(session: nil, lens: .wide)
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        private var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass above gives UIView this layer for its entire lifetime.
            guard let layer = layer as? AVCaptureVideoPreviewLayer else {
                preconditionFailure("Camera preview requires an AVCaptureVideoPreviewLayer")
            }
            return layer
        }

        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?
        private var rotationID = UUID()
        private var connectedLens: AgentCameraLens?
        var onShutter: (() -> Void)?
        var onFocus: ((CGPoint, CGPoint) -> Void)?
        var onZoom: ((CGFloat, Bool) -> Void)?

        private(set) lazy var captureInteraction: AVCaptureEventInteraction = .init { [weak self] event in
            guard event.phase == .ended else { return }
            // UIKit associates capture events with the foreground view.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.captureInteraction.isEnabled else { return }
                self.onShutter?()
            }
        }

        init() {
            super.init(frame: .zero)
            previewLayer.videoGravity = .resizeAspectFill
            addInteraction(captureInteraction)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focus(_:))))
            addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(zoom(_:))))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let rotation { applyRotation(rotation.videoRotationAngleForHorizonLevelPreview) }
        }

        func configure(session: AVCaptureSession?, lens: AgentCameraLens) {
            if previewLayer.session !== session {
                previewLayer.session = session
                connectedLens = nil
            }
            guard session != nil else {
                rotationID = UUID()
                observation = nil
                rotation = nil
                return
            }
            guard connectedLens != lens, let device = lens.device else {
                // The connection may appear after the capture queue starts.
                if let rotation { applyRotation(rotation.videoRotationAngleForHorizonLevelPreview) }
                return
            }
            let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            let id = UUID()
            rotationID = id
            self.rotation = rotation
            connectedLens = lens
            observation = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) {
                [weak self] _, change in
                guard let angle = change.newValue else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.rotationID == id else { return }
                    self.applyRotation(angle)
                }
            }
        }

        private func applyRotation(_ angle: CGFloat) {
            guard let connection = previewLayer.connection,
                connection.isVideoRotationAngleSupported(angle),
                connection.videoRotationAngle != angle
            else { return }
            connection.videoRotationAngle = angle
        }

        @objc private func focus(_ gesture: UITapGestureRecognizer) {
            let point = gesture.location(in: self)
            let devicePoint = previewLayer.connection == nil
                ? CGPoint(x: 0.5, y: 0.5)
                : previewLayer.captureDevicePointConverted(fromLayerPoint: point)
            onFocus?(point, devicePoint)
        }

        @objc private func zoom(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began || gesture.state == .changed {
                onZoom?(gesture.scale, gesture.state == .began)
            }
        }
    }
}
