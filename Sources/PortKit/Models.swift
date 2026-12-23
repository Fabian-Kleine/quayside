import Foundation

public struct PortManagerError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A page the agent's changes touch, e.g. `/checkout`.
public struct AffectedPage: Codable, Hashable, Sendable {
    public var path: String
    public var note: String?

    public init(path: String, note: String? = nil) {
        self.path = path
        self.note = note
    }
}

/// A web server an agent has announced. One entry per port.
public struct RegisteredServer: Codable, Identifiable, Hashable, Sendable {
    public var port: Int
    public var url: String
    public var name: String
    /// Root of the git worktree, or the given directory when it is not in a repository.
    public var worktree: String
    public var summary: String?
    public var pages: [AffectedPage]
    public var agent: String?
    /// The process that held the port at registration. The start time guards against PID reuse.
    public var process: ProcessIdentity?
    public var registeredAt: Date
    public var updatedAt: Date

    public var id: Int { port }

    public init(
        port: Int, url: String, name: String, worktree: String, summary: String? = nil,
        pages: [AffectedPage] = [], agent: String? = nil, process: ProcessIdentity? = nil,
        registeredAt: Date = .now, updatedAt: Date = .now
    ) {
        self.port = port
        self.url = url
        self.name = name
        self.worktree = worktree
        self.summary = summary
        self.pages = pages
        self.agent = agent
        self.process = process
        self.registeredAt = registeredAt
        self.updatedAt = updatedAt
    }

    public func url(for page: AffectedPage) -> URL? {
        guard let base = URL(string: url) else { return nil }
        return try? LocalURL.resolve(page: page.path, on: base)
    }
}

/// Validation for addresses supplied by agents. Only servers on this machine are accepted,
/// because the app turns these strings into links the user clicks.
public enum LocalURL {
    public static func parse(_ string: String) throws -> (url: URL, port: Int) {
        let text = string.contains("://") ? string : "http://" + string
        guard var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased()
        else { throw PortManagerError("“\(string)” is not an http or https URL.") }
        guard isLocal(host) else {
            throw PortManagerError("“\(host)” is not a local address. Use a URL such as http://localhost:3000.")
        }
        parts.scheme = scheme
        parts.user = nil
        parts.password = nil
        if host == "0.0.0.0" || host == "[::]" || host == "::" { parts.host = "localhost" }
        let port = parts.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port), let url = parts.url else {
            throw PortManagerError("“\(string)” does not have a valid port.")
        }
        return (url, port)
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if ["localhost", "0.0.0.0", "::1", "::"].contains(host) { return true }
        if host.hasSuffix(".localhost") || host.hasSuffix(".test") || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets[0] == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    /// Turns a page path into a full URL, refusing anything that would leave the server.
    public static func resolve(page: String, on base: URL) throws -> URL {
        let text = page.contains("://") || page.hasPrefix("/") ? page : "/" + page
        guard let url = URL(string: text, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host, url.port == base.port
        else { throw PortManagerError("Page “\(page)” is not a path on \(base.absoluteString).") }
        return url
    }
}
