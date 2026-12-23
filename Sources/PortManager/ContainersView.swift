import PortKit
import SwiftUI

struct ContainersView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showStoppedContainers") private var showStopped = false
    @State private var logsFor: Container?
    @State private var stopping: ColimaProfile?

    private var groups: [(name: String, containers: [Container])] {
        let visible = model.containers.containers.filter { showStopped || $0.isRunning }
        return Dictionary(grouping: visible) { $0.project ?? "" }
            .map { ($0.key, $0.value) }
            .sorted { a, b in
                // Compose projects first, single containers last.
                if a.name.isEmpty != b.name.isEmpty { return b.name.isEmpty }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    private var running: Int { model.containers.containers.count(where: \.isRunning) }
    private var stopped: Int { model.containers.containers.count - running }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !model.containers.profiles.isEmpty {
                    SectionHeading(title: "Colima")
                    ForEach(model.containers.profiles) { profile in
                        Divider()
                        ColimaRowView(profile: profile) { stopping = profile }
                    }
                }
                if let problem = model.containers.problem { ProblemBanner(text: problem) }
                ForEach(groups, id: \.name) { group in
                    SectionHeading(title: group.name.isEmpty ? "Single containers" : group.name)
                    ForEach(group.containers) { container in
                        Divider()
                        ContainerRowView(container: container) { logsFor = container }
                    }
                }
                if groups.isEmpty, model.hasLoadedContainers { emptyNote }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .overlay { if !model.hasLoadedContainers { ProgressView() } }
        .navigationTitle("Containers")
        .navigationSubtitle(running == 0 ? "None running" : "\(running) running")
        .toolbar {
            Toggle("Show stopped", isOn: $showStopped).toggleStyle(.checkbox).padding(.horizontal, 8)
        }
        .task {
            while !Task.isCancelled {
                await model.refreshContainers()
                await model.refreshStats()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .sheet(item: $logsFor) { LogsView(container: $0) }
        .confirmationDialog(
            "Stop Colima?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
            presenting: stopping
        ) { profile in
            Button("Stop Colima", role: .destructive) { model.setColima(profile, running: false) }
        } message: { profile in
            Text("Every container in the “\(profile.name)” profile stops too.")
        }
    }

    @ViewBuilder private var emptyNote: some View {
        let text: String? =
            if !model.containers.hasDocker { "The docker command isn’t installed, so containers can’t be listed." }
            else if model.containers.problem != nil { nil }
            else if !model.containers.profiles.isEmpty, !model.containers.profiles.contains(where: \.isRunning), model.containers.containers.isEmpty {
                "Start Colima to see its containers."
            }
            else if stopped > 0 { "No containers are running. Turn on “Show stopped” to see \(stopped) stopped." }
            else { "No containers yet. They appear here once you start one." }
        if let text { Text(text).foregroundStyle(.secondary).padding(.top, 22) }
    }
}

private struct ColimaRowView: View {
    @Environment(AppModel.self) private var model
    let profile: ColimaProfile
    let stop: () -> Void

    var body: some View {
        let isBusy = model.busy.contains(AppModel.key(profile))
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(profile.name).font(.title3.weight(.medium))
                    if isBusy {
                        StatusLabel(text: profile.isRunning ? "Stopping…" : "Starting, this can take a minute…", color: .orange)
                    } else {
                        StatusLabel(text: profile.status, color: profile.isRunning ? .green : .gray)
                    }
                }
                Text("\(profile.cpus) CPUs, \(profile.memory.formatted(.byteCount(style: .memory))) memory, \(profile.disk.formatted(.byteCount(style: .memory))) disk")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if profile.isRunning {
                ActionButton(title: "Stop", isBusy: isBusy, action: stop)
            } else {
                ActionButton(title: "Start", isBusy: isBusy) { model.setColima(profile, running: true) }
            }
        }
        .padding(.vertical, 14)
    }
}

private struct ContainerRowView: View {
    @Environment(AppModel.self) private var model
    let container: Container
    let showLogs: () -> Void

    var body: some View {
        let isBusy = model.busy.contains(container.id)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(container.service ?? container.name).font(.title3.weight(.medium)).lineLimit(1).help(container.name)
                    StatusLabel(text: container.status.isEmpty ? container.state.capitalized : container.status, color: color)
                }
                Text(container.image).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(container.image)
                if container.isRunning, !container.ports.isEmpty {
                    HStack(spacing: 14) {
                        ForEach(container.ports, id: \.self) { port in portLabel(port) }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if container.state == "running", let stats = model.stats[container.id] {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(stats.cpu) CPU")
                    Text(stats.memory)
                }
                .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            HStack(spacing: 8) {
                Button("Logs", action: showLogs)
                if container.isRunning {
                    ActionButton(title: "Stop", role: .destructive, isBusy: isBusy) { model.perform(.stop, on: container) }
                } else {
                    ActionButton(title: "Start", isBusy: isBusy) { model.perform(.start, on: container) }
                }
                Menu {
                    if container.isRunning { Button("Restart") { model.perform(.restart, on: container) }.disabled(isBusy) }
                    Button("Copy container ID") { Pasteboard.copy(container.id) }
                    Button("Copy name") { Pasteboard.copy(container.name) }
                } label: {
                    Image(systemName: "ellipsis").accessibilityLabel("More actions")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .fixedSize()
        }
        .padding(.vertical, 14)
    }

    @ViewBuilder private func portLabel(_ port: Container.PublishedPort) -> some View {
        let text = port.host == port.container ? String(port.host) : "\(port.host) (container port \(port.container))"
        if port.isTCP, let url = URL(string: "http://localhost:\(port.host)") {
            Link(text, destination: url).monospacedDigit().pointerStyle(.link).help("Open \(url.absoluteString)")
        } else {
            Text("\(text) UDP").monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var color: Color {
        if container.status.contains("(unhealthy)") { return .red }
        return switch container.state {
        case "running": .green
        case "restarting", "paused": .orange
        default: .gray
        }
    }
}

private struct LogsView: View {
    @Environment(\.dismiss) private var dismiss
    let container: Container
    @State private var text: String?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(container.name).font(.headline)
                    Text("Last 500 lines").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Copy") { Pasteboard.copy(text ?? "") }.disabled(text?.isEmpty ?? true)
                Button("Reload") { Task { await load() } }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            if let problem {
                ContentUnavailableView("Logs couldn’t be loaded", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if let text {
                if text.isEmpty {
                    ContentUnavailableView("No output yet", systemImage: "text.alignleft")
                } else {
                    // TextEditor stays fast with long logs, unlike a single selectable Text.
                    TextEditor(text: .constant(text)).font(.system(.callout, design: .monospaced))
                        .defaultScrollAnchor(.bottom)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 420, idealHeight: 520)
        .task { await load() }
    }

    private func load() async {
        do {
            text = try await ContainerRuntime.logs(of: container)
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}
