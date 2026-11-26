import Darwin

/// Process-level activity. Without root, macOS only lets us read task info for
/// our own user's processes, so thread and context-switch figures cover those only.
public struct ProcessActivitySample: Sendable {
    public let processCount: Int
    /// Processes whose task info we were allowed to read.
    public let readableProcessCount: Int
    /// Threads across readable processes only.
    public let threadCount: Int
    /// Context switches per second across readable processes only. Nil on the first sample.
    public let contextSwitchesPerSecond: Double?
    /// System calls (Unix + Mach) per second across readable processes only.
    public let syscallsPerSecond: Double?
}

final class ProcessActivitySource: MetricSource {
    let name = "processes"
    let provides: [MetricID] = [.processCount, .threadCount, .contextSwitches]

    private struct Counters {
        let contextSwitches: UInt32
        let syscalls: UInt32
    }

    /// Walking every process costs a syscall each, so this runs slower than the main loop.
    private let minimumInterval: Double
    private var lastTime: Double?
    private var lastSample: ProcessActivitySample?
    private var previous: [pid_t: Counters] = [:]

    init(minimumInterval: Double) {
        self.minimumInterval = minimumInterval
    }

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        if let lastTime, let lastSample, now - lastTime < minimumInterval {
            apply(lastSample, to: &snapshot)
            return
        }

        let pids = try Self.allPIDs()
        var current: [pid_t: Counters] = [:]
        var threads = 0
        var switchDelta: UInt64 = 0
        var syscallDelta: UInt64 = 0

        for pid in pids {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }

            let counters = Counters(
                contextSwitches: UInt32(bitPattern: info.pti_csw),
                syscalls: UInt32(bitPattern: info.pti_syscalls_unix) &+ UInt32(bitPattern: info.pti_syscalls_mach)
            )
            current[pid] = counters
            threads += Int(info.pti_threadnum)
            // Processes that started or exited during the interval are left out of the rate.
            if let old = previous[pid] {
                switchDelta += UInt64(counters.contextSwitches &- old.contextSwitches)
                syscallDelta += UInt64(counters.syscalls &- old.syscalls)
            }
        }

        var switchRate: Double?
        var syscallRate: Double?
        if let lastTime, now > lastTime {
            switchRate = Double(switchDelta) / (now - lastTime)
            syscallRate = Double(syscallDelta) / (now - lastTime)
        }

        let sample = ProcessActivitySample(
            processCount: pids.count,
            readableProcessCount: current.count,
            threadCount: threads,
            contextSwitchesPerSecond: switchRate,
            syscallsPerSecond: syscallRate
        )
        previous = current
        lastTime = now
        lastSample = sample
        apply(sample, to: &snapshot)
    }

    private func apply(_ sample: ProcessActivitySample, to snapshot: inout MetricSnapshot) {
        snapshot.processes = sample
        let coverage = "\(sample.readableProcessCount)/\(sample.processCount) readable processes"
        snapshot.provenance[.processCount] = .measured(source: "proc_listallpids()")
        snapshot.provenance[.threadCount] = .derived(method: "sum of pti_threadnum over \(coverage)")
        if sample.contextSwitchesPerSecond != nil {
            snapshot.provenance[.contextSwitches] = .derived(method: "sum of per-task pti_csw deltas over \(coverage); not system-wide")
        }
    }

    static func allPIDs() throws -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { throw MetricError.posix(call: "proc_listallpids", errno: errno) }
        // Headroom in case processes start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        guard count > 0 else { throw MetricError.posix(call: "proc_listallpids", errno: errno) }
        return Array(pids.prefix(Int(count)))
    }
}
