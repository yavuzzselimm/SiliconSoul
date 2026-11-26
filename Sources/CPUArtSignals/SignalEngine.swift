import CPUArtMetrics
import Foundation

/// Turns discrete metric samples (≈10 Hz) into a continuous, smoothed stream
/// of visual drivers (≈60 Hz).
///
/// Two clocks:
///   ingest(_:)   once per metric sample: histories, FFT, correlations, new targets
///   advance(to:) once per frame: every value glides toward its target
///
/// Not thread-safe; owned by the render loop.
public final class SignalEngine {
    public struct Configuration: Sendable {
        /// Samples per FFT window (power of two). At 10 Hz, 64 samples ≈ 6.4 s.
        public var fftSize = 64
        public var harmonicCount = 16
        /// Samples used for volatility and correlation.
        public var statisticsWindow = 32
        public var loadHalfLife = 0.12
        public var frequencyHalfLife = 0.3
        public var shapeHalfLife = 0.5
        public var slowHalfLife = 1.5
        /// Load rising this far above the core's recent average starts a spike.
        public var spikeThreshold = 0.3
        /// Samples that make up "recent" for spike detection (≈1 s at 10 Hz).
        public var spikeWindow = 10
        public var spikeHalfLife = 0.6
        /// Energy rises quickly under load and calms slowly when idle.
        public var energyRiseHalfLife = 1.5
        public var energyFallHalfLife = 6.0
        /// Frames longer than this are treated as this long (e.g. after the Mac slept).
        public var maxFrameStep = 0.1

        public init() {}
    }

    public let topology: CPUTopology
    public let configuration: Configuration

    private let analyzer: SpectrumAnalyzer
    private let coreCount: Int
    private var lastSequence: UInt64 = 0
    private var startTime: Double?
    private var lastFrameTime: Double?
    private var lastInputTime: Double?
    private var seed: UInt64 = 0
    private var availability = SignalAvailability()

    // Per core
    private var histories: [RingBuffer<Double>]
    private var load: [CriticallyDampedSpring]
    private var frequency: [CriticallyDampedSpring]
    private var frequencyTarget: [Double]
    private var loadTarget: [Double]
    private var systemShare: [Double]
    private var systemShareTarget: [Double]
    private var poweredDown: [Double]
    private var poweredDownTarget: [Double]
    private var volatility: [Double]
    private var volatilityTarget: [Double]
    private var complexity: [Double]
    private var complexityTarget: [Double]
    private var harmonics: [[Double]]
    private var harmonicsTarget: [[Double]]
    private var spikes: [Double]

    // Pairs
    private var links: [Double]
    private var linksTarget: [Double]

    // Global
    private var totalLoad: CriticallyDampedSpring
    private var energy = 0.0
    private var coherence = 0.0
    private var coherenceTarget = 0.0
    private var slow: [GlobalSignal: Double] = [:]
    private var slowTarget: [GlobalSignal: Double] = [:]
    private var seenSlow: Set<GlobalSignal> = []

    private enum GlobalSignal: CaseIterable {
        case memoryUsed, memoryCompressed, memoryTraffic, loadPerCore, thermal, contextSwitches, selfCores
    }

    public init(topology: CPUTopology, configuration: Configuration = Configuration()) throws {
        precondition(configuration.fftSize.nonzeroBitCount == 1, "fftSize must be a power of two")
        self.topology = topology
        self.configuration = configuration
        analyzer = try SpectrumAnalyzer(size: configuration.fftSize, harmonicCount: configuration.harmonicCount)
        coreCount = topology.cores.count

        let n = coreCount
        let calmShape = [1.0] + Array(repeating: 0.0, count: configuration.harmonicCount - 1)
        histories = Array(repeating: RingBuffer(capacity: configuration.fftSize), count: n)
        load = Array(repeating: CriticallyDampedSpring(halfLife: configuration.loadHalfLife), count: n)
        frequency = Array(repeating: CriticallyDampedSpring(halfLife: configuration.frequencyHalfLife), count: n)
        frequencyTarget = Array(repeating: 0, count: n)
        loadTarget = Array(repeating: 0, count: n)
        systemShare = Array(repeating: 0, count: n)
        systemShareTarget = Array(repeating: 0, count: n)
        poweredDown = Array(repeating: 0, count: n)
        poweredDownTarget = Array(repeating: 0, count: n)
        volatility = Array(repeating: 0, count: n)
        volatilityTarget = Array(repeating: 0, count: n)
        complexity = Array(repeating: 0, count: n)
        complexityTarget = Array(repeating: 0, count: n)
        harmonics = Array(repeating: calmShape, count: n)
        harmonicsTarget = Array(repeating: calmShape, count: n)
        spikes = Array(repeating: 0, count: n)
        links = Array(repeating: 0, count: CoreLinks.pairCount(cores: n))
        linksTarget = links
        totalLoad = CriticallyDampedSpring(halfLife: configuration.loadHalfLife)
        for signal in GlobalSignal.allCases {
            slow[signal] = 0
            slowTarget[signal] = 0
        }
    }

