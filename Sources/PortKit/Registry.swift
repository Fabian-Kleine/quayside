import Foundation

/// The JSON file shared by the app and every running MCP helper.
/// Writers take an exclusive lock, so agents can register at the same time.
public struct Registry: Sendable {
    public let file: URL

    public init(file: URL? = nil) {
        if let file {
            self.file = file
        } else if let override = ProcessInfo.processInfo.environment["PORTMANAGER_REGISTRY"], !override.isEmpty {
            self.file = URL(fileURLWithPath: override)
        } else {
            self.file = URL.applicationSupportDirectory.appending(path: "PortManager/registry.json")
        }
    }

    private struct Contents: Codable {
        var version = 1
        var servers: [RegisteredServer] = []
    }

    public func load() throws -> [RegisteredServer] {
        try read().servers.sorted { $0.port < $1.port }
    }

    /// Adds a server, or replaces the one on the same port.
    /// Details left out are kept when the same worktree registers again.
    @discardableResult
    public func upsert(
        _ server: RegisteredServer, keepPages: Bool, keepSummary: Bool, keepName: Bool
    ) throws -> RegisteredServer {
        try mutate { servers in
            var server = server
            if let index = servers.firstIndex(where: { $0.port == server.port }) {
                let old = servers.remove(at: index)
                if old.worktree == server.worktree {
                    server.registeredAt = old.registeredAt
                    if keepPages { server.pages = old.pages }
                    if keepSummary { server.summary = old.summary }
                    if keepName { server.name = old.name }
                }
            }
            servers.append(server)
            return server
        }
    }

    @discardableResult
    public func remove(ports: Set<Int>) throws -> [RegisteredServer] {
        try mutate { servers in
            let removed = servers.filter { ports.contains($0.port) }
            servers.removeAll { ports.contains($0.port) }
            return removed
        }
    }

    private func read() throws -> Contents {
        guard FileManager.default.fileExists(atPath: file.path) else { return Contents() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Contents.self, from: Data(contentsOf: file))
        } catch {
            throw PortManagerError("The server list at \(file.path) can’t be read. Fix or delete the file. (\(error.localizedDescription))")
        }
    }

    private func mutate<T>(_ change: (inout [RegisteredServer]) throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        // A separate lock file, because the atomic write below replaces the registry's inode.
        let lock = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX) == 0 else {
            throw PortManagerError("Couldn’t lock \(file.path).")
        }
        defer { close(lock) }

        var contents = try read()
        let result = try change(&contents.servers)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(contents).write(to: file, options: .atomic)
        return result
    }
}
