import Foundation
import Testing
@testable import PortKit

private func temporaryFolder() throws -> String {
    let url = FileManager.default.temporaryDirectory.appending(path: "portkit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return GitInfo.canonical(url.path)
}

@discardableResult
private func shell(_ script: String, in folder: String) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script]
    process.currentDirectoryURL = URL(fileURLWithPath: folder)
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
}

private func listener(_ port: Int, pid: Int32 = 100, name: String = "node", in folder: String? = nil) -> Listener {
    Listener(port: port, process: ProcessIdentity(pid: pid, startedAt: 1), name: name, directory: folder)
}

@Suite struct URLTests {
    @Test func acceptsLocalAddresses() throws {
        #expect(try LocalURL.parse("localhost:3000").port == 3000)
        #expect(try LocalURL.parse("http://0.0.0.0:5173/app").url.absoluteString == "http://localhost:5173/app")
        #expect(try LocalURL.parse("http://[::1]:8080").port == 8080)
        #expect(try LocalURL.parse("https://shop.localhost").port == 443)
    }

    @Test(arguments: ["https://example.com:3000", "file:///etc/passwd", "javascript:alert(1)", "http://127.0.0.1.evil.com", "http://localhost@evil.com:3000", ""])
    func rejectsEverythingElse(_ text: String) {
        #expect(throws: PortManagerError.self) { try LocalURL.parse(text) }
    }

    @Test func pagesStayOnTheServer() throws {
        let base = try LocalURL.parse("http://localhost:3000/base").url
        #expect(try LocalURL.resolve(page: "cart?x=1#top", on: base).absoluteString == "http://localhost:3000/cart?x=1#top")
        for page in ["//evil.com", "https://evil.com/a", "http://localhost:4000/a"] {
            #expect(throws: PortManagerError.self) { try LocalURL.resolve(page: page, on: base) }
        }
    }
}

@Suite struct GitTests {
    @Test func readsMainCheckoutAndLinkedWorktree() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let setup = try shell("""
            git init -q -b main shop && cd shop && mkdir -p web/src &&
            git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x &&
            git worktree add -q -b feat/checkout .worktrees/checkout && git worktree add -q --detach ../loose
            """, in: folder)
        setup.waitUntilExit()
        #expect(setup.terminationStatus == 0)

        let main = try #require(GitInfo.read(at: folder + "/shop/web/src"))
        #expect(main.root == folder + "/shop" && main.branch == "main" && !main.isLinkedWorktree)
        let linked = try #require(GitInfo.read(at: folder + "/shop/.worktrees/checkout"))
        #expect(linked.branch == "feat/checkout" && linked.repository == "shop" && linked.isLinkedWorktree)
        let loose = try #require(GitInfo.read(at: folder + "/loose"))
        #expect(loose.isDetached && loose.branch.count == 7)

        // A nested worktree is a separate project from the checkout around it.
        #expect(ServerStatus.isInside(folder + "/shop/web", main.root))
        #expect(!ServerStatus.isInside(linked.root, main.root))
    }
}

@Suite struct StatusTests {
    let server = RegisteredServer(port: 3000, url: "http://localhost:3000", name: "a", worktree: "/work/a",
                                  process: ProcessIdentity(pid: 7, startedAt: 1))

    @Test func distinguishesOwnersOfThePort() {
        #expect(ServerStatus.resolve(server, listeners: [listener(3001, in: "/work/a")]) == .stopped)
        #expect(ServerStatus.resolve(server, listeners: [listener(3000, pid: 7)]).isRunning)
        #expect(ServerStatus.resolve(server, listeners: [listener(3000, in: "/work/a/web")]).isRunning)
        let other = listener(3000, in: "/work/ab")
        #expect(ServerStatus.resolve(server, listeners: [other]) == .taken(other))
        let proxy = listener(3000, name: "ssh", in: "/")
        #expect(ServerStatus.resolve(server, listeners: [proxy]) == .container(proxy))
    }
}

@Suite struct WatchTests {
    @Test func listsWebServersOutsideGit() {
        let web = listener(3000, pid: 1, in: "/work/site"), database = listener(5432, pid: 2, in: "/work/data")
        let found = DetectedServer.find(in: [web, database], claimed: [], web: [web: "https"])
        #expect(found.map(\.name) == ["site"])
        #expect(found.first?.url?.absoluteString == "https://localhost:3000")
        #expect(DetectedServer.find(in: [web], claimed: [web.process], web: [web: "http"]).isEmpty)
        #expect(DetectedServer.find(in: [web], claimed: []).isEmpty)
    }

