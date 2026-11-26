import Darwin

/// Where a value came from. Every metric in a snapshot carries one, so the
/// renderer (and the person watching) can tell real measurements from computed ones.
public enum Provenance: Sendable, Equatable, CustomStringConvertible {
    /// Read directly from a macOS API.
    case measured(source: String)
    /// Computed from measured values; `method` says how.
    case derived(method: String)
    /// Not available on this machine. Never faked.
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .unavailable = self { return false }
        return true
    }

    public var description: String {
        switch self {
        case .measured(let source): "measured    · \(source)"
        case .derived(let method): "derived     · \(method)"
        case .unavailable(let reason): "unavailable · \(reason)"
        }
    }
}

public enum MetricID: String, Sendable, CaseIterable, Hashable {
    case coreTopology = "cpu.topology"
    case cpuPerCore = "cpu.per_core"
    case cpuTotal = "cpu.total"
    case loadAverage = "load.average"
    case memory = "memory"
    case paging = "memory.paging"
    case swap = "memory.swap"
    case thermalState = "thermal.state"
    case processCount = "proc.count"
    case threadCount = "proc.threads"
    case contextSwitches = "proc.context_switches"
    case interrupts = "interrupts"
    case cpuFrequency = "cpu.frequency"
    case cpuTemperature = "cpu.temperature"
    case selfUsage = "self.usage"
}

public enum MetricError: Error, CustomStringConvertible {
    case kernel(call: String, code: kern_return_t)
    case sysctl(name: String, errno: Int32)
    case posix(call: String, errno: Int32)

    public var description: String {
        switch self {
        case .kernel(let call, let code):
            "\(call) failed: \(String(cString: mach_error_string(code))) (\(code))"
        case .sysctl(let name, let err):
            "sysctl \(name) failed: \(String(cString: strerror(err)))"
        case .posix(let call, let err):
            "\(call) failed: \(String(cString: strerror(err)))"
        }
    }
}
