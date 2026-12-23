import Foundation

/// A Model Context Protocol server speaking newline-delimited JSON-RPC.
public final class MCPServer {
    private typealias JSON = [String: Any]

    private let registry: Registry
    private let listeners: () -> [Listener]
    private var clientName: String?

    public init(registry: Registry = Registry(), listeners: @escaping () -> [Listener] = ProcessTable.listeners) {
        self.registry = registry
        self.listeners = listeners
    }

    /// Handles one message and returns the reply, or nil for notifications.
    public func handle(_ line: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let message = object as? JSON, let method = message["method"] as? String else {
            // Replies to requests we never send need no answer.
            if let message = object as? JSON, message["result"] != nil || message["error"] != nil { return nil }
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]])
        }
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? JSON ?? [:]

        func reply(_ result: JSON) -> String? { encode(["jsonrpc": "2.0", "id": id, "result": result]) }
        func fail(_ code: Int, _ text: String) -> String? {
            encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]])
        }

        switch method {
        case "initialize":
            clientName = (params["clientInfo"] as? JSON).flatMap { $0["title"] as? String ?? $0["name"] as? String }
            let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            let requested = params["protocolVersion"] as? String ?? ""
            return reply([
                "protocolVersion": supported.contains(requested) ? requested : supported[0],
                "capabilities": ["tools": JSON()],
                "serverInfo": ["name": "port-manager", "title": "Quayside", "version": "0.1.0"],
                "instructions": Self.instructions,
            ])
        case "ping":
            return reply([:])
        case "tools/list":
            return reply(["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else { return fail(-32602, "Missing tool name") }
            let arguments = params["arguments"] as? JSON ?? [:]
            do {
                let result: JSON
                switch name {
                case "register_server": result = try register(arguments)
                case "list_servers": result = try list()
                case "unregister_server": result = try unregister(arguments)
                default: return fail(-32602, "Unknown tool: \(name)")
                }
                return reply(["content": [["type": "text", "text": encode(result) ?? "{}"]]])
            } catch {
                return reply(["content": [["type": "text", "text": error.localizedDescription]], "isError": true])
            }
        default:
            return fail(-32601, "Method not found: \(method)")
        }
    }

    // MARK: Tools

    private func register(_ arguments: JSON) throws -> JSON {
        let (url, port) = try LocalURL.parse(try string("url", in: arguments))
        let path = try string("worktree", in: arguments)
        var isDirectory: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw PortManagerError("“worktree” must be the absolute path of an existing directory. Got “\(path)”.")
        }
        let git = GitInfo.read(at: path)
        let worktree = git?.root ?? GitInfo.canonical(path)

        var pages: [AffectedPage] = []
        if let value = arguments["pages"], !(value is NSNull) {
            guard let entries = value as? [Any] else { throw PortManagerError("“pages” must be an array.") }
            for entry in entries {
                let fields = entry as? JSON
                guard let text = (entry as? String ?? fields?["path"] as? String)?.trimmed else {
                    throw PortManagerError("Each page needs a “path”, for example {\"path\": \"/checkout\"}.")
                }
                let resolved = try LocalURL.resolve(page: text, on: url)
                // Keep the readable spelling; full URLs are reduced to their path.
                var page = text.hasPrefix("/") ? text : "/" + text
                if text.contains("://") {
                    page = resolved.path(percentEncoded: true)
                    if page.isEmpty { page = "/" }
                    if let query = resolved.query(percentEncoded: true) { page += "?" + query }
                    if let fragment = resolved.fragment(percentEncoded: true) { page += "#" + fragment }
                }
                if !pages.contains(where: { $0.path == page }) {
                    pages.append(AffectedPage(path: page, note: (fields?["note"] as? String)?.trimmed))
                }
            }
        }

        let all = listeners()
        let folder = (worktree as NSString).lastPathComponent
        let name = (arguments["name"] as? String)?.trimmed
        let summary = (arguments["summary"] as? String)?.trimmed
        var server = RegisteredServer(
            port: port, url: url.absoluteString, name: name ?? git?.repository ?? folder, worktree: worktree,
            summary: summary, pages: pages, agent: clientName)
        // Only remember a process outside the worktree if it's the only candidate and not from another project.
        let onPort = all.filter { $0.port == port && !$0.isContainerProxy }
        server.process = (onPort.first { ServerStatus.resolve(server, listeners: [$0]).isRunning }
            ?? onPort.first { $0.directory.flatMap(GitInfo.root) == nil })?.process
        server = try registry.upsert(
            server, keepPages: arguments["pages"] == nil, keepSummary: summary == nil, keepName: name == nil)

        var result = describe(server, listeners: all)
        switch ServerStatus.resolve(server, listeners: all) {
        case .running, .container:
            break
        case .stopped:
            result["warning"] = "Nothing is listening on port \(port) yet. Start the server; it will show as running once the port opens."
        case .taken(let listener):
            result["warning"] = "Port \(port) is held by \(listener.name) (PID \(listener.process.pid)) running in \(listener.directory ?? "an unknown directory"), not in this worktree. Check which port your server really uses."
        }
        return result
    }

    private func list() throws -> JSON {
        let all = listeners()
        return ["servers": try registry.load().map { describe($0, listeners: all) }]
    }

    private func unregister(_ arguments: JSON) throws -> JSON {
        guard let port = (arguments["port"] as? NSNumber)?.intValue else { throw PortManagerError("“port” must be a number.") }
        guard try !registry.remove(ports: [port]).isEmpty else {
            throw PortManagerError("No server is registered on port \(port).")
        }
        return ["unregistered": port]
    }

    private func describe(_ server: RegisteredServer, listeners: [Listener]) -> JSON {
        var result: JSON = [
            "port": server.port, "url": server.url, "name": server.name, "worktree": server.worktree,
            "pages": server.pages.map { page in
                var entry: JSON = ["path": page.path]
                entry["note"] = page.note
                return entry
            },
        ]
        result["branch"] = GitInfo.read(at: server.worktree)?.branch
        result["summary"] = server.summary
        result["agent"] = server.agent
        result["status"] = switch ServerStatus.resolve(server, listeners: listeners) {
        case .running, .container: "running"
        case .taken: "port used by another process"
        case .stopped: "stopped"
        }
        return result
    }

    private func string(_ key: String, in arguments: JSON) throws -> String {
        guard let value = (arguments[key] as? String)?.trimmed else { throw PortManagerError("“\(key)” is required.") }
        return value
    }

    private func encode(_ object: JSON) -> String? {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Descriptions

    private static let instructions = """
        Quayside shows the user which local web servers are running and what to look at in each.
        After you start a web server (dev server, preview, API with a UI), call register_server with its URL, \
        the absolute path of the worktree it runs from, and the pages your changes affect. Call it again whenever \
        your work touches different pages. Before you choose a port, call list_servers to see which are in use. \
        Call unregister_server after you shut a server down for good.
        """

    private static var tools: [JSON] {
        [
            [
                "name": "register_server",
                "title": "Register a running web server",
                "description": "Show a local web server in the user's Quayside app, with links to the pages your changes affect. Call it once the server is up, and again when the affected pages change. Registering the same port and worktree again updates the entry; fields you leave out keep their value. The branch is read from the worktree.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string", "description": "Address of the server, including the port. Example: http://localhost:3000"],
                        "worktree": ["type": "string", "description": "Absolute path of the git worktree or project directory the server runs from."],
                        "name": ["type": "string", "description": "Short name of the app. Defaults to the repository name."],
                        "summary": ["type": "string", "description": "One sentence on what you changed."],
                        "pages": [
                            "type": "array",
                            "description": "Every page your changes affect, most important first. Replaces the previous list.",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "path": ["type": "string", "description": "Path that opens in a browser. Use real values, /products/42 rather than /products/[id]."],
                                    "note": ["type": "string", "description": "What to look at on this page, in a few words."],
                                ],
                                "required": ["path"],
                            ] as JSON,
                        ] as JSON,
                    ] as JSON,
                    "required": ["url", "worktree"],
                ] as JSON,
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            ],
            [
                "name": "list_servers",
                "title": "List registered web servers",
                "description": "List the web servers agents have registered on this Mac, with port, branch, worktree, affected pages and whether each is running.",
                "inputSchema": ["type": "object", "properties": JSON()] as JSON,
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ],
            [
                "name": "unregister_server",
                "title": "Unregister a web server",
                "description": "Remove a server from Quayside after you have shut it down. This does not stop the process.",
                "inputSchema": [
                    "type": "object",
                    "properties": ["port": ["type": "integer", "description": "Port the server was registered on."]],
                    "required": ["port"],
                ] as JSON,
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            ],
        ]
    }
}

private extension String {
    /// Trimmed text, or nil when nothing is left.
    var trimmed: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
