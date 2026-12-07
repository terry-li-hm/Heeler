import SwiftUI
import UIKit

/// A link from the iOS Share Sheet. The user picks the Composer it goes into.
struct ShareLinkSheet: View {
    private enum NewAgentOutcome { case agent(ConsoleAgent.ID), terminal }

    @State private var store: ShareLinkStore
    @State private var copied = false
    @State private var isStartingAgent = false
    @State private var newAgentDetent = PresentationDetent.large
    @State private var newAgentOutcome: NewAgentOutcome?

    let console: ConsoleStore
    let hosts: [Host]
    let allHosts: [Host]
    let onSent: (ConsoleAgent.ID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(
        store: ShareLinkStore, console: ConsoleStore, hosts: [Host], allHosts: [Host],
        onSent: @escaping (ConsoleAgent.ID) -> Void
    ) {
        _store = State(initialValue: store)
        self.console = console
        self.hosts = hosts
        self.allHosts = allHosts
        self.onSent = onSent
    }

    var body: some View {
        let targets = console.shareLinkTargets()
        NavigationStack {
            List {
                if case .failed(let message) = store.state {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.errorInk)
                    }
                }
                Section {
                    sharedLink
                } header: {
                    Text("Shared Link")
                }
                Section {
                    if targets.isEmpty {
                        if isConnecting {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Connecting to Hosts…").foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No Agent can take a link now.").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(targets) { @Sendable agent in
                        MainActorContent {
                            agentRow(agent)
                        }
                    }
                    if !hosts.isEmpty {
                        newAgentRow
                    }
                } header: {
                    Text("Send To")
                } footer: {
                    Text("Heeler puts this link in that Agent's Composer. Nothing is sent until you send it.")
                }
            }
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle("Share Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onChange(of: store.state) {
                if case .sent(let id) = store.state {
                    onSent(id)
                    dismiss()
                }
            }
            .onDisappear { store.cancel() }
            .sheet(isPresented: $isStartingAgent, onDismiss: deliverToStartedAgent) {
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) { presentation in
                    StartAgentView(
                        hosts: hosts, console: console,
                        onStarted: { id in newAgentOutcome = .agent(id) },
                        onStartedAsTerminal: { newAgentOutcome = .terminal }
                    )
                    .modifier(ConsoleSheetPresentationModifier(presentation: presentation, fitsContent: true))
                    .presentationDetents([.medium, .large], selection: $newAgentDetent)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var sharedLink: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let host = store.request.url.host() {
                Text(verbatim: host)
                    .font(.subheadline.weight(.semibold))
            }
            Text(verbatim: store.request.url.absoluteString)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
            Button {
                UIPasteboard.general.string = store.request.url.absoluteString
                copied = true
            } label: {
                if copied { Label("Copied", systemImage: "checkmark") }
                else { Label("Copy", systemImage: "doc.on.doc") }
            }
            .font(.footnote)
            .buttonStyle(.borderless)
            .task(id: copied) {
                guard copied else { return }
                do {
                    try await Task.sleep(for: .seconds(2))
                    copied = false
                } catch {
                    // The sheet stopped showing this feedback.
                }
            }
        }
    }

    private var isConnecting: Bool {
        allHosts.contains { host in
            switch console.hostStatuses[host.id] {
            case .connecting, .reconnecting: true
            default: false
            }
        }
    }

    private func agentRow(_ agent: ConsoleAgent) -> some View {
        let mark = AgentKindMark(kind: agent.agent.kind)
        let title = AgentTerminalView.displayTitle(for: agent)
        let program = title.caseInsensitiveCompare(mark.label) == .orderedSame ? nil : mark.label
        let detail = [program, agent.workspaceLabel, agent.hostName].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
        return Button {
            Task { await store.send(to: agent.id) }
        } label: {
            HStack(spacing: 12) {
                AgentStatusAvatar(mark: mark, status: agent.agent.status, diameter: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .foregroundStyle(Color(uiColor: .label))
                        .lineLimit(1)
                    Text(verbatim: detail)
                        .font(.footnote)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                Spacer(minLength: 0)
                if store.isWorking(on: agent.id) { ProgressView() }
            }
            .contentShape(.rect)
        }
        .disabled(store.isWorking)
    }

    private var newAgentRow: some View {
        Button {
            newAgentOutcome = nil
            newAgentDetent = .large
            isStartingAgent = true
        } label: {
            Label {
                Text("New Agent…")
                    .foregroundStyle(Color(uiColor: .label))
            } icon: {
                Image(systemName: "plus").frame(width: 34)
            }
        }
        .disabled(store.isWorking)
    }

    private func deliverToStartedAgent() {
        // Selecting the Agent before the start form has gone drops the selection.
        guard let outcome = newAgentOutcome else { return }
        newAgentOutcome = nil
        switch outcome {
        case .agent(let id):
            Task { await store.send(to: id) }
        case .terminal:
            store.noteStartedAsTerminal()
        }
    }
}
