import PortKit
import SwiftUI

struct ServersView: View {
    @Environment(AppModel.self) private var model
    let showAgents: () -> Void

    @State private var pendingKill: DetectedServer?

    private static let watchedPorts = "\(WebServerWatcher.ports.lowerBound)–\(WebServerWatcher.ports.upperBound)"

    private var detectedDetail: String {
        model.isWatching
            ? "Web servers on ports \(Self.watchedPorts), and servers running from a git checkout, that no agent has announced."
            : "Servers running from a git checkout that no agent has announced."
    }

    private var projects: [(name: String, rows: [ServerRow])] {
        Dictionary(grouping: model.servers, by: \.project)
            .map { ($0.key, $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let problem = model.registryProblem { ProblemBanner(text: problem) }
                ForEach(projects, id: \.name) { project in
                    SectionHeading(title: project.name)
                    ForEach(project.rows) { row in
                        Divider()
                        ServerRowView(row: row)
                    }
                }
                if !model.detected.isEmpty {
                    SectionHeading(title: "Not registered", detail: detectedDetail)
                    ForEach(model.detected) { server in
                        Divider()
                        DetectedRowView(server: server) { pendingKill = server }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .overlay {
            if model.hasLoadedServers, model.servers.isEmpty, model.detected.isEmpty, model.registryProblem == nil {
                ContentUnavailableView {
                    Label("No servers yet", systemImage: "network")
                } description: {
                    Text(model.isWatching
                        ? "Watching ports \(Self.watchedPorts). Web servers show up here as soon as they start."
                        : "Connect your coding agents and the web servers they start will show up here. Or turn on watch mode to list any web server on ports \(Self.watchedPorts).")
                } actions: {
                    Button("Connect agents", action: showAgents)
                    if !model.isWatching { Button("Turn on watch mode") { model.isWatching = true } }
                }
            }
        }
        .navigationTitle("Servers")
        .navigationSubtitle(model.runningCount == 0 ? "None running" : "\(model.runningCount) running")
        .toolbar {
            Toggle(isOn: $model.isWatching) { Label("Watch mode", systemImage: "eye") }
                .help("Watch mode: list every web server on ports \(Self.watchedPorts), even ones no agent registered")
            if !model.stoppedPorts.isEmpty {
                Button("Clear stopped") { model.remove(ports: model.stoppedPorts) }
                    .help("Remove servers that are no longer running from the list")
            }
        }
        .confirmationDialog(
            "Kill \(pendingKill?.listener.name ?? "process") on port \(String(pendingKill?.listener.port ?? 0))?",
            isPresented: Binding(get: { pendingKill != nil }, set: { if !$0 { pendingKill = nil } }),
            presenting: pendingKill
        ) { server in
            Button("Kill", role: .destructive) { model.kill(server) }
        } message: { server in
            Text("Process \(String(server.listener.process.pid)) is running in \((server.listener.directory ?? "an unknown folder").abbreviatingHome). Unsaved work in it is lost.")
        }
    }
}

private struct ServerRowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let row: ServerRow

    /// The interface is in English, so dates are too.
    private static let age = Date.RelativeFormatStyle(presentation: .named, locale: Locale(identifier: "en_US"))

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            PortNumber(port: row.id, isRunning: row.status.isRunning)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Text(row.server.name).font(.title3.weight(.medium)).lineLimit(1)
                        status
                    }
                    BranchLine(git: row.git, path: row.server.worktree)
                }
                if let summary = row.server.summary {
                    Text(summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !row.server.pages.isEmpty { pages }
                if let agent = row.server.agent {
                    Text("Registered by \(agent), updated \(row.server.updatedAt, format: Self.age)")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.vertical, 14)
    }

    private var status: some View {
        switch row.status {
        case .running: StatusLabel(text: "Running", color: .green)
        case .container: StatusLabel(text: "Running in a container", color: .green)
        case .taken(let other): StatusLabel(text: "Port now used by \(other.name)", color: .orange)
        case .stopped: StatusLabel(text: "Stopped", color: .gray)
        }
    }

    private var pages: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
            ForEach(row.server.pages, id: \.path) { page in
                GridRow {
                    if row.status.isRunning, let url = row.server.url(for: page) {
                        Link(page.path, destination: url)
                            .pointerStyle(.link)
                            .help("Open \(url.absoluteString)")
                    } else {
                        Text(page.path).foregroundStyle(.secondary)
                    }
                    Text(page.note ?? "").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if row.status.isRunning, let url = URL(string: row.server.url) {
                Button("Open") { openURL(url) }.help(row.server.url)
            }
            switch row.status {
            case .running:
                ActionButton(title: "Kill", role: .destructive, isBusy: model.busy.contains(AppModel.key(row))) { model.kill(row) }
                    .help("Stop this server and the script that started it")
            case .container:
                if let container = model.container(onPort: row.id) {
                    ActionButton(title: "Stop container", role: .destructive, isBusy: model.busy.contains(container.id)) {
                        model.perform(.stop, on: container)
                    }
                    .help("Stop \(container.name)")
                }
            case .taken, .stopped:
                Button("Remove") { model.remove(ports: [row.id]) }.help("Remove from this list")
            }
            Menu {
                Button("Copy address") { Pasteboard.copy(row.server.url) }
                Button("Copy worktree path") { Pasteboard.copy(row.server.worktree) }
                Button("Show worktree in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: row.server.worktree)
                }
                if row.status.isRunning {
                    Divider()
                    Button("Remove from list") { model.remove(ports: [row.id]) }
                }
            } label: {
                Image(systemName: "ellipsis").accessibilityLabel("More actions")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .fixedSize()
    }
}

private struct DetectedRowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let server: DetectedServer
    let kill: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            PortNumber(port: server.listener.port)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(server.name).font(.title3.weight(.medium)).lineLimit(1)
                    Text(server.listener.name).foregroundStyle(.secondary)
                }
                BranchLine(git: server.git, path: server.listener.directory ?? server.listener.executable)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if let url = server.url {
                    Button("Open") { openURL(url) }.help(url.absoluteString)
                }
                ActionButton(title: "Kill", role: .destructive, isBusy: model.busy.contains(server.id), action: kill)
            }
            .fixedSize()
        }
        .padding(.vertical, 14)
    }
}

private struct BranchLine: View {
    let git: GitInfo?
    let path: String

    var body: some View {
        HStack(spacing: 12) {
            if let git {
                Label {
                    Text(git.isDetached ? "Detached at \(git.branch)" : git.branch).textSelection(.enabled)
                } icon: {
                    Image(systemName: "arrow.triangle.branch")
                }
                .labelStyle(TightLabelStyle())
                .foregroundStyle(.tint)
                .layoutPriority(1)
                .help(git.isLinkedWorktree ? "Branch, checked out in a linked worktree" : "Branch")
            }
            Text(path.abbreviatingHome)
                .foregroundStyle(.secondary)
                .truncationMode(.middle)
                .help(path)
        }
        .font(.callout)
        .lineLimit(1)
    }
}

private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}
