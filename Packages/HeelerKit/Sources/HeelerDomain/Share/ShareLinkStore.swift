import Foundation
import Observation

package struct ShareLinkRequest: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let url: URL

    package init(id: UUID = UUID(), url: URL) {
        self.id = id
        self.url = url
    }
}

/// Puts the shared URL in an Agent's Composer, without sending it.
@MainActor
@Observable
package final class ShareLinkStore {
    package enum State: Equatable {
        case choosing
        case working(ConsoleAgent.ID)
        case failed(String)
        case sent(ConsoleAgent.ID)
    }

    package let request: ShareLinkRequest
    package private(set) var state = State.choosing

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let deliver: (String, ConsoleAgent.ID) async throws -> Void

    package init(request: ShareLinkRequest, deliver: @escaping (String, ConsoleAgent.ID) async throws -> Void) {
        self.request = request
        self.deliver = deliver
    }

    package var isWorking: Bool {
        if case .working = state { true } else { false }
    }

    package func isWorking(on id: ConsoleAgent.ID) -> Bool {
        state == .working(id)
    }

    package func send(to id: ConsoleAgent.ID) async {
        guard !isWorking, !isSent else { return }
        state = .working(id)
        let task = Task { [self] in
            defer { work = nil }
            do {
                try Task.checkCancellation()
                try await deliver(request.url.absoluteString, id)
                try Task.checkCancellation()
                state = .sent(id)
            } catch is CancellationError {
                state = .choosing
            } catch {
                state = Task.isCancelled ? .choosing : .failed(Self.message(for: error))
            }
        }
        work = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    package func noteStartedAsTerminal() {
        guard !isWorking, !isSent else { return }
        state = .failed(String(localized: "That template started a terminal, not an Agent. Pick an Agent to receive the link."))
    }

    package func cancel() {
        work?.cancel()
    }

    private var isSent: Bool {
        if case .sent = state { true } else { false }
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case let error as HandOffError:
            error.message
        case TransportError.sshUnreachable:
            String(localized: "The Host is not connected.")
        default:
            String(localized: "The link could not be put in that Agent's Composer: \(String(describing: error))")
        }
    }
}

extension ConsoleStore {
    package func shareLinkTargets() -> [ConsoleAgent] {
        agents.filter { !isSavedChat($0.id) && capabilities(for: $0.hostID).composerSend }
    }
}
