import Darwin
import Foundation

public enum ProcessKiller {
    /// Stops a server along with the runner that started it (`npm run dev`, `nodemon`, …),
    /// which would otherwise linger or restart it. Sends SIGTERM, then SIGKILL after `grace`.
    public static func kill(_ listeners: [Listener], grace: Duration = .seconds(3)) async throws {
        if let proxy = listeners.first(where: \.isContainerProxy) {
            throw PortManagerError("\(proxy.name) forwards ports for containers, so it can’t be killed here. Stop the container instead.")
        }
        var targets: Set<ProcessIdentity> = []
        for listener in listeners where ProcessTable.isAlive(listener.process) {
            targets.formUnion(tree(from: launcher(of: listener)))
        }
        targets = targets.filter { $0.pid > 1 && $0.pid != getpid() }

        try signal(targets, SIGTERM)
        let clock = ContinuousClock()
        let deadline = clock.now + grace
        while clock.now < deadline {
            if !targets.contains(where: ProcessTable.isAlive) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        try signal(targets, SIGKILL)
        for _ in 0..<20 {
            if !targets.contains(where: ProcessTable.isAlive) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PortManagerError("The process is still running after a forced kill.")
    }

    private static func signal(_ targets: Set<ProcessIdentity>, _ signal: Int32) throws {
        for target in targets where ProcessTable.isAlive(target) {
            if Darwin.kill(target.pid, signal) != 0, errno != ESRCH {
                throw PortManagerError("Couldn’t stop process \(target.pid): \(String(cString: strerror(errno))).")
            }
        }
    }

    /// Climbs from the listener to the topmost dev runner of the same project. Stops at anything
    /// it doesn't recognise, so the agent, terminal or editor above is never touched.
    static func launcher(of listener: Listener) -> ProcessIdentity {
        var top = listener.process
        var current = listener.process.pid
        let project = listener.directory.map { GitInfo.root(of: $0) ?? $0 }
        while let parent = ProcessTable.info(of: current)?.parent, parent > 1,
              let info = ProcessTable.info(of: parent), info.uid == getuid(),
              let directory = ProcessTable.directory(of: parent),
              (GitInfo.root(of: directory) ?? directory) == project {
            let arguments = ProcessTable.arguments(of: parent)
            if isRunner(arguments) {
                top = info.identity
            } else if !isShellCommand(arguments) || children(of: parent).count > 1 {
                // A shell running several jobs is hosting other servers too.
                break
            }
            current = parent
        }
        return top
    }

    private static let runners: Set<String> = [
        "npm", "npm-cli", "npx", "npx-cli", "pnpm", "pnpx", "yarn", "yarnpkg", "bun", "bunx", "nodemon", "tsx",
        "next", "vite", "astro", "nuxt", "nuxi", "remix", "webpack", "webpack-dev-server", "ng", "react-scripts",
        "flask", "uvicorn", "gunicorn", "manage",
    ]
    private static let interpreters = ["node", "bun", "python", "Python", "ruby"]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish"]

    /// Recognises `npm run dev`, `node …/bin/next dev`, `python -m uvicorn …` and the like.
    static func isRunner(_ arguments: [String]) -> Bool {
        guard let first = arguments.first else { return false }
        // npm rewrites its title, leaving the whole command line in the first argument.
        let command = baseName(first.hasPrefix("/") ? first : String(first.prefix { $0 != " " }))
        if runners.contains(command) { return true }
        guard interpreters.contains(where: command.hasPrefix) else { return false }
        let rest = arguments.dropFirst()
        if rest.first == "-m" { return rest.dropFirst().first.map(runners.contains) ?? false }
        return rest.first { !$0.hasPrefix("-") }.map { runners.contains(baseName($0)) } ?? false
    }

    static func isShellCommand(_ arguments: [String]) -> Bool {
        guard arguments.count > 1 else { return false }
        return shells.contains(baseName(arguments[0])) && arguments[1].hasPrefix("-") && arguments[1].contains("c")
    }

    private static func baseName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        for suffix in [".js", ".cjs", ".mjs", ".py"] where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    private static func children(of pid: Int32) -> [ProcessIdentity] {
        ProcessTable.allPIDs().compactMap(ProcessTable.info).filter { $0.parent == pid && !$0.isZombie }.map(\.identity)
    }

    private static func tree(from root: ProcessIdentity) -> Set<ProcessIdentity> {
        let byParent = Dictionary(grouping: ProcessTable.allPIDs().compactMap(ProcessTable.info), by: \.parent)
        var result: Set<ProcessIdentity> = [root]
        var queue = [root.pid]
        while let pid = queue.popLast() {
            for child in byParent[pid] ?? [] where result.insert(child.identity).inserted {
                queue.append(child.identity.pid)
            }
        }
        return result
    }
}