    /// Pulls any new snapshots from the collector, then advances to `now`.
    public func update(from collector: Collector, now: Double) -> SignalFrame {
        for snapshot in collector.snapshots(after: lastSequence) {
            lastSequence = snapshot.sequence
            if let input = SignalInput(snapshot: snapshot, topology: topology) {
                ingest(input)
            }
        }
        return advance(to: now)
    }

    /// Feeds one metric sample. Sets new targets; nothing visible jumps.
    public func ingest(_ input: SignalInput) {
        guard input.coreBusy.count == coreCount else { return }
        if lastInputTime == nil {
            seed = Self.seed(from: input)
        }
        lastInputTime = input.timestamp

        for core in 0..<coreCount {
            let busy = clamp(input.coreBusy[core], 0, 1)
            // A spike is a departure from this core's recent behaviour, not just a
            // noisy step: real 100 ms samples jitter by ±0.2 even on an idle Mac.
            let recentSamples = Array(histories[core]).suffix(configuration.spikeWindow)
            if !recentSamples.isEmpty {
                let jump = busy - mean(recentSamples)
                if jump > configuration.spikeThreshold {
                    spikes[core] = max(spikes[core], min(1, jump / 0.6))
                }
            }
            histories[core].append(busy)
            loadTarget[core] = busy
            systemShareTarget[core] = clamp(input.coreSystemShare[core], 0, 1)

            let history = Array(histories[core])
            let recent = history.suffix(configuration.statisticsWindow)
            volatilityTarget[core] = standardDeviation(recent)
            let analysis = SpectrumAnalyzer.harmonicShape(
                amplitudes: analyzer.amplitudes(of: history),
                fluctuation: volatilityTarget[core]
            )
            harmonicsTarget[core] = analysis.shape
            complexityTarget[core] = analysis.complexity
        }

        availability.frequency = input.coreFrequency != nil
        if let frequencies = input.coreFrequency {
            for core in 0..<coreCount {
                // A core that didn't run reports no frequency; keep the last known one while its amplitude fades.
                if let value = frequencies[core] { frequencyTarget[core] = value }
            }
        }
        if let down = input.corePoweredDown, down.count == coreCount {
            poweredDownTarget = down.map { clamp($0, 0, 1) }
        }

        let window = configuration.statisticsWindow
        let linkResult = CoreLinks.compute(histories: histories.map { Array($0.suffix(window)) })
        linksTarget = linkResult.strengths
        coherenceTarget = linkResult.coherence

        setSlow(.memoryUsed, input.memoryUsed, flag: \.memory)
        setSlow(.memoryCompressed, input.memoryCompressed, flag: nil)
        setSlow(.memoryTraffic, input.memoryTraffic.map { logNormalized($0, reference: 20_000) }, flag: \.memoryTraffic)
        setSlow(.loadPerCore, input.loadPerCore.map { clamp($0, 0, 2) }, flag: \.loadAverage)
        setSlow(.thermal, input.thermal, flag: \.thermal)
        setSlow(.contextSwitches, input.contextSwitchRate.map { logNormalized($0, reference: 200_000) }, flag: \.contextSwitches)
        setSlow(.selfCores, input.selfCores, flag: nil)
    }

    /// Updates a slow signal's target. Each availability flag belongs to exactly one signal.
    /// The first value is taken as-is: gliding up from zero would understate memory
    /// (and the rest) for the first few seconds, which would be a false picture.
    private func setSlow(_ signal: GlobalSignal, _ value: Double?, flag: WritableKeyPath<SignalAvailability, Bool>?) {
        if let flag { availability[keyPath: flag] = value != nil }
        guard let value else { return }
        if !seenSlow.contains(signal) {
            seenSlow.insert(signal)
            slow[signal] = value
        }
        slowTarget[signal] = value
    }

