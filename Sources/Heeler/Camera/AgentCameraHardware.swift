import AVFoundation
import Foundation

/// The preview layer may attach to the session on the main actor; all session
/// mutations, device configuration and photo requests stay on this queue.
final class AgentCameraHardware: @unchecked Sendable {
    typealias Snapshot = @MainActor @Sendable (AgentCameraStatus, AgentCameraLens, Bool) -> Void

    let session = AVCaptureSession()

    private let queue = DispatchQueue(label: "Heeler.AgentCamera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var delegates: [Int64: PhotoRequest] = [:]
    private var observers: [NSObjectProtocol] = []
    private var onSnapshot: Snapshot?
    private var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var lens: AgentCameraLens = .wide
    private var zoomBaseline: CGFloat = 1
    private var wantsRunning = false
    private var hasRuntimeError = false

    init() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) {
                [weak self] _ in self?.sessionChanged()
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) {
                [weak self] _ in self?.sessionChanged()
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) {
                [weak self] notice in
                let error = notice.userInfo?[AVCaptureSessionErrorKey] as? AVError
                self?.sessionFailed(error?.code == .mediaServicesWereReset)
            },
        ]
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func observe(_ handler: @escaping Snapshot) {
        queue.async { self.onSnapshot = handler }
    }

    func setActive(_ active: Bool) {
        queue.async {
            self.wantsRunning = active
            if active { self.hasRuntimeError = false }
            self.reconcile()
        }
    }

    func selectLens(_ lens: AgentCameraLens) {
        queue.async {
            guard self.wantsRunning, self.session.isRunning, !self.session.isInterrupted,
                let device = lens.device, let newInput = try? AVCaptureDeviceInput(device: device)
            else {
                self.publishStatus()
                return
            }
            self.session.beginConfiguration()
            let previous = self.input
            if let previous { self.session.removeInput(previous) }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.setInput(newInput, lens: lens)
            } else if let previous, self.session.canAddInput(previous) {
                self.session.addInput(previous)
            } else {
                self.input = nil
                self.rotation = nil
            }
            self.session.commitConfiguration()
            self.publishStatus()
        }
    }

    func focus(at point: CGPoint) {
        queue.async {
            guard self.session.isRunning, !self.session.isInterrupted, let device = self.input?.device,
                (try? device.lockForConfiguration()) != nil
            else { return }
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                } else if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                } else if device.isExposureModeSupported(.autoExpose) {
                    device.exposureMode = .autoExpose
                }
            }
        }
    }

    func zoom(by scale: CGFloat, begins: Bool) {
        queue.async {
            guard self.session.isRunning, !self.session.isInterrupted, let device = self.input?.device,
                (try? device.lockForConfiguration()) != nil
            else { return }
            defer { device.unlockForConfiguration() }
            if begins { self.zoomBaseline = device.videoZoomFactor }
            let minimum = device.minAvailableVideoZoomFactor
            let maximum = min(device.maxAvailableVideoZoomFactor, 8)
            device.videoZoomFactor = max(minimum, min(maximum, self.zoomBaseline * scale))
        }
    }

    func capture(flash: AgentCameraFlash, completion: @escaping @MainActor @Sendable (Data?) -> Void) {
        queue.async {
            guard self.wantsRunning, self.session.isRunning, !self.session.isInterrupted,
                let device = self.input?.device, let connection = self.output.connection(with: .video)
            else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // The capture angle follows gravity, not the interface orientation.
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
                connection.isVideoRotationAngleSupported(angle)
            {
                connection.videoRotationAngle = angle
            }

            let settings: AVCapturePhotoSettings
            if self.output.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else {
                settings = AVCapturePhotoSettings()
            }
            // Photo preset and processed stills, without blocking the shutter
            // while a previous request is being processed.
            settings.photoQualityPrioritization = .balanced
            if device.hasFlash, device.isFlashAvailable, self.output.supportedFlashModes.contains(flash.captureMode) {
                settings.flashMode = flash.captureMode
            }
            let requestID = settings.uniqueID
            let delegate = PhotoRequest { [weak self] data in
                self?.queue.async { [weak self] in
                    self?.delegates.removeValue(forKey: requestID)
                    DispatchQueue.main.async { completion(data) }
                }
            }
            self.delegates[requestID] = delegate
            self.output.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private func sessionChanged() {
        queue.async { self.reconcile() }
    }

    private func sessionFailed(_ mediaServicesWereReset: Bool) {
        queue.async {
            self.hasRuntimeError = !mediaServicesWereReset
            self.reconcile()
        }
    }

    private func reconcile() {
        if !wantsRunning || hasRuntimeError {
            if session.isRunning { session.stopRunning() }
        } else if !session.isInterrupted, (input != nil || configure()), !session.isRunning {
            session.startRunning()
        }
        publishStatus()
    }

    private func publishStatus() {
        guard let onSnapshot else { return }
        let status: AgentCameraStatus
        if !wantsRunning || session.isInterrupted {
            status = .paused
        } else if hasRuntimeError || !session.isRunning || input == nil {
            status = .unavailable
        } else {
            status = .ready
        }
        let currentLens = lens
        let hasFlash = input?.device.hasFlash == true
        DispatchQueue.main.async { onSnapshot(status, currentLens, hasFlash) }
    }

    private func configure() -> Bool {
        guard let device = AgentCameraLens.wide.device, let input = try? AVCaptureDeviceInput(device: device) else {
            return false
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canSetSessionPreset(.photo), session.canAddInput(input) else { return false }
        session.sessionPreset = .photo
        session.addInput(input)
        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else {
                session.removeInput(input)
                return false
            }
            session.addOutput(output)
            output.maxPhotoQualityPrioritization = .balanced
        }
        session.isMultitaskingCameraAccessEnabled = session.isMultitaskingCameraAccessSupported
        setInput(input, lens: .wide)
        return true
    }

    private func setInput(_ input: AVCaptureDeviceInput, lens: AgentCameraLens) {
        self.input = input
        self.lens = lens
        rotation = AVCaptureDevice.RotationCoordinator(device: input.device, previewLayer: nil)
        zoomBaseline = 1
    }
}

private final class PhotoRequest: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: @Sendable (Data?) -> Void
    // The photo output delivers processing before the final callback for this request.
    private var data: Data?

    init(completion: @escaping @Sendable (Data?) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: (any Error)?
    ) {
        if error == nil { data = photo.fileDataRepresentation() }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        completion(error == nil ? data : nil)
        data = nil
    }
}
