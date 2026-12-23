import Foundation

public enum CommandRunner {
    /// Apps opened from Finder don't inherit the shell's PATH.
    static let searchPath: [String] = {
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let common = [
            "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", NSHomeDirectory() + "/.docker/bin",
            NSHomeDirectory() + "/.orbstack/bin", "/Applications/Docker.app/Contents/Resources/bin",
            NSHomeDirectory() + "/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        var seen: Set<String> = []
        return (inherited + common).filter { seen.insert($0).inserted }
    }()

    public static func locate(_ tool: String) -> String? {
        searchPath.map { $0 + "/" + tool }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a command and returns its output, throwing the tool's own message when it fails.
    public static func run(
        _ tool: String, _ arguments: [String], timeout: TimeInterval = 20, mergeErrors: Bool = false
    ) async throws -> String {
        guard let path = locate(tool) else { throw PortManagerError("\(tool) isn’t installed.") }

        // Files instead of pipes: `colima start` leaves daemons behind that inherit the output
        // handles, so a pipe would never reach end of file.
        let folder = FileManager.default.temporaryDirectory.appending(path: "portmanager-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let outputFile = folder.appending(path: "out"), errorFile = folder.appending(path: "err")
        FileManager.default.createFile(atPath: outputFile.path, contents: nil)
        FileManager.default.createFile(atPath: errorFile.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputFile), errors = try FileHandle(forWritingTo: errorFile)
        defer { try? output.close(); try? errors.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["PATH": searchPath.joined(separator: ":")], uniquingKeysWith: { $1 })
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = mergeErrors ? output : errors

        let (exits, exit) = AsyncStream.makeStream(of: Int32.self)
        process.terminationHandler = { exit.yield($0.terminationStatus); exit.finish() }
        try process.run()
        let pid = process.processIdentifier
        let watchdog = Task {
            try await Task.sleep(for: .seconds(timeout))
            Darwin.kill(pid, SIGTERM)
            try await Task.sleep(for: .seconds(2))
            Darwin.kill(pid, SIGKILL)
        }
        let started = Date()
        var status: Int32 = -1
        // Unstructured so that a cancelled caller still waits for the process to end.
        status = await Task.detached { for await value in exits { return value }; return -1 }.value
        watchdog.cancel()

        let text = String(decoding: (try? Data(contentsOf: outputFile)) ?? Data(), as: UTF8.self)
        guard status == 0 else {
            if Date().timeIntervalSince(started) >= timeout {
                throw PortManagerError("\(tool) \(arguments.first ?? "") didn’t finish within \(Int(timeout)) seconds.")
            }
            let detail = String(decoding: (try? Data(contentsOf: errorFile)) ?? Data(), as: UTF8.self)
            let message = (detail.isEmpty ? text : detail).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PortManagerError(message.isEmpty ? "\(tool) failed with exit code \(status)." : String(message.suffix(800)))
        }
        return text
    }
}
