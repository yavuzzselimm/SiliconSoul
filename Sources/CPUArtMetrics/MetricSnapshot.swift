/// Everything measured at one sampling instant. Optional fields are nil when
/// the value is unavailable or still warming up; `provenance` says which.
public struct MetricSnapshot: Sendable {
    public let sequence: UInt64
    /// From `monotonicSeconds()`.
    public let timestamp: Double

    public var cpu: CPULoadSample?
    public var frequency: FrequencySample?
    public var memory: MemorySample?
    public var loadAverage: LoadAverageSample?
    public var thermal: ThermalLevel?
    public var processes: ProcessActivitySample?
    public var selfUsage: SelfUsageSample?

    public var provenance: [MetricID: Provenance]
    /// Source name → error text, for sources that failed this round.
    public var errors: [String: String] = [:]

    init(sequence: UInt64, timestamp: Double, provenance: [MetricID: Provenance] = [:]) {
        self.sequence = sequence
        self.timestamp = timestamp
        self.provenance = provenance
    }
}
