import AVFoundation
import Observation
import UIKit

enum AgentCameraLens: CaseIterable, Sendable {
    case ultraWide, wide, telephoto

    var device: AVCaptureDevice? {
        let type: AVCaptureDevice.DeviceType
        switch self {
        case .ultraWide: type = .builtInUltraWideCamera
        case .wide: type = .builtInWideAngleCamera
        case .telephoto: type = .builtInTelephotoCamera
        }
        return AVCaptureDevice.default(type, for: .video, position: .back)
    }

    var title: String {
        switch self {
        case .ultraWide: String(localized: "Ultra Wide")
        case .wide: String(localized: "Wide")
        case .telephoto: String(localized: "Telephoto")
        }
    }
}

enum AgentCameraFlash: CaseIterable, Sendable {
    case auto, on, off

    var title: String {
        switch self {
        case .auto: String(localized: "Auto")
        case .on: String(localized: "On")
        case .off: String(localized: "Off")
        }
    }

    var symbol: String {
        switch self {
        case .auto: "bolt.badge.a"
        case .on: "bolt.fill"
        case .off: "bolt.slash"
        }
    }

    var captureMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: .auto
        case .on: .on
        case .off: .off
        }
    }
}

enum AgentCameraStatus: Equatable, Sendable {
    case starting, ready, paused, unavailable
}

@MainActor
protocol AgentCamera: AnyObject {
    var status: AgentCameraStatus { get }
    var lenses: [AgentCameraLens] { get }
    var lens: AgentCameraLens { get }
    var hasFlash: Bool { get }
    var session: AVCaptureSession? { get }
    var mockPreview: UIImage? { get }
    func requestAccess() async -> Bool
    func setActive(_ active: Bool)
    func selectLens(_ lens: AgentCameraLens)
    func focus(at point: CGPoint)
    func zoom(by scale: CGFloat, begins: Bool)
    func capture(id: Int, flash: AgentCameraFlash, completion: @escaping @MainActor @Sendable (Data?) -> Void)
}

@MainActor
enum AgentCameraSource {
    private static let hasBackCamera = AgentCameraLens.wide.device != nil

    private static var usesMock: Bool {
        #if DEBUG && targetEnvironment(simulator)
            ProcessInfo.processInfo.arguments.contains("--mock-camera")
        #else
            false
        #endif
    }

    static var isAvailable: Bool { usesMock || hasBackCamera }

    static func make() -> any AgentCamera {
        #if DEBUG && targetEnvironment(simulator)
            if usesMock { return MockAgentCamera() }
        #endif
        return LiveAgentCamera()
    }
}

@MainActor
@Observable
private final class LiveAgentCamera: AgentCamera {
    private let hardware = AgentCameraHardware()
    private(set) var status: AgentCameraStatus = .starting
    private(set) var lens: AgentCameraLens = .wide
    private(set) var hasFlash = false

    let lenses = AgentCameraLens.allCases.filter { $0.device != nil }
    var session: AVCaptureSession? { hardware.session }
    var mockPreview: UIImage? { nil }

    init() {
        hardware.observe { [weak self] status, lens, hasFlash in
            self?.status = status
            self?.lens = lens
            self?.hasFlash = hasFlash
        }
    }

    func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    func setActive(_ active: Bool) {
        if active && status != .ready { status = .starting }
        hardware.setActive(active)
    }

    func selectLens(_ lens: AgentCameraLens) {
        guard self.lens != lens, status == .ready else { return }
        status = .starting
        hardware.selectLens(lens)
    }

    func focus(at point: CGPoint) { hardware.focus(at: point) }

    func zoom(by scale: CGFloat, begins: Bool) { hardware.zoom(by: scale, begins: begins) }

    func capture(id: Int, flash: AgentCameraFlash, completion: @escaping @MainActor @Sendable (Data?) -> Void) {
        hardware.capture(flash: flash, completion: completion)
    }
}

#if DEBUG && targetEnvironment(simulator)
    @MainActor
    @Observable
    private final class MockAgentCamera: AgentCamera {
        private(set) var status: AgentCameraStatus = .starting
        private(set) var lens: AgentCameraLens = .wide
        let lenses: [AgentCameraLens] = [.ultraWide, .wide, .telephoto]
        let hasFlash = true
        var session: AVCaptureSession? { nil }
        let mockPreview: UIImage? = MockAgentCamera.drawDocument(number: nil)

        func requestAccess() async -> Bool { true }

        func setActive(_ active: Bool) { status = active ? .ready : .paused }

        func selectLens(_ lens: AgentCameraLens) { self.lens = lens }

        func focus(at point: CGPoint) {}
        func zoom(by scale: CGFloat, begins: Bool) {}

        func capture(id: Int, flash: AgentCameraFlash, completion: @escaping @MainActor @Sendable (Data?) -> Void) {
            completion(Self.drawDocument(number: id).jpegData(compressionQuality: 0.85))
        }

        private static func drawDocument(number: Int?) -> UIImage {
            let size = CGSize(width: 480, height: 600)
            return UIGraphicsImageRenderer(size: size).image { context in
                UIColor(red: 0.20, green: 0.25, blue: 0.27, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))

                let canvas = context.cgContext
                canvas.translateBy(x: 240, y: 300)
                canvas.rotate(by: -0.09)
                UIColor(white: 0.96, alpha: 1).setFill()
                context.fill(CGRect(x: -154, y: -206, width: 308, height: 412))

                let colors: [UIColor] = [.systemTeal, .systemIndigo, .systemOrange]
                colors[((number ?? 1) - 1) % colors.count].setFill()
                context.fill(CGRect(x: -122, y: -170, width: 64, height: 10))
                context.fill(CGRect(x: -122, y: -139, width: 162, height: 22))

                UIColor(white: 0.67, alpha: 1).setFill()
                for block in 0..<3 {
                    for line in 0..<5 {
                        let width = line == 4 ? 114 : 230 - (line % 3) * 13
                        let top = -89 + block * 86 + line * 12
                        context.fill(CGRect(x: -122, y: CGFloat(top), width: CGFloat(width), height: 4))
                    }
                }
            }
        }
    }
#endif
