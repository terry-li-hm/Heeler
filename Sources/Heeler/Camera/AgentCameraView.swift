import SwiftUI
import UIKit

@MainActor
struct AgentCameraView: View {
    let onAdd: ([Data]) -> Void

    @StateObject private var source = CameraSourceLifetime()
    @State private var burst = CameraCaptureModel()
    @State private var accessGranted: Bool?
    @State private var isVisible = false
    @State private var idleTimerOwner = UUID()
    @State private var isReviewing = false
    @State private var isConfirmingDiscard = false
    @State private var captureFailed = false
    @State private var flash: AgentCameraFlash = .auto
    @State private var focusPoint: CGPoint?
    @State private var focusTask: Task<Void, Never>?
    @State private var showsShutterPulse = false
    @State private var shutterTask: Task<Void, Never>?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private var camera: any AgentCamera { source.camera }
    private var shouldRun: Bool { isVisible && scenePhase == .active }

    private var canCapture: Bool {
        shouldRun && accessGranted == true && camera.status == .ready
            && !isReviewing && !isConfirmingDiscard && !burst.isFull
    }

    var body: some View {
        ZStack {
            if isReviewing {
                reviewGrid
            } else if accessGranted == false {
                permissionScreen
            } else {
                viewfinder
            }
        }
        .interactiveDismissDisabled()
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            camera.setActive(false)
            CameraIdleTimer.release(idleTimerOwner)
            focusTask?.cancel()
            shutterTask?.cancel()
            burst.discard()
        }
        .task(id: shouldRun) {
            guard shouldRun else {
                camera.setActive(false)
                CameraIdleTimer.release(idleTimerOwner)
                return
            }
            CameraIdleTimer.acquire(idleTimerOwner)
            let granted = await camera.requestAccess()
            guard !Task.isCancelled, shouldRun else { return }
            accessGranted = granted
            camera.setActive(granted)
        }
        .alert("Discard photos?", isPresented: $isConfirmingDiscard) {
            Button("Discard Photos", role: .destructive) { cancel() }
            Button("Keep Photos", role: .cancel) {}
        }
    }

    private var viewfinder: some View {
        VStack(spacing: 0) {
            HStack {
                cancelButton
                Spacer()
                if camera.hasFlash, accessGranted == true { flashMenu }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            viewport

            VStack(spacing: 8) {
                if burst.isFull {
                    Text("Photo limit reached")
                        .font(.footnote)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if camera.lenses.count > 1, accessGranted == true, camera.status == .ready {
                    lensMenu
                }
                captureControls
            }
            .padding(16)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var viewport: some View {
        GeometryReader { geometry in
            ZStack {
                if let image = camera.mockPreview, accessGranted == true {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .accessibilityHidden(true)
                }
                CameraPreview(
                    session: accessGranted == true ? camera.session : nil,
                    lens: camera.lens,
                    canCapture: canCapture,
                    onShutter: takePhoto,
                    onFocus: focus,
                    onZoom: { scale, begins in
                        guard accessGranted == true, camera.status == .ready else { return }
                        camera.zoom(by: scale, begins: begins)
                    }
                )
                .accessibilityHidden(true)

                if let focusPoint, camera.status == .ready {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(.yellow, lineWidth: 2)
                        .frame(width: 56, height: 56)
                        .position(focusPoint)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if showsShutterPulse {
                    Color.black.opacity(0.65)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                viewfinderStatus
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    @ViewBuilder
    private var viewfinderStatus: some View {
        if accessGranted == nil || camera.status == .starting {
            ProgressView()
                .accessibilityLabel("Starting camera")
        } else if camera.status == .paused {
            statusBadge("Camera paused")
        } else if camera.status == .unavailable {
            ContentUnavailableView {
                Label("Camera Unavailable", systemImage: "camera")
            } actions: {
                Button("Try Again") { camera.setActive(true) }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            }
        } else if captureFailed {
            VStack {
                Spacer()
                statusBadge("Couldn't take photo")
                    .padding()
            }
            .allowsHitTesting(false)
        }
    }

    private func statusBadge(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.callout)
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 10))
    }

    private var cancelButton: some View {
        Button {
            if burst.count > 0 {
                isConfirmingDiscard = true
            } else {
                cancel()
            }
        } label: {
            Text("Cancel")
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("camera.cancel")
    }

    private var flashMenu: some View {
        Menu {
            Picker("Flash", selection: $flash) {
                ForEach(AgentCameraFlash.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
        } label: {
            Image(systemName: flash.symbol)
                .frame(minWidth: 44, minHeight: 44)
                .background(.regularMaterial, in: Circle())
        }
        .accessibilityLabel("Flash")
        .accessibilityValue(flash.title)
    }

    private var lensMenu: some View {
        Menu {
            Picker(
                "Camera Lens",
                selection: Binding(get: { camera.lens }, set: { camera.selectLens($0) })
            ) {
                ForEach(camera.lenses, id: \.self) { lens in
                    Text(lens.title).tag(lens)
                }
            }
        } label: {
            Label(camera.lens.title, systemImage: "chevron.up.chevron.down")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(.regularMaterial, in: Capsule())
        }
        .disabled(burst.hasPending)
        .accessibilityLabel("Camera Lens")
        .accessibilityValue(camera.lens.title)
    }

    @ViewBuilder
    private var captureControls: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack {
                shutter
                HStack {
                    reviewButton
                    Spacer()
                    addButton
                }
            }
        } else {
            HStack(spacing: 0) {
                reviewButton.frame(maxWidth: .infinity, alignment: .leading)
                shutter
                addButton.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var shutter: some View {
        Button(action: takePhoto) {
            Circle()
                .strokeBorder(.white, lineWidth: 3)
                .frame(width: 70, height: 70)
                .overlay { Circle().fill(.white).padding(7) }
                .opacity(canCapture ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .disabled(!canCapture)
        .accessibilityLabel("Take Photo")
        .accessibilityValue(photoCount)
        .accessibilityIdentifier("camera.shutter")
    }

    private var reviewButton: some View {
        Button {
            isReviewing = true
        } label: {
            HStack(spacing: 5) {
                Group {
                    if let shot = burst.shots.last {
                        CameraThumbnail(shot: shot)
                    } else {
                        Image(systemName: "photo.on.rectangle")
                    }
                }
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: .rect(cornerRadius: 8))
                .clipShape(.rect(cornerRadius: 8))
                Text(burst.count, format: .number)
                    .font(.footnote.weight(.semibold).monospacedDigit())
            }
        }
        .buttonStyle(.plain)
        .disabled(burst.count == 0)
        .accessibilityLabel("Review Photos")
        .accessibilityValue(photoCount)
        .accessibilityIdentifier("camera.review")
    }

    private var photoCount: String {
        String(localized: "\(burst.count) of \(CameraCaptureModel.limit) photos")
    }

    private var addButton: some View {
        Button {
            let shots = burst.takeForComposer()
            guard !shots.isEmpty else { return }
            isVisible = false
            dismiss()
            onAdd(shots)
        } label: {
            Text("Add (\(burst.count))")
                .fontWeight(.semibold)
                .frame(minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .disabled(!burst.canAdd)
        .accessibilityValue(photoCount)
        .accessibilityIdentifier("camera.add")
    }

    private var reviewGrid: some View {
        NavigationStack {
            Group {
                if burst.shots.isEmpty {
                    ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12)], spacing: 12) {
                            ForEach(Array(burst.shots.enumerated()), id: \.element.id) { index, shot in
                                reviewCell(shot, position: index + 1)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("Review Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.backward") {
                        isReviewing = false
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("camera.review.back")
                }
                ToolbarItem(placement: .confirmationAction) { cancelButton }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text(photoCount)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    addButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
        }
    }

    private func reviewCell(_ shot: CameraCaptureModel.Shot, position: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            CameraThumbnail(shot: shot)
                .frame(height: 126)
                .clipShape(.rect(cornerRadius: 10))
            Button(role: .destructive) {
                burst.delete(shot.id)
            } label: {
                Image(systemName: "trash")
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .padding(4)
            .accessibilityLabel("Delete photo \(position)")
            .accessibilityIdentifier("camera.delete.\(shot.id)")
        }
    }

    private var permissionScreen: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("Camera Access Needed", systemImage: "camera")
            } description: {
                Text("Allow camera access in Settings to take photos for your Agent.")
            } actions: {
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                }
                .buttonStyle(.borderedProminent)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancelButton }
            }
        }
    }

    private func takePhoto() {
        guard canCapture, let id = burst.reserve() else { return }
        captureFailed = false
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !reduceMotion {
            shutterTask?.cancel()
            showsShutterPulse = true
            shutterTask = Task {
                try? await Task.sleep(for: .milliseconds(65))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { showsShutterPulse = false }
            }
        }
        camera.capture(id: id, flash: flash) { data in
            guard isVisible else { return }
            if burst.finish(id, data: data) {
                let takenCount = burst.count
                AccessibilityNotification.Announcement(
                    String(localized: "Photo \(takenCount) taken.")
                ).post()
            } else {
                captureFailed = true
                AccessibilityNotification.Announcement(String(localized: "Couldn't take photo")).post()
            }
        }
    }

    private func focus(_ point: CGPoint, _ devicePoint: CGPoint) {
        guard accessGranted == true, camera.status == .ready else { return }
        camera.focus(at: devicePoint)
        focusTask?.cancel()
        focusPoint = point
        focusTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            focusPoint = nil
        }
    }

    private func cancel() {
        isVisible = false
        burst.discard()
        dismiss()
    }
}

/// The idle timer is process-wide, including on iPad with multiple scenes.
@MainActor
private enum CameraIdleTimer {
    private static var owners = Set<UUID>()
    private static var previousState = false

    static func acquire(_ owner: UUID) {
        if owners.isEmpty {
            previousState = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        owners.insert(owner)
    }

    static func release(_ owner: UUID) {
        if owners.remove(owner) != nil, owners.isEmpty {
            UIApplication.shared.isIdleTimerDisabled = previousState
        }
    }
}

/// StateObject creates the source once for the cover, not for each View value.
@MainActor
private final class CameraSourceLifetime: ObservableObject {
    let camera = AgentCameraSource.make()
}
