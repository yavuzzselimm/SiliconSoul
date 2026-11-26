import CPUArtMetrics

/// One core's visual drivers at a single frame. All values are smoothed.
public struct CoreSignal: Sendable {
    public let kind: CPUTopology.CoreKind
    public let clusterID: Int

    /// Busy share, 0…1. Measured (tick counters).
    public var load: Float
    /// Change in load per second. Derived (spring velocity).
    public var loadVelocity: Float
    /// System time as a share of busy time, 0…1. Measured.
    public var systemShare: Float
    /// Position in the cluster's frequency range, 0…1. Derived (IOReport).
    public var frequency: Float
    /// Share of time power-gated, 0…1. Derived (IOReport).
    public var poweredDown: Float
    /// Standard deviation of recent load. Derived.
    public var volatility: Float
    /// 0…1 flash after a sudden load jump, fading out. Derived.
    public var spike: Float
    /// Spectral centroid of recent load, 0 (calm) … 1 (flickering). Derived (FFT).
    public var complexity: Float
    /// Waveform recipe: weight of harmonic k+1, summing to 1. Derived (FFT).
    public var harmonics: [Float]
}

/// Which optional inputs actually fed this frame. The renderer should treat
/// an unavailable signal as "absent", not as zero activity.
public struct SignalAvailability: Sendable, Equatable {
    public var frequency = false
    public var memory = false
    public var memoryTraffic = false
    public var loadAverage = false
    public var thermal = false
    public var contextSwitches = false
}

/// Everything the renderer needs for one frame.
public struct SignalFrame: Sendable {
    /// Seconds since the engine's first frame.
    public var time: Double
    public var dt: Double
    /// Derived from the first real measurements, so each session differs.
    public var seed: UInt64
    /// Seconds since the newest metric sample; large values mean data stopped arriving.
    public var dataAge: Double

    public var cores: [CoreSignal]
    /// Pairwise link strengths, upper triangle row-major. Use `link(_:_:)`.
    public var links: [Float]

    /// Mean core load, 0…1.
    public var totalLoad: Float
    /// Slow accumulator of load: rises in seconds, calms over ~10 s.
    public var energy: Float
    /// How much active cores move together, 0…1.
    public var coherence: Float
    /// Strongest current spike across cores, 0…1.
    public var spike: Float
    public var memoryUsed: Float
    public var memoryCompressed: Float
    /// Log-scaled memory traffic, 0…1.
    public var memoryTraffic: Float
    /// 1-minute load average per core, clamped to 0…2.
    public var loadPerCore: Float
    public var thermal: Float
    /// Log-scaled context switches, 0…1 (readable processes only).
    public var contextSwitches: Float
    /// This app's own CPU use, in cores. Shown so the observer effect is visible.
    public var selfCores: Float
    public var availability: SignalAvailability

    public func link(_ i: Int, _ j: Int) -> Float {
        links[CoreLinks.index(i, j, cores: cores.count)]
    }
}
