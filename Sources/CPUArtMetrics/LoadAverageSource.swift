import Darwin

/// Unix load average: runnable + running threads, exponentially averaged.
public struct LoadAverageSample: Sendable {
    public let one: Double
    public let five: Double
    public let fifteen: Double
}

final class LoadAverageSource: MetricSource {
    let name = "load-average"
    let provides: [MetricID] = [.loadAverage]

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) == 3 else {
            throw MetricError.posix(call: "getloadavg", errno: errno)
        }
        snapshot.loadAverage = LoadAverageSample(one: loads[0], five: loads[1], fifteen: loads[2])
        snapshot.provenance[.loadAverage] = .measured(source: "getloadavg()")
    }
}
