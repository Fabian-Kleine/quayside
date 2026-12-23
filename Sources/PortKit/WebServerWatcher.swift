import Foundation
import Network

/// Finds out which listeners speak HTTP, so watch mode doesn't list databases and debuggers.
/// Each process is asked once and the answer kept until it goes away.
public actor WebServerWatcher {
    /// Where dev servers usually run.
    public static let ports = 3000...8999

    private struct Entry {
        var scheme: String?
        var attempts = 0
        var nextAttempt = Date.distantPast
        var isProbing = false
    }

    /// A server may open its port before it can answer, so silence isn't final straight away.
    private static let maxAttempts = 4

    private var entries: [Listener: Entry] = [:]

    public init() {}

    /// The web servers known so far, with the scheme each one speaks. New listeners are probed in
    /// the background and turn up in a later call, so a slow server never holds up the list.
    public func webServers(in listeners: [Listener]) -> [Listener: String] {
        let candidates = Set(listeners.filter { Self.ports.contains($0.port) && DetectedServer.isCandidate($0) })
        entries = entries.filter { candidates.contains($0.key) }
        for listener in candidates {
            var entry = entries[listener] ?? Entry()
            guard entry.scheme == nil, !entry.isProbing, entry.attempts < Self.maxAttempts,
                  entry.nextAttempt <= .now else { continue }
            entry.isProbing = true
            entries[listener] = entry
            Task { record(await Self.scheme(onPort: listener.port), for: listener) }
        }
        return entries.compactMapValues(\.scheme)
    }

    private func record(_ scheme: String?, for listener: Listener) {
        guard var entry = entries[listener] else { return }
        entry.scheme = scheme
        entry.isProbing = false
        entry.attempts += 1
        entry.nextAttempt = .now + Double(entry.attempts * 5)
        entries[listener] = entry
    }

    /// Returns "http", "https", or nil if the port doesn't answer like a web server.
    static func scheme(onPort port: Int) async -> String? {
        let plain = await statusLine(onPort: port, tls: false)
        // Some HTTPS servers answer plain HTTP with a 400 that says to use HTTPS.
        if let plain, !plain.contains(" 400") { return "http" }
        if await statusLine(onPort: port, tls: true) != nil { return "https" }
        return plain == nil ? nil : "http"
    }

    /// Asks for `OPTIONS *`, which concerns the server as a whole, so no page gets built or run.
    private static func statusLine(onPort port: Int, tls: Bool, timeout: TimeInterval = 3) async -> String? {
        guard let number = UInt16(exactly: port), let endpoint = NWEndpoint.Port(rawValue: number) else { return nil }
        let queue = DispatchQueue(label: "portkit.probe")
        var options: NWProtocolTLS.Options?
        if tls {
            let accepting = NWProtocolTLS.Options()
            // Dev certificates are self-signed. Nothing private is sent, so any will do.
            sec_protocol_options_set_verify_block(accepting.securityProtocolOptions, { _, _, done in done(true) }, queue)
            options = accepting
        }
        let parameters = NWParameters(tls: options)
        parameters.preferNoProxies = true
        // "localhost" tries both IPv4 and IPv6; some dev servers only listen on one of them.
        let connection = NWConnection(host: "localhost", port: endpoint, using: parameters)
        defer { connection.cancel() }

        let (answers, answer) = AsyncStream.makeStream(of: String?.self)
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .waiting, .cancelled: answer.yield(nil)
            default: break
            }
        }
        let request = "OPTIONS * HTTP/1.1\r\nHost: localhost:\(port)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
        connection.receive(minimumIncompleteLength: 12, maximumLength: 64) { data, _, _, _ in
            let text = String(decoding: data ?? Data(), as: UTF8.self)
            answer.yield(text.hasPrefix("HTTP/") ? String(text.prefix(12)) : nil)
        }
        queue.asyncAfter(deadline: .now() + timeout) { answer.yield(nil) }
        connection.start(queue: queue)
        for await line in answers { return line }
        return nil
    }
}