    /// Moves every signal toward its target and returns the frame for `now`.
    public func advance(to now: Double) -> SignalFrame {
        let start = startTime ?? now
        startTime = start
        let dt = clamp(now - (lastFrameTime ?? now), 0, configuration.maxFrameStep)
        lastFrameTime = now

        let c = configuration
        for core in 0..<coreCount {
            load[core].step(toward: loadTarget[core], dt: dt)
            frequency[core].step(toward: frequencyTarget[core], dt: dt)
            systemShare[core] = approach(systemShare[core], systemShareTarget[core], halfLife: c.shapeHalfLife, dt: dt)
            poweredDown[core] = approach(poweredDown[core], poweredDownTarget[core], halfLife: c.shapeHalfLife, dt: dt)
            volatility[core] = approach(volatility[core], volatilityTarget[core], halfLife: c.shapeHalfLife, dt: dt)
            complexity[core] = approach(complexity[core], complexityTarget[core], halfLife: c.shapeHalfLife, dt: dt)
            for k in harmonics[core].indices {
                harmonics[core][k] = approach(harmonics[core][k], harmonicsTarget[core][k], halfLife: c.shapeHalfLife, dt: dt)
            }
            spikes[core] = approach(spikes[core], 0, halfLife: c.spikeHalfLife, dt: dt)
        }
        for index in links.indices {
            links[index] = approach(links[index], linksTarget[index], halfLife: c.shapeHalfLife, dt: dt)
        }

        let meanLoad = mean(loadTarget)
        totalLoad.step(toward: meanLoad, dt: dt)
        let energyHalfLife = meanLoad > energy ? c.energyRiseHalfLife : c.energyFallHalfLife
        energy = approach(energy, meanLoad, halfLife: energyHalfLife, dt: dt)
        coherence = approach(coherence, coherenceTarget, halfLife: c.shapeHalfLife, dt: dt)
        for signal in GlobalSignal.allCases {
            slow[signal] = approach(slow[signal, default: 0], slowTarget[signal, default: 0], halfLife: c.slowHalfLife, dt: dt)
        }

        return makeFrame(time: now - start, dt: dt, now: now)
    }

    private func makeFrame(time: Double, dt: Double, now: Double) -> SignalFrame {
        let cores = topology.cores.map { core in
            let i = core.logicalID
            return CoreSignal(
                kind: core.kind,
                clusterID: core.clusterID,
                load: Float(clamp(load[i].value, 0, 1)),
                loadVelocity: Float(load[i].velocity),
                systemShare: Float(systemShare[i]),
                frequency: Float(clamp(frequency[i].value, 0, 1)),
                poweredDown: Float(poweredDown[i]),
                volatility: Float(volatility[i]),
                spike: Float(spikes[i]),
                complexity: Float(complexity[i]),
                harmonics: harmonics[i].map { Float($0) }
            )
        }
        return SignalFrame(
            time: time,
            dt: dt,
            seed: seed,
            dataAge: lastInputTime.map { max(0, now - $0) } ?? .infinity,
            cores: cores,
            links: links.map { Float($0) },
            totalLoad: Float(clamp(totalLoad.value, 0, 1)),
            energy: Float(energy),
            coherence: Float(coherence),
            spike: Float(spikes.max() ?? 0),
            memoryUsed: Float(slow[.memoryUsed, default: 0]),
            memoryCompressed: Float(slow[.memoryCompressed, default: 0]),
            memoryTraffic: Float(slow[.memoryTraffic, default: 0]),
            loadPerCore: Float(slow[.loadPerCore, default: 0]),
            thermal: Float(slow[.thermal, default: 0]),
            contextSwitches: Float(slow[.contextSwitches, default: 0]),
            selfCores: Float(slow[.selfCores, default: 0]),
            availability: availability
        )
    }

    /// FNV-1a over the first sample's measured values. Not random: it is a
    /// fingerprint of the machine's state at the moment the session started.
    static func seed(from input: SignalInput) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ value: Double) {
            var bits = value.bitPattern
            for _ in 0..<8 {
                hash ^= bits & 0xff
                hash = hash &* 0x0000_0100_0000_01b3
                bits >>= 8
            }
        }
        input.coreBusy.forEach(mix)
        input.coreSystemShare.forEach(mix)
        [input.memoryUsed, input.memoryCompressed, input.memoryTraffic, input.contextSwitchRate]
            .compactMap { $0 }
            .forEach(mix)
        return hash
    }
}
