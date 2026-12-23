import Foundation

public struct Container: Identifiable, Hashable, Sendable {
    public struct PublishedPort: Hashable, Sendable {
        public var host: Int
        public var container: Int
        public var isTCP: Bool
    }

    public var id: String
    public var name: String
    public var image: String
    public var state: String
    /// Docker's own wording, e.g. “Up 3 hours (healthy)”.
    public var status: String
    public var ports: [PublishedPort]
    /// Compose project, when there is one.
    public var project: String?
    public var service: String?
    /// Docker context the container lives in.
    public var context: String?

    public var isRunning: Bool { ["running", "restarting", "paused"].contains(state) }
}

public struct ContainerStats: Hashable, Sendable {
    public var cpu: String
    public var memory: String
}

public struct ColimaProfile: Identifiable, Hashable, Sendable, Decodable {
    public var name: String
    public var status: String
    public var arch: String
    public var cpus: Int
    public var memory: Int64
    public var disk: Int64
    public var runtime: String?

    public var id: String { name }
    public var isRunning: Bool { status == "Running" }
    public var context: String { name == "default" ? "colima" : "colima-" + name }
}

public struct ContainerSnapshot: Sendable {
    public var profiles: [ColimaProfile] = []
    public var containers: [Container] = []
    public var hasDocker = true
    /// Set when no Docker engine answered.
    public var problem: String?
    public init() {}
}

public enum ContainerAction: String, Sendable {
    case start, stop, restart
}

public enum ContainerRuntime {
    public static func snapshot() async -> ContainerSnapshot {
        var snapshot = ContainerSnapshot()
        if CommandRunner.locate("colima") != nil,
           let output = try? await CommandRunner.run("colima", ["list", "--json"]) {
            snapshot.profiles = parseProfiles(output)
        }
        guard CommandRunner.locate("docker") != nil else {
            snapshot.hasDocker = false
            return snapshot
        }

        // The active context covers Docker Desktop, OrbStack and the like. Running Colima
        // profiles are asked as well, since only one context can be active.
        var contexts = snapshot.profiles.filter { $0.isRunning && $0.runtime == "docker" }.map(\.context)
        if let active = try? await CommandRunner.run("docker", ["context", "show"], timeout: 5)
            .trimmingCharacters(in: .whitespacesAndNewlines), !contexts.contains(active) {
            let stoppedColima = snapshot.profiles.contains { !$0.isRunning && $0.context == active }
            if !stoppedColima { contexts.append(active) }
        }

        var seen: Set<String> = []
        var answered = false
        for context in contexts {
            do {
                let output = try await CommandRunner.run(
                    "docker", ["--context", context, "ps", "--all", "--no-trunc", "--format", format], timeout: 10)
                answered = true
                snapshot.containers += parseContainers(output, context: context).filter { seen.insert($0.id).inserted }
            } catch {
                snapshot.problem = error.localizedDescription
            }
        }
        if answered { snapshot.problem = nil }
        snapshot.containers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return snapshot
    }

    public static func perform(_ action: ContainerAction, on container: Container) async throws {
        _ = try await CommandRunner.run("docker", scope(container) + [action.rawValue, container.id], timeout: 60)
    }

    public static func logs(of container: Container, lines: Int = 500) async throws -> String {
        let text = try await CommandRunner.run(
            "docker", scope(container) + ["logs", "--tail", String(lines), container.id], mergeErrors: true)
        return text.replacing(/\u{1B}\[[0-9;?]*[ -\/]*[@-~]/, with: "")
    }

    /// CPU and memory per container ID. Docker samples for about two seconds.
    public static func stats(for containers: [Container]) async -> [String: ContainerStats] {
        var result: [String: ContainerStats] = [:]
        for (_, group) in Dictionary(grouping: containers.filter { $0.state == "running" }, by: \.context) {
            guard let output = try? await CommandRunner.run(
                "docker", scope(group[0]) + ["stats", "--no-stream", "--no-trunc", "--format", "{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}"]
                    + group.map(\.id)) else { continue }
            for line in output.split(separator: "\n") {
                let fields = line.split(separator: "\t").map(String.init)
                guard fields.count == 3 else { continue }
                let memory = fields[2].components(separatedBy: " / ")[0]
                result[fields[0]] = ContainerStats(cpu: fields[1], memory: memory)
            }
        }
        return result
    }

    public static func setColima(_ profile: ColimaProfile, running: Bool) async throws {
        _ = try await CommandRunner.run(
            "colima", [running ? "start" : "stop", "--profile", profile.name], timeout: running ? 600 : 120)
    }

    private static func scope(_ container: Container) -> [String] {
        container.context.map { ["--context", $0] } ?? []
    }

    // MARK: Parsing

    private static let format = """
        {"id":{{json .ID}},"name":{{json .Names}},"image":{{json .Image}},"state":{{json .State}},\
        "status":{{json .Status}},"ports":{{json .Ports}},\
        "project":{{json (.Label "com.docker.compose.project")}},"service":{{json (.Label "com.docker.compose.service")}}}
        """

    static func parseProfiles(_ output: String) -> [ColimaProfile] {
        output.split(separator: "\n").compactMap { try? JSONDecoder().decode(ColimaProfile.self, from: Data($0.utf8)) }
    }

    static func parseContainers(_ output: String, context: String?) -> [Container] {
        struct Row: Decodable {
            var id, name, image, state, status, ports, project, service: String
        }
        return output.split(separator: "\n").compactMap { line in
            guard let row = try? JSONDecoder().decode(Row.self, from: Data(line.utf8)) else { return nil }
            return Container(
                id: row.id, name: row.name, image: row.image, state: row.state, status: row.status,
                ports: parsePorts(row.ports), project: row.project.isEmpty ? nil : row.project,
                service: row.service.isEmpty ? nil : row.service, context: context)
        }
    }

    /// Parses `0.0.0.0:8000-8002->80-82/tcp, [::]:5432->5432/tcp, 9000/tcp`, keeping published ports.
    static func parsePorts(_ text: String) -> [Container.PublishedPort] {
        var result: [Container.PublishedPort] = []
        for entry in text.components(separatedBy: ", ") {
            let sides = entry.components(separatedBy: "->")
            guard sides.count == 2, let hostPart = sides[0].split(separator: ":").last else { continue }
            let target = sides[1].split(separator: "/")
            guard let host = range(hostPart), let container = target.first.flatMap(range) else { continue }
            for (outer, inner) in zip(host, container) {
                let port = Container.PublishedPort(host: outer, container: inner, isTCP: target.last == "tcp")
                if !result.contains(port) { result.append(port) }
            }
        }
        return result.sorted { $0.host < $1.host }
    }

    private static func range(_ text: Substring) -> ClosedRange<Int>? {
        let bounds = text.split(separator: "-").compactMap { Int($0) }
        guard let low = bounds.first, let high = bounds.last, low <= high else { return nil }
        return low...high
    }
}
