import Darwin
import Foundation

/// Facts about running processes, read straight from the kernel.
public enum ProcInfo {
    public static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    public static func workingDirectory(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = MemoryLayout<proc_vnodepathinfo>.size
        let result = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(size))
        guard result == Int32(size) else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    /// argv of a process (KERN_PROCARGS2).
    public static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = 4
        // Skip the executable path and its padding.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var args: [String] = []
        while index < size, args.count < Int(argc) {
            var end = index
            while end < size, buffer[end] != 0 { end += 1 }
            args.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end + 1
        }
        return args
    }

    /// Environment a process was started with (KERN_PROCARGS2, after argv). Empty when it cannot be read.
    public static func environment(_ pid: pid_t) -> [String: String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [:] }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var strings = 0
        var result: [String: String] = [:]
        while index < size {
            var end = index
            while end < size, buffer[end] != 0 { end += 1 }
            if end == index { break } // the list ends at an empty string
            if strings >= Int(argc) {
                let entry = String(decoding: buffer[index..<end], as: UTF8.self)
                if let eq = entry.firstIndex(of: "=") { result[String(entry[..<eq])] = String(entry[entry.index(after: eq)...]) }
            }
            strings += 1
            index = end + 1
        }
        return result
    }

    /// Whether standard input, output or error of a process is a socket. True when that cannot be read.
    public static func hasSocketStandardIO(_ pid: pid_t) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return true }
        var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 64)
        let used = list.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard used > 0 else { return true }
        return list.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride).contains { (0...2).contains($0.proc_fd) && $0.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) }
    }

    public static func parent(_ pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// The process and its parents, nearest first, stopping before launchd.
    public static func lineage(_ pid: pid_t) -> [pid_t] {
        var chain: [pid_t] = []
        var current = pid
        while current > 1, chain.count < 64, !chain.contains(current) {
            chain.append(current)
            guard let next = parent(current) else { break }
            current = next
        }
        return chain
    }

    /// A short name for what is running: the script for interpreters, else the executable.
    public static func displayName(_ pid: pid_t) -> String {
        let args = arguments(pid)
        let exe = executablePath(pid).map { ($0 as NSString).lastPathComponent } ?? ""
        var first = args.first.map { ($0 as NSString).lastPathComponent } ?? exe
        if first.hasPrefix("-") { first.removeFirst() } // login shells show as "-zsh"
        let interpreters: Set<String> = ["node", "bun", "deno", "python", "python3", "ruby", "tsx", "npx"]
        if interpreters.contains(first), args.count > 1 {
            for arg in args.dropFirst() where !arg.hasPrefix("-") {
                let leaf = (arg as NSString).lastPathComponent
                return leaf.replacingOccurrences(of: ".js", with: "").replacingOccurrences(of: ".mjs", with: "")
            }
        }
        // Version-named binaries (e.g. ~/.local/share/claude/versions/2.1.3) keep argv[0].
        return first.isEmpty ? exe : first
    }

    /// The processes a process started that still run (their parent is still `pid`).
    public static func children(_ pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 64)
        while true {
            let count = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
            guard count > 0 else { return [] }
            if Int(count) < buffer.count { return Array(buffer.prefix(Int(count))).filter { $0 > 0 } }
            guard buffer.count < 65_536 else { return buffer.filter { $0 > 0 } }
            buffer = [pid_t](repeating: 0, count: buffer.count * 4)
        }
    }

    /// The process and every process below it, each with its parent (the root's is 0).
    public static func tree(_ root: pid_t) -> [(pid: pid_t, parent: pid_t)] {
        var result: [(pid: pid_t, parent: pid_t)] = []
        var queue: [(pid: pid_t, parent: pid_t)] = [(root, 0)]
        while let next = queue.popLast(), result.count < 4096 {
            result.append(next)
            queue.append(contentsOf: children(next.pid).map { ($0, next.pid) })
        }
        return result
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(1, info.numer)), UInt64(max(1, info.denom)))
    }()

    /// When the process started (in mach time, which tells a reused pid apart) and the CPU time it has
    /// used so far, in nanoseconds: its own, and that of the children it has already waited for (which
    /// is how a build's short compiler runs get counted). Works for a process that has ended but not yet
    /// been waited for.
    public static func cpuSample(_ pid: pid_t) -> (start: UInt64, own: UInt64, children: UInt64)? {
        var usage = rusage_info_v2()
        let read = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard read == 0 else { return nil }
        // Mach time units, as `mach_absolute_time`.
        return (usage.ri_proc_start_abstime, nanoseconds(usage.ri_user_time &+ usage.ri_system_time),
                nanoseconds(usage.ri_child_user_time &+ usage.ri_child_system_time))
    }

    /// CPU time the calling thread has used, in nanoseconds (tests).
    public static func threadCPU() -> UInt64? {
        var ts = timespec()
        guard clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0 else { return nil }
        return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
    }

    /// Mach time units in nanoseconds.
    public static func nanoseconds(_ ticks: UInt64) -> UInt64 {
        ticks / timebase.denom &* timebase.numer + ticks % timebase.denom &* timebase.numer / timebase.denom
    }

    public static func isAlive(_ pid: pid_t) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    public static func userShell() -> String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return path }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    /// True when something accepts TCP connections on localhost at `port`.
    public static func portOpen(_ port: Int) -> Bool {
        for family in [AF_INET, AF_INET6] {
            let fd = socket(family, SOCK_STREAM, 0)
            if fd < 0 { continue }
            defer { close(fd) }
            var tv = timeval(tv_sec: 0, tv_usec: 300_000)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var ok = false
            if family == AF_INET {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(port).bigEndian
                addr.sin_addr.s_addr = inet_addr("127.0.0.1")
                ok = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
                }
            } else {
                var addr = sockaddr_in6()
                addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
                addr.sin6_family = sa_family_t(AF_INET6)
                addr.sin6_port = in_port_t(port).bigEndian
                addr.sin6_addr = in6addr_loopback
                ok = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 }
                }
            }
            if ok { return true }
        }
        return false
    }
}
