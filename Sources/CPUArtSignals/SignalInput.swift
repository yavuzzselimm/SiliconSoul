import CPUArtMetrics

/// The subset of a MetricSnapshot the signal engine uses, already in
/// convenient units. Keeping it separate lets tests drive the engine with
/// exact, synthetic sequences.
public struct SignalInput: Sendable {
    public var timestamp: Double
    /// Per core, 0…1.
    public var coreBusy: [Double]
    /// Per core: system time as a share of busy time, 0…1.
    public var coreSystemShare: [Double]
    /// Per core: where the active frequency sits in that cluster's range, 0…1.
    /// Nil for a core that didn't run (no frequency to report); nil array if IOReport is unavailable.
    public var coreFrequency: [Double?]?
    /// Per core: share of time power-gated.
    public var corePoweredDown: [Double]?
    public var memoryUsed: Double?
    public var memoryCompressed: Double?
    /// Page-ins + page-outs + (de)compressions + swap traffic, events per second.
    public var memoryTraffic: Double?
    /// 1-minute load average divided by the core count.
    public var loadPerCore: Double?
    /// Thermal pressure, 0 (nominal) … 1 (critical).
    public var thermal: Double?
    /// Per second, readable processes only.
    public var contextSwitchRate: Double?
    /// This app's own CPU use, in cores.
    public var selfCores: Double?

    public init(
        timestamp: Double,
        coreBusy: [Double],
        coreSystemShare: [Double]? = nil,
        coreFrequency: [Double?]? = nil,
        corePoweredDown: [Double]? = nil,
        memoryUsed: Double? = nil,
        memoryCompressed: Double? = nil,
        memoryTraffic: Double? = nil,
        loadPerCore: Double? = nil,
        thermal: Double? = nil,
        contextSwitchRate: Double? = nil,
        selfCores: Double? = nil
    ) {
        self.timestamp = timestamp
        self.coreBusy = coreBusy
        self.coreSystemShare = coreSystemShare ?? Array(repeating: 0, count: coreBusy.count)
        self.coreFrequency = coreFrequency
        self.corePoweredDown = corePoweredDown
        self.memoryUsed = memoryUsed
        self.memoryCompressed = memoryCompressed
        self.memoryTraffic = memoryTraffic
        self.loadPerCore = loadPerCore
        self.thermal = thermal
        self.contextSwitchRate = contextSwitchRate
        self.selfCores = selfCores
    }

    /// Nil until the snapshot has per-core load (the first sample never does).
    public init?(snapshot: MetricSnapshot, topology: CPUTopology) {
        guard let cpu = snapshot.cpu, cpu.cores.count == topology.cores.count else { return nil }
        timestamp = snapshot.timestamp
        coreBusy = cpu.cores.map(\.busy)
        coreSystemShare = cpu.cores.map { $0.busy > 0.001 ? $0.system / $0.busy : 0 }

        if let frequency = snapshot.frequency, frequency.cores.count == topology.cores.count {
            coreFrequency = topology.cores.map { core -> Double? in
                guard let mhz = frequency.cores[core.logicalID].activeMHz,
                      let cluster = frequency.clusters.first(where: { $0.clusterID == core.clusterID }),
                      cluster.maxMHz > cluster.minMHz
                else { return nil }
                return clamp((mhz - cluster.minMHz) / (cluster.maxMHz - cluster.minMHz), 0, 1)
            }
            corePoweredDown = frequency.cores.map(\.poweredDownFraction)
        }

        if let memory = snapshot.memory {
            memoryUsed = memory.usedFraction
            memoryCompressed = memory.totalBytes > 0 ? Double(memory.compressedBytes) / Double(memory.totalBytes) : nil
            memoryTraffic = memory.paging.map {
                $0.pageIns + $0.pageOuts + $0.compressions + $0.decompressions + $0.swapIns + $0.swapOuts
            }
        }
        loadPerCore = snapshot.loadAverage.map { $0.one / Double(topology.cores.count) }
        thermal = snapshot.thermal?.normalized
        contextSwitchRate = snapshot.processes?.contextSwitchesPerSecond
        selfCores = snapshot.selfUsage?.cpuCores
    }
}
