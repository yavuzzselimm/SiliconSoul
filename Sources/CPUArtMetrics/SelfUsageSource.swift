import Darwin

/// What this process itself costs. The app's own work shows up in the CPU
/// metrics it draws, so we measure it instead of pretending it isn't there.
public struct SelfUsageSample: Sendable {
    /// 1.0 means one full core.
    public let cpuCores: Double
    public let residentBytes: UInt64
}

final class SelfUsageSource: MetricSource {
    let name = "self"
    let provides: [MetricID] = [.selfUsage]

    private var previous: (time: Double, cpuSeconds: Double)?

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            throw MetricError.posix(call: "getrusage", errno: errno)
        }
        let cpuSeconds = Self.seconds(usage.ru_utime) + Self.seconds(usage.ru_stime)
        defer { previous = (now, cpuSeconds) }
        guard let previous, now > previous.time else { return }

        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let resident = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size ? info.pti_resident_size : 0

        snapshot.selfUsage = SelfUsageSample(
            cpuCores: (cpuSeconds - previous.cpuSeconds) / (now - previous.time),
            residentBytes: resident
        )
        snapshot.provenance[.selfUsage] = .measured(source: "getrusage(RUSAGE_SELF), proc_pidinfo")
    }

    private static func seconds(_ time: timeval) -> Double {
        Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000
    }
}
