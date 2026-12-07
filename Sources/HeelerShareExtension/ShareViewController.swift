import HeelerExtensionCore
import Synchronization
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ShareViewController: UIViewController {
    private enum HandoffState { case idle, loading, finished }

    /// Only cancellation uses the wrapped Progress, and Progress.cancel() is thread-safe.
    private struct ProviderProgress: @unchecked Sendable {
        let value: Progress
    }

    /// Item providers can finish synchronously, on another queue or during cancellation.
    private final class ProviderRequest<Value: Sendable>: Sendable {
        private enum State: Sendable {
            case unarmed
            case active(CheckedContinuation<Value?, Never>, ProviderProgress?)
            case finished
            case cancelled
        }

        private let state = Mutex<State>(.unarmed)

        func arm(_ continuation: CheckedContinuation<Value?, Never>) -> Bool {
            let armed = state.withLock { state in
                guard case .unarmed = state else { return false }
                state = .active(continuation, nil)
                return true
            }
            if !armed { continuation.resume(returning: nil) }
            return armed
        }

        func attach(_ progress: Progress) {
            let progress = ProviderProgress(value: progress)
            let shouldCancel = state.withLock { state in
                switch state {
                case .active(let continuation, nil):
                    state = .active(continuation, progress)
                    return false
                case .cancelled:
                    return true
                default:
                    return false
                }
            }
            if shouldCancel { progress.value.cancel() }
        }

        func finish(_ value: Value?) {
            guard let (continuation, progress) = resolve(cancelled: false) else { return }
            withExtendedLifetime(progress) { continuation.resume(returning: value) }
        }

        func cancel() {
            guard let (continuation, progress) = resolve(cancelled: true) else { return }
            continuation.resume(returning: nil)
            progress?.value.cancel()
        }

        private func resolve(cancelled: Bool) -> (CheckedContinuation<Value?, Never>, ProviderProgress?)? {
            state.withLock { state in
                switch state {
                case .unarmed:
                    if cancelled { state = .cancelled }
                    return nil
                case .active(let continuation, let progress):
                    state = cancelled ? .cancelled : .finished
                    return (continuation, progress)
                case .finished, .cancelled:
                    return nil
                }
            }
        }
    }

    private var state = HandoffState.idle
    private var handoffTask: Task<Void, Never>?
    private var didCopyLink = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard state == .idle else { return }
        state = .loading
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        handoffTask = Task { [weak self] in
            let link = await Self.firstLink(in: items)
            guard !Task.isCancelled, let self else { return }
            // Once the open starts, it can itself take this view offscreen.
            // Finish the request from the open callback, not that disappearance.
            state = .finished
            handoffTask = nil
            if let link {
                openHeeler(with: link)
            } else {
                showStatus(String(localized: "No web link was found to share."))
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard state == .loading else { return }
        handoffTask?.cancel()
        handoffTask = nil
        // An interactive dismissal can be cancelled and show this view again.
        state = .idle
    }

    private static func firstLink(in items: [NSExtensionItem]) async -> URL? {
        for item in items {
            for provider in item.attachments ?? [] {
                if Task.isCancelled { return nil }
                if provider.canLoadObject(ofClass: NSURL.self),
                    let value = await loadURL(from: provider), let link = ShareLink.extractHTTPURL(from: value)
                {
                    return link
                }
                if Task.isCancelled { return nil }
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                    let value = await loadFileData(from: provider, typeIdentifier: UTType.url.identifier),
                    let link = ShareLink.extractHTTPURL(from: value)
                {
                    return link
                }
                if Task.isCancelled { return nil }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                    let value = await loadFileData(from: provider, typeIdentifier: UTType.plainText.identifier),
                    let link = ShareLink.extractHTTPURL(from: value)
                {
                    return link
                }
            }
            if Task.isCancelled { return nil }
            for text in [item.attributedContentText?.string, item.attributedTitle?.string].compactMap({ $0 }) {
                if let link = ShareLink.extractHTTPURL(from: text) { return link }
            }
        }
        return nil
    }

    private static func loadFromProvider<Value: Sendable>(_ start: (ProviderRequest<Value>) -> Progress) async -> Value? {
        let request = ProviderRequest<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard request.arm(continuation) else { return }
                request.attach(start(request))
            }
        } onCancel: {
            request.cancel()
        }
    }

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await loadFromProvider { request in
            provider.loadObject(ofClass: NSURL.self) { @Sendable value, error in
                request.finish(error == nil ? value as? URL : nil)
            }
        }
    }

    private static func loadFileData(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await loadFromProvider { request in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { @Sendable fileURL, error in
                guard error == nil, let fileURL else {
                    request.finish(nil)
                    return
                }
                // This temporary file only exists for the lifetime of the callback.
                request.finish(ShareLink.readBoundedData(from: fileURL))
            }
        }
    }

    private func openHeeler(with link: URL) {
        let configuredScheme = (Bundle.main.object(forInfoDictionaryKey: "HeelerURLScheme") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = configuredScheme.flatMap { $0.isEmpty ? nil : $0 } ?? ShareLink.scheme
        let handoffStore = ShareLinkHandoffStore()
        guard let id = try? handoffStore.stage(link) else {
            showOpenFailure(for: link)
            return
        }
        guard let handoff = ShareLink.handoffURL(for: id, scheme: scheme) else {
            handoffStore.remove(id: id)
            showOpenFailure(for: link)
            return
        }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(handoff, options: [:]) { [weak self] opened in
                    Task { @MainActor in
                        if opened {
                            self?.extensionContext?.completeRequest(returningItems: nil)
                        } else {
                            handoffStore.remove(id: id)
                            self?.showOpenFailure(for: link)
                        }
                    }
                }
                return
            }
            responder = current.next
        }
        handoffStore.remove(id: id)
        showOpenFailure(for: link)
    }

    private func showOpenFailure(for link: URL) {
        showStatus(
            String(localized: "Couldn’t open Heeler. Copy the link, then paste it into an Agent’s Composer."),
            copy: link)
    }

    private func showStatus(_ message: String, copy link: URL? = nil) {
        let label = UILabel()
        label.text = message
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true

        let stack = UIStackView(arrangedSubviews: [label])
        stack.axis = .vertical
        stack.spacing = 12

        if let link {
            let copy = statusButton(String(localized: "Copy Link"))
            copy.addAction(UIAction { [weak self, weak copy] _ in
                UIPasteboard.general.string = link.absoluteString
                self?.didCopyLink = true
                let copied = String(localized: "Link copied. Open Heeler and paste it into an Agent’s Composer.")
                label.text = copied
                copy?.isEnabled = false
                UIAccessibility.post(notification: .announcement, argument: copied)
            }, for: .touchUpInside)
            stack.addArrangedSubview(copy)
        }
        let done = statusButton(String(localized: "Done"))
        done.addAction(UIAction { [weak self] _ in
            if self?.didCopyLink == true {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }, for: .touchUpInside)
        stack.addArrangedSubview(done)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        let safeArea = view.safeAreaLayoutGuide
        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeArea.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safeArea.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])
    }

    private func statusButton(_ title: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }
}
