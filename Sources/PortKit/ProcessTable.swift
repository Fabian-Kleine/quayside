import Darwin
import Foundation

public struct ProcessIdentity: Codable, Hashable, Sendable {
    public var pid: Int32
    /// Microseconds since 1970.
    public var startedAt: UInt64

    public init(pid: Int32, startedAt: UInt64) {
        self.pid = pid
        self.startedAt = startedAt
    }
}

/// A process holding a TCP port open.
public struct Listener: Hashable, Sendable {
    public var port: Int
    public var process: ProcessIdentity
    public var name: String
    public var executable: String
    public var directory: String?

    public init(port: Int, process: ProcessIdentity, name: String, executable: String = "", directory: String? = nil) {
        self.port = port
        self.process = process
        self.name = name
        self.executable = executable
        self.directory = directory
    }

    /// Forwards container ports to the Mac. Killing one would cut off every container.
    public var isContainerProxy: Bool {
        ["ssh", "limactl", "colima", "gvproxy", "vpnkit-bridge"].contains(name)
            || name.hasPrefix("com.docker") || name.hasPrefix("OrbStack")
    }
}

/// Reads the kernel's process table through libproc. It only sees the current user's processes.
public enum ProcessTable {
    public static func listeners() -> [Listener] {
        var found: [Listener] = []
        for pid in allPIDs() {
            let ports = listeningPorts(of: pid)
            guard !ports.isEmpty, let info = info(of: pid) else { continue }
            let path = executable(of: pid)
            let directory = directory(of: pid)
            for port in ports.sorted() {
                found.append(Listener(
                    port: port, process: info.identity,
                    name: path.isEmpty ? info.name : (path as NSString).lastPathComponent,
                    executable: path, directory: directory))
            }
        }
        return found.sorted { ($0.port, $0.process.pid) < ($1.port, $1.process.pid) }
    }

    struct Info {
        var identity: ProcessIdentity
        var parent: Int32
        var uid: uid_t
        var name: String
        var isZombie: Bool
    }

    static func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(Int(max(0, filled))).filter { $0 > 0 }
    }

    static func info(of pid: Int32) -> Info? {
        var raw = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &raw, size) == size else { return nil }
        let name = withUnsafeBytes(of: raw.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return Info(
            identity: ProcessIdentity(pid: pid, startedAt: raw.pbi_start_tvsec * 1_000_000 + raw.pbi_start_tvusec),
            parent: Int32(bitPattern: raw.pbi_ppid), uid: raw.pbi_uid, name: name,
            isZombie: raw.pbi_status == UInt32(SZOMB))
    }

    /// True only if this exact process is still running, not a newer one with the same PID.
    static func isAlive(_ process: ProcessIdentity) -> Bool {
        guard let info = info(of: process.pid) else { return false }
        return info.identity == process && !info.isZombie
    }

    static func executable(of pid: Int32) -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : ""
    }

    static func directory(of pid: Int32) -> String? {
        var raw = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &raw, size) == size else { return nil }
        let path = withUnsafeBytes(of: raw.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    static func arguments(of pid: Int32) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // Layout: argc, executable path, NUL padding, then argc NUL-terminated strings.
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < count, index < size {
            let end = buffer[index..<size].firstIndex(of: 0) ?? size
            result.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end + 1
        }
        return result
    }

    private static func listeningPorts(of pid: Int32) -> Set<Int> {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        guard filled > 0 else { return [] }

        var ports: Set<Int> = []
        for descriptor in descriptors.prefix(Int(filled) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_kind == Int32(SOCKINFO_TCP),
                  socket.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN)
            else { continue }
            let port = UInt16(truncatingIfNeeded: socket.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).byteSwapped
            if port > 0 { ports.insert(Int(port)) }
        }
        return ports
    }
}
