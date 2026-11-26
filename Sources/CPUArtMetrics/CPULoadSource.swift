import Darwin

/// Share of time a core spent in each state during the last interval. Fields sum to 1.
public struct CoreLoad: Sendable, Equatable {
    public var user: Double
    public var system: Double
    public var nice: Double
    public var idle: Double

    public var busy: Double { user + system + nice }

    public static let idleCore = CoreLoad(user: 0, system: 0, nice: 0, idle: 1)
}

public struct CPULoadSample: Sendable {
    public let cores: [CoreLoad]
    public let total: CoreLoad
}

/// Per-core tick counters from the kernel. They only ever grow, so load is
/// the difference between two readings.
final class CPULoadSource: MetricSource {
    let name = "cpu-load"
    let provides: [MetricID] = [.cpuPerCore, .cpuTotal]

    private let host = mach_host_self()
    private var previous: [[UInt32]]?

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        let ticks = try Self.readTicks(host: host)
        defer { previous = ticks }
        guard let previous, previous.count == ticks.count else { return }

        let cores = zip(previous, ticks).map { Self.load(from: $0, to: $1) }
        snapshot.cpu = CPULoadSample(cores: cores, total: Self.average(cores))
        snapshot.provenance[.cpuPerCore] = .measured(source: "host_processor_info(PROCESSOR_CPU_LOAD_INFO) tick deltas")
        snapshot.provenance[.cpuTotal] = .derived(method: "mean of per-core fractions")
    }

    static func readTicks(host: host_t) throws -> [[UInt32]] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard result == KERN_SUCCESS, let info else {
            throw MetricError.kernel(call: "host_processor_info", code: result)
        }
        // The kernel allocated this array in our address space; we must free it.
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }

        let states = Int(CPU_STATE_MAX)
        return (0..<Int(cpuCount)).map { cpu in
            (0..<states).map { UInt32(bitPattern: info[cpu * states + $0]) }
        }
    }

    static func load(from old: [UInt32], to new: [UInt32]) -> CoreLoad {
        // Wrapping subtraction: counters are 32-bit and may roll over on long uptimes.
        func delta(_ state: Int32) -> Double { Double(new[Int(state)] &- old[Int(state)]) }
        let user = delta(CPU_STATE_USER)
        let system = delta(CPU_STATE_SYSTEM)
        let idle = delta(CPU_STATE_IDLE)
        let nice = delta(CPU_STATE_NICE)
        let total = user + system + idle + nice
        guard total > 0 else { return .idleCore }
        return CoreLoad(user: user / total, system: system / total, nice: nice / total, idle: idle / total)
    }

    static func average(_ cores: [CoreLoad]) -> CoreLoad {
        guard !cores.isEmpty else { return .idleCore }
        let n = Double(cores.count)
        return CoreLoad(
            user: cores.map(\.user).reduce(0, +) / n,
            system: cores.map(\.system).reduce(0, +) / n,
            nice: cores.map(\.nice).reduce(0, +) / n,
            idle: cores.map(\.idle).reduce(0, +) / n
        )
    }
}
