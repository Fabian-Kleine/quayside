import Foundation

public enum ServerStatus: Hashable, Sendable {
    /// Running, held by these processes.
    case running([Listener])
    /// Running inside a container; the listener only forwards the port.
    case container(Listener)
    /// Something from another project now holds the port.
    case taken(Listener)
    case stopped

    public var isRunning: Bool {
        switch self {
        case .running, .container: true
        case .taken, .stopped: false
        }
    }

    public static func resolve(_ server: RegisteredServer, listeners: [Listener]) -> ServerStatus {
        let onPort = listeners.filter { $0.port == server.port }
        guard let first = onPort.first else { return .stopped }
        let own = onPort.filter { listener in
            guard !listener.isContainerProxy else { return false }
            if listener.process == server.process { return true }
            return listener.directory.map { isInside($0, server.worktree) } ?? false
        }
        if !own.isEmpty { return .running(own) }
        if let proxy = onPort.first(where: \.isContainerProxy) { return .container(proxy) }
        return .taken(first)
    }

    /// Whether `path` belongs to the project rooted at `root`. A worktree nested inside
    /// another checkout (such as `.worktrees/x`) counts as its own project.
    static func isInside(_ path: String, _ root: String) -> Bool {
        guard path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return false }
        guard GitInfo.root(of: root) == root, let gitRoot = GitInfo.root(of: path) else { return true }
        return gitRoot == root
    }
}

/// A server nobody registered: one running out of a git checkout, or any web server found by watch mode.
public struct DetectedServer: Identifiable, Hashable, Sendable {
    public var listener: Listener
    public var git: GitInfo?
    /// "https" only when watch mode has seen the server speak it.
    public var scheme = "http"
    public var id: String { "\(listener.process.pid):\(listener.port)" }

    public var url: URL? { URL(string: "\(scheme)://localhost:\(listener.port)") }

    public var name: String {
        if let git { return git.repository }
        guard let directory = listener.directory, directory != "/" else { return listener.name }
        return (directory as NSString).lastPathComponent
    }

    /// `claimed` holds processes already shown under a registered server. `web` holds the servers
    /// found by watch mode, which are listed even outside a git checkout.
    public static func find(
        in listeners: [Listener], claimed: Set<ProcessIdentity>, web: [Listener: String] = [:]
    ) -> [DetectedServer] {
        listeners.compactMap { listener in
            guard !claimed.contains(listener.process), isCandidate(listener) else { return nil }
            let git = listener.directory.flatMap(GitInfo.read)
            let scheme = web[listener]
            guard git != nil || scheme != nil else { return nil }
            return DetectedServer(listener: listener, git: git, scheme: scheme ?? "http")
        }
    }

    static func isCandidate(_ listener: Listener) -> Bool {
        !listener.isContainerProxy && !isInstalledApp(listener.executable)
    }

    private static func isInstalledApp(_ path: String) -> Bool {
        // Xcode ships the system Python and Node-style tools people run servers with.
        if path.hasPrefix("/Applications/Xcode") { return false }
        return ["/Applications/", "/System/", NSHomeDirectory() + "/Applications/"].contains { path.hasPrefix($0) }
    }
}
