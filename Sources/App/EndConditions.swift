import AppKit
import Darwin

/// Ways a session can end by itself besides the timer: when a process or app exits, or when the network goes quiet.
enum EndCondition {
    case processes(label: String, watched: [WatchedProcess])
    case networkQuiet(minutes: Int)

    /// Below this many bytes per second, in and out together, the network counts as quiet.
    static let quietBytesPerSecond: Double = 50 * 1024

    var summary: String {
        switch self {
        case .processes(let label, let watched):
            return watched.count > 1 ? "until all \(watched.count) \(label) processes exit" : "until \(label) exits"
        case .networkQuiet(let minutes):
            return "until the network is quiet for \(minutes) min"
        }
    }

    /// A running app, by its process.
    static func app(_ app: NSRunningApplication) -> EndCondition {
        let name = app.localizedName ?? app.bundleIdentifier ?? "the app"
        return .processes(label: name, watched: [WatchedProcess(pid: app.processIdentifier)])
    }

    /// A process id, or every process with this name. Nil if nothing matches.
    static func processes(matching text: String, label: String? = nil) -> EndCondition? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let pid = pid_t(text), pid > 0, WatchedProcess(pid: pid).isRunning {
            let name = label ?? ProcessList.name(of: pid) ?? "process \(pid)"
            return .processes(label: name, watched: [WatchedProcess(pid: pid)])
        }
        let pids = ProcessList.pids(named: text)
        guard !pids.isEmpty else { return nil }
        return .processes(label: text, watched: pids.map(WatchedProcess.init))
    }
}

/// A process, identified by its id and start time so a reused id is not mistaken for it.
struct WatchedProcess {
    let pid: pid_t
    let started: UInt64?

    init(pid: pid_t) {
        self.pid = pid
        started = ProcessList.startTime(of: pid)
    }

    var isRunning: Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard let started else { return true }
        return ProcessList.startTime(of: pid) == started
    }
}

enum ProcessList {
    static func pids(named name: String) -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let me = getpid()
        return pids.prefix(Int(max(found, 0))).filter { pid in
            pid > 0 && pid != me && self.name(of: pid)?.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// The executable's file name (proc_name cuts long names short).
    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            return (String(cString: buffer) as NSString).lastPathComponent
        }
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 { return String(cString: buffer) }
        return nil
    }

    static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }
}

/// Bytes in and out over every interface except loopback, from the kernel's 64-bit counters.
enum NetworkCounters {
    static func totalBytes() -> UInt64? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return nil }
        var total: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if info.ifm_flags & IFF_LOOPBACK == 0 {
                        total &+= info.ifm_data.ifi_ibytes &+ info.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return total
    }

    static func format(bytesPerSecond rate: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .binary) + "/s"
    }
}

/// Checks an end condition on every tick of the session.
@MainActor
final class EndConditionWatcher {
    let condition: EndCondition
    private var lastBytes: UInt64?
    private var lastSample = Date()
    private var quietSince: Date?
    /// For the menu: the network rate now, or what is still running.
    private(set) var detail: String?

    init(_ condition: EndCondition) {
        self.condition = condition
        if case .networkQuiet = condition {
            lastBytes = NetworkCounters.totalBytes()
            quietSince = Date()
        }
    }

    /// Why the session should end now, or nil.
    func check(now: Date = Date()) -> String? {
        switch condition {
        case .processes(let label, let watched):
            let running = watched.filter(\.isRunning).count
            if running == 0 { return watched.count > 1 ? "every \(label) process exited" : "\(label) exited" }
            detail = watched.count > 1 ? "\(running) of \(watched.count) \(label) processes still running" : nil
            return nil
        case .networkQuiet(let minutes):
            guard let bytes = NetworkCounters.totalBytes() else { return nil }
            let seconds = now.timeIntervalSince(lastSample)
            defer { lastBytes = bytes; lastSample = now }
            // Interfaces that come and go can make the total drop: skip that sample.
            guard let last = lastBytes, bytes >= last, seconds >= 1 else { return nil }
            let rate = Double(bytes - last) / seconds
            if rate < EndCondition.quietBytesPerSecond {
                if quietSince == nil { quietSince = now }
            } else {
                quietSince = nil
            }
            var text = "Network now: \(NetworkCounters.format(bytesPerSecond: rate))"
            if let quietSince { text += ", quiet for \(Int(now.timeIntervalSince(quietSince) / 60)) of \(minutes) min" }
            detail = text
            if let quietSince, now.timeIntervalSince(quietSince) >= Double(minutes) * 60 {
                return "the network was quiet for \(minutes) minutes"
            }
            return nil
        }
    }
}