    /// Real servers on real ports: one speaking HTTP, one that isn't a web server, one out of range.
    @Test func recognisesHTTPInRange() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try Data("""
            const web = () => require('http').createServer((q, r) => r.end('hi'));
            web().listen(8941, '::1');
            require('net').createServer(s => { s.on('error', () => {}); s.end('-ERR no\\r\\n and more text'); }).listen(8942, '127.0.0.1');
            web().listen(9043, '127.0.0.1');
            """.utf8).write(to: URL(fileURLWithPath: folder + "/server.js"))
        guard let node = CommandRunner.locate("node") else { return }
        let process = try shell("exec '\(node)' server.js", in: folder)
        defer { process.terminate() }

        func current() -> [Listener] { ProcessTable.listeners().filter { $0.directory == folder } }
        for _ in 0..<100 where current().count < 3 { try await Task.sleep(for: .milliseconds(50)) }
        let listeners = current()
        try #require(listeners.count == 3)

        let watcher = WebServerWatcher()
        var found = await watcher.webServers(in: listeners)
        for _ in 0..<60 where found.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            found = await watcher.webServers(in: listeners)
        }
        #expect(found.map { "\($0.value):\($0.key.port)" } == ["http:8941"])
        #expect(await WebServerWatcher.scheme(onPort: 8942) == nil)
        #expect(await watcher.webServers(in: []).isEmpty)
    }

    @Test func recognisesHTTPS() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        guard let node = CommandRunner.locate("node") else { return }
        let process = try shell("""
            openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out c.pem -days 1 -subj /CN=localhost &&
            exec '\(node)' -e "const f=require('fs');require('https').createServer({key:f.readFileSync('k.pem'),cert:f.readFileSync('c.pem')},(q,r)=>r.end()).listen(8943,'127.0.0.1')"
            """, in: folder)
        defer { process.terminate() }
        for _ in 0..<200 where !ProcessTable.listeners().contains(where: { $0.port == 8943 }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await WebServerWatcher.scheme(onPort: 8943) == "https")
    }
}

@Suite struct RegistryTests {
    @Test func parallelWritersLoseNothing() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let registry = Registry(file: URL(fileURLWithPath: folder + "/r.json"))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for port in 4000..<4040 {
                group.addTask {
                    try registry.upsert(
                        RegisteredServer(port: port, url: "http://localhost:\(port)", name: "x", worktree: "/w"),
                        keepPages: false, keepSummary: false, keepName: false)
                }
            }
            try await group.waitForAll()
        }
        #expect(try registry.load().count == 40)
    }

    @Test func damagedFileIsReportedNotOverwritten() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let file = URL(fileURLWithPath: folder + "/r.json")
        try Data("oops".utf8).write(to: file)
        #expect(throws: PortManagerError.self) { try Registry(file: file).remove(ports: [1]) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "oops")
    }
}

@Suite struct MCPTests {
    private func call(_ server: MCPServer, _ method: String, _ params: [String: Any]) throws -> [String: Any] {
        let request = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let reply = try #require(server.handle(String(decoding: request, as: UTF8.self)))
        #expect(!reply.contains("\n"))
        return try #require(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
    }

    private func tool(_ server: MCPServer, _ name: String, _ arguments: [String: Any]) throws -> (text: String, failed: Bool) {
        let result = try #require(try call(server, "tools/call", ["name": name, "arguments": arguments])["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (try #require(content.first?["text"] as? String), result["isError"] as? Bool ?? false)
    }

    @Test func registersUpdatesAndUnregisters() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let registry = Registry(file: URL(fileURLWithPath: folder + "/r.json"))
        let server = MCPServer(registry: registry, listeners: { [listener(3000, in: folder)] })

        let hello = try call(server, "initialize", ["protocolVersion": "2025-06-18", "clientInfo": ["name": "claude-code"]])
        #expect((hello["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
        #expect(server.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)

        let first = try tool(server, "register_server", [
            "url": "http://localhost:3000", "worktree": folder, "summary": "New form",
            "pages": [["path": "/checkout", "note": "form"], ["path": "http://localhost:3000/cart?a=1"]],
        ])
        #expect(!first.failed && first.text.contains(#""status":"running""#) && !first.text.contains("warning"))
        var saved = try #require(try registry.load().first)
        #expect(saved.pages.map(\.path) == ["/checkout", "/cart?a=1"])
        #expect(saved.agent == "claude-code" && saved.process?.pid == 100)

        // Omitted fields survive an update; an empty list clears the pages.
        _ = try tool(server, "register_server", ["url": "http://localhost:3000", "worktree": folder])
        saved = try #require(try registry.load().first)
        #expect(saved.pages.count == 2 && saved.summary == "New form")
        _ = try tool(server, "register_server", ["url": "http://localhost:3000", "worktree": folder, "pages": [Any]()])
        #expect(try registry.load().first?.pages.isEmpty == true)

