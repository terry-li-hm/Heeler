import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Share link store")
struct ShareLinkStoreTests {
    private let id = ConsoleAgent.ID(hostID: UUID(), paneID: "w1:p1")
    private let otherID = ConsoleAgent.ID(hostID: UUID(), paneID: "w1:p1")

    @Test func deliversOnlyTheURLAndOnlyOnce() async throws {
        let request = try request()
        var messages: [String] = []
        var recipients: [ConsoleAgent.ID] = []
        let store = ShareLinkStore(request: request) { message, id in
            messages.append(message)
            recipients.append(id)
        }
        #expect(store.request == request)
        #expect(store.state == .choosing)
        await store.send(to: id)
        #expect(store.state == .sent(id))
        await store.send(to: otherID)
        #expect(messages == [request.url.absoluteString])
        #expect(recipients == [id])
    }

    @Test func cancellingDeliveryReturnsToChoosing() async throws {
        var recipients: [ConsoleAgent.ID] = []
        let store = ShareLinkStore(request: try request()) { _, id in
            recipients.append(id)
            try await Task.sleep(for: .seconds(30))
        }
        let task = Task { await store.send(to: id) }
        defer { task.cancel() }
        try await waitUntil { !recipients.isEmpty }
        #expect(store.isWorking)
        #expect(store.isWorking(on: id))
        #expect(!store.isWorking(on: otherID))
        store.noteStartedAsTerminal()
        #expect(store.state == .working(id))
        await store.send(to: otherID)
        store.cancel()
        await task.value
        #expect(store.state == .choosing)
        #expect(recipients == [id])
    }

    @Test func mapsHandOffErrorsAndAllowsRetry() async throws {
        var failure: HandOffError? = .targetGone
        let store = ShareLinkStore(request: try request()) { _, _ in
            if let failure { throw failure }
        }
        await store.send(to: id)
        #expect(store.state == .failed(HandOffError.targetGone.message))
        failure = nil
        await store.send(to: otherID)
        #expect(store.state == .sent(otherID))
    }

    @Test func terminalOnlyLaunchShowsFailureAndStillAllowsDelivery() async throws {
        let request = try request()
        var messages: [String] = []
        let store = ShareLinkStore(request: request) { message, _ in messages.append(message) }
        #expect(store.state == .choosing)
        store.noteStartedAsTerminal()
        #expect(store.state == .failed(String(localized:
            "That template started a terminal, not an Agent. Pick an Agent to receive the link.")))
        #expect(messages.isEmpty)
        await store.send(to: otherID)
        #expect(store.state == .sent(otherID))
        #expect(messages == [request.url.absoluteString])
        store.noteStartedAsTerminal()
        #expect(store.state == .sent(otherID))
    }

    @Test func mapsAnUnreachableHost() async throws {
        let store = ShareLinkStore(request: try request()) { _, _ in
            throw TransportError.sshUnreachable(detail: "offline")
        }
        await store.send(to: id)
        #expect(store.state == .failed(String(localized: "The Host is not connected.")))
    }

    @Test func offersLiveAgentsAcrossHostsButNotSavedChats() async throws {
        let first = Host.fixture(address: "first.example")
        let second = Host.fixture(address: "second.example")
        let offline = Host.fixture(address: "offline.example")
        let paneID = "w1:p1"
        let snapshot = SessionSnapshot.fixture(agents: [.fixture(paneID: paneID)])
        let transports = [
            first.id: ScriptedTransport(snapshot: snapshot),
            second.id: ScriptedTransport(snapshot: snapshot),
        ]
        let info = AgentInfo(
            agentStatus: .idle, focused: false, paneID: paneID, revision: 1,
            tabID: "w1:t1", terminalID: "term", workspaceID: "w1", agent: "claude",
            agentSession: AgentSessionInfo(
                agent: "claude", kind: .id, source: "herdr:claude", value: "e951205e-24af-4a5e-baa7-3ccbebd2de2c"),
            cwd: "/work/w1")
        let saved = ConsoleAgent(
            hostID: offline.id, hostName: offline.displayName, agent: Agent(info),
            workspaceLabel: nil, repositoryCheckout: nil)
        let cache = VolatileChatTranscriptCache()
        await cache.saveAgentDirectory([ChatCachedAgent(saved)], for: offline)

        let console = ConsoleStore(snapshotRetryDelay: .milliseconds(10), chatCache: cache) { host, subscriptions in
            EventsSession(subscriptions: subscriptions, connect: {
                guard let transport = transports[host.id] else { throw TransportError.sshUnreachable(detail: "offline") }
                return transport
            }, keepalive: nil)
        }
        console.setHosts([first, second, offline])
        defer { console.setHosts([]) }
        await console.resume()
        let liveIDs = Set([first, second].map { ConsoleAgent.ID(hostID: $0.id, paneID: paneID) })
        try await waitUntil {
            liveIDs.isSubset(of: Set(console.agents.map(\.id))) && console.isSavedChat(saved.id)
        }
        #expect(Set(console.shareLinkTargets().map(\.id)) == liveIDs)
    }

    private func request() throws -> ShareLinkRequest {
        let url = try #require(URL(string: "https://example.com/path?a=b#fragment"))
        return ShareLinkRequest(url: url)
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !ready(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }
}
