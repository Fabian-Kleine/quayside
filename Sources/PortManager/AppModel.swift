import AppKit
import Observation
import PortKit

struct ServerRow: Identifiable, Hashable, Sendable {
    var server: RegisteredServer
    var git: GitInfo?
    var status: ServerStatus
    var id: Int { server.port }
    var project: String { git?.repository ?? (server.worktree as NSString).lastPathComponent }
}

@MainActor @Observable
final class AppModel {
    private(set) var servers: [ServerRow] = []
    private(set) var detected: [DetectedServer] = []
    private(set) var containers = ContainerSnapshot()
    private(set) var stats: [String: ContainerStats] = [:]
    private(set) var hasLoadedServers = false
    private(set) var hasLoadedContainers = false
    /// Shown in place, because it would otherwise come back with every refresh.
    private(set) var registryProblem: String?

    /// Keys of rows with an action in progress.
    private(set) var busy: Set<String> = []
    var errorMessage: String?

    /// Watch mode: also list web servers on the usual dev ports that don't run from a git checkout.
    var isWatching = UserDefaults.standard.bool(forKey: "watchMode") {
        didSet {
            guard isWatching != oldValue else { return }
            UserDefaults.standard.set(isWatching, forKey: "watchMode")
            Task { await refreshServers() }
        }
    }

    private let registry = Registry()
    private let watcher = WebServerWatcher()

    init() {
        Task {
            while true {
                await refreshServers()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        Task {
            while true {
                await refreshContainers()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    var runningCount: Int { servers.count { $0.status.isRunning } }
    var stoppedPorts: Set<Int> { Set(servers.filter { !$0.status.isRunning }.map(\.id)) }

    // MARK: Refreshing

    func refreshServers() async {
        let registry = registry, watcher = watcher, isWatching = isWatching
        let result = await Task.detached { () -> ([ServerRow], [DetectedServer], String?) in
            let listeners = ProcessTable.listeners()
            var registered: [RegisteredServer] = []
            var problem: String?
            do { registered = try registry.load() } catch { problem = error.localizedDescription }
            var claimed: Set<ProcessIdentity> = []
            let rows = registered.map { server in
                let status = ServerStatus.resolve(server, listeners: listeners)
                if case .running(let own) = status { claimed.formUnion(own.map(\.process)) }
                return ServerRow(server: server, git: GitInfo.read(at: server.worktree), status: status)
            }
            let web = isWatching ? await watcher.webServers(in: listeners) : [:]
            return (rows, DetectedServer.find(in: listeners, claimed: claimed, web: web), problem)
        }.value
        if servers != result.0 { servers = result.0 }
        if detected != result.1 { detected = result.1 }
        registryProblem = result.2
        hasLoadedServers = true
    }

    func refreshContainers() async {
        containers = await ContainerRuntime.snapshot()
        hasLoadedContainers = true
    }

    func refreshStats() async {
        stats = await ContainerRuntime.stats(for: containers.containers)
    }

    // MARK: Actions

    func container(onPort port: Int) -> Container? {
        containers.containers.first { $0.isRunning && $0.ports.contains { $0.host == port && $0.isTCP } }
    }

    func kill(_ row: ServerRow) {
        guard case .running(let listeners) = row.status else { return }
        kill(listeners, key: Self.key(row))
    }

    func kill(_ server: DetectedServer) {
        kill([server.listener], key: server.id)
    }

    private func kill(_ listeners: [Listener], key: String) {
        run(key) {
            try await ProcessKiller.kill(listeners)
            await self.refreshServers()
        }
    }

    func remove(ports: Set<Int>) {
        do { try registry.remove(ports: ports) } catch { errorMessage = error.localizedDescription }
        Task { await refreshServers() }
    }

    func perform(_ action: ContainerAction, on container: Container) {
        run(container.id) {
            try await ContainerRuntime.perform(action, on: container)
            await self.refreshContainers()
            await self.refreshServers()
        }
    }

    func setColima(_ profile: ColimaProfile, running: Bool) {
        run(Self.key(profile)) {
            try await ContainerRuntime.setColima(profile, running: running)
            await self.refreshContainers()
        }
    }

    static func key(_ row: ServerRow) -> String { "server:\(row.id)" }
    static func key(_ profile: ColimaProfile) -> String { "colima:\(profile.name)" }

    private func run(_ key: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard busy.insert(key).inserted else { return }
        Task {
            do { try await work() } catch { errorMessage = error.localizedDescription }
            busy.remove(key)
        }
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension String {
    var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