        #expect(try tool(server, "register_server", ["url": "http://localhost:9", "worktree": folder]).text.contains("Nothing is listening"))
        #expect(try tool(server, "register_server", ["url": "http://example.com", "worktree": folder]).failed)
        #expect(try tool(server, "register_server", ["url": "http://localhost:1", "worktree": "relative"]).failed)
        #expect(try !tool(server, "unregister_server", ["port": 3000]).failed)
        #expect(try tool(server, "unregister_server", ["port": 3000]).failed)
    }

    @Test func reportsProtocolErrors() throws {
        let server = MCPServer(listeners: { [] })
        #expect(server.handle("{nope")?.contains("-32700") == true)
        #expect((try call(server, "resources/list", [:])["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect(((try call(server, "tools/list", [:])["result"] as? [String: Any])?["tools"] as? [Any])?.count == 3)
    }
}

@Suite struct ContainerTests {
    @Test func parsesPorts() {
        let ports = ContainerRuntime.parsePorts("0.0.0.0:8000-8001->80-81/tcp, [::]:8000-8001->80-81/tcp, 9000/tcp, 127.0.0.1:53->53/udp")
        #expect(ports.map(\.host) == [53, 8000, 8001])
        #expect(ports.map(\.container) == [53, 80, 81])
        #expect(ports.map(\.isTCP) == [false, true, true])
        #expect(ContainerRuntime.parsePorts("").isEmpty)
    }

    @Test func parsesProfiles() {
        let line = #"{"name":"default","status":"Stopped","arch":"aarch64","cpus":2,"memory":2147483648,"disk":107374182400,"runtime":"docker"}"#
        #expect(ContainerRuntime.parseProfiles(line + "\n").first?.context == "colima")
    }
}

@Suite struct KillerTests {
    @Test func recognisesRunnersButNotAgents() {
        for line in [["npm run dev"], ["node", "/x/node_modules/.bin/next", "dev"], ["/usr/bin/python3", "-m", "uvicorn", "a:b"], ["node", "/x/npm-cli.js", "start"]] {
            #expect(ProcessKiller.isRunner(line))
        }
        for line in [["claude"], ["node", "/x/bin/codex"], ["node", "server.js"], ["zsh"], ["node", "/x/turbo", "dev"], []] {
            #expect(!ProcessKiller.isRunner(line))
        }
        #expect(ProcessKiller.isShellCommand(["/bin/zsh", "-lc", "x"]) && !ProcessKiller.isShellCommand(["-zsh"]))
    }

    /// A stubborn server under a runner that would restart it, itself under an "agent" shell.
    @Test func killsRunnerAndServerButNotTheParent() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try Data("""
            const net = require('net');
            process.on('SIGTERM', () => {});
            net.createServer().listen(0, '127.0.0.1');
            """.utf8).write(to: URL(fileURLWithPath: folder + "/server.js"))
        try Data("""
            const { spawn } = require('child_process');
            const go = () => spawn(process.execPath, ['server.js']).on('exit', go);
            go();
            """.utf8).write(to: URL(fileURLWithPath: folder + "/nodemon.js"))
        guard let node = CommandRunner.locate("node") else { return }
        let agent = try shell("'\(node)' nodemon.js & sleep 60 & wait", in: folder)
        defer { agent.terminate() }

        func current() -> [Listener] { ProcessTable.listeners().filter { $0.directory == folder } }
        for _ in 0..<100 where current().isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let running = try #require(current().first)
        #expect(running.name == "node" && running.port > 0)

        try await ProcessKiller.kill([running], grace: .milliseconds(500))
        try await Task.sleep(for: .milliseconds(500))
        #expect(current().isEmpty)
        #expect(agent.isRunning)
    }

    @Test func refusesContainerProxies() async {
        await #expect(throws: PortManagerError.self) { try await ProcessKiller.kill([listener(5432, name: "ssh")]) }
    }
}

@Suite struct CommandTests {
    @Test func backgroundChildrenDoNotBlock() async throws {
        let start = Date()
        #expect(try await CommandRunner.run("sh", ["-c", "sleep 5 & echo hi"]) == "hi\n")
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func surfacesErrorsAndTimeouts() async {
        await #expect(throws: PortManagerError.self) { try await CommandRunner.run("sh", ["-c", "echo bad >&2; exit 3"]) }
        await #expect(throws: PortManagerError.self) { try await CommandRunner.run("sleep", ["10"], timeout: 0.3) }
    }
}
