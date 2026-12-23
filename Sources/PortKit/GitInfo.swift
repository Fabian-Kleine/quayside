import Foundation

/// Branch and worktree details, read straight from the `.git` files so polling stays cheap.
public struct GitInfo: Hashable, Sendable {
    public var root: String
    /// Branch name, or a short commit hash when HEAD is detached.
    public var branch: String
    public var isDetached: Bool
    /// Name of the main repository, shared by all its worktrees.
    public var repository: String
    public var isLinkedWorktree: Bool

    public static func read(at path: String) -> GitInfo? {
        guard let root = root(of: path) else { return nil }
        let rootURL = URL(fileURLWithPath: root)
        var gitDir = rootURL.appending(path: ".git")
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: gitDir.path, isDirectory: &isDirectory)
        if !isDirectory.boolValue {
            guard let pointer = text(gitDir), pointer.hasPrefix("gitdir:") else { return nil }
            gitDir = resolve(String(pointer.dropFirst(7)).trimmingCharacters(in: .whitespaces), from: rootURL)
        }
        guard let head = text(gitDir.appending(path: "HEAD")) else { return nil }

        var repository = rootURL.lastPathComponent
        var linked = false
        if let common = text(gitDir.appending(path: "commondir")) {
            linked = true
            let commonDir = resolve(common, from: gitDir)
            let owner = commonDir.lastPathComponent == ".git" ? commonDir.deletingLastPathComponent() : commonDir
            repository = owner.lastPathComponent
            if repository.hasSuffix(".git") { repository.removeLast(4) }
        }

        let prefix = "ref: refs/heads/"
        let detached = !head.hasPrefix(prefix)
        return GitInfo(
            root: root, branch: detached ? String(head.prefix(7)) : String(head.dropFirst(prefix.count)),
            isDetached: detached, repository: repository, isLinkedWorktree: linked)
    }

    public static func root(of path: String) -> String? {
        var url = URL(fileURLWithPath: canonical(path))
        while true {
            if FileManager.default.fileExists(atPath: url.appending(path: ".git").path) { return url.path }
            if url.path == "/" { return nil }
            url.deleteLastPathComponent()
        }
    }

    /// Resolves symlinks the way the kernel reports paths (`/tmp` becomes `/private/tmp`).
    public static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    private static func text(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolve(_ path: String, from base: URL) -> URL {
        (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appending(path: path)).standardizedFileURL
    }
}
