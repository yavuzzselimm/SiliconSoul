import Foundation

/// Follows a target like a critically damped spring: no overshoot, no
/// wobble, and the motion stays smooth even when the target jumps in steps
/// (which is exactly what 10 Hz samples look like at 60 FPS).
/// Uses the closed-form solution, so it is stable for any dt.
public struct CriticallyDampedSpring: Sendable, Equatable {
    public private(set) var value: Double
    /// Rate of change per second; a free, already-smoothed derivative.
    public private(set) var velocity: Double = 0
    /// Seconds to close half the distance to the target.
    public let halfLife: Double

    public init(value: Double = 0, halfLife: Double) {
        precondition(halfLife > 0, "halfLife must be positive")
        self.value = value
        self.halfLife = halfLife
    }

    public mutating func step(toward target: Double, dt: Double) {
        guard dt > 0 else { return }
        let y = 2 * M_LN2 / halfLife
        let j0 = value - target
        let j1 = velocity + j0 * y
        let decay = exp(-y * dt)
        value = decay * (j0 + j1 * dt) + target
        velocity = decay * (velocity - j1 * y * dt)
    }
}

/// Exponential approach: moves `current` toward `target`, halving the gap every `halfLife` seconds.
func approach(_ current: Double, _ target: Double, halfLife: Double, dt: Double) -> Double {
    guard dt > 0 else { return current }
    return target + (current - target) * exp(-M_LN2 * dt / halfLife)
}

func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
    min(max(value, low), high)
}

/// 0 below `edge0`, 1 above `edge1`, smooth in between.
func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = clamp((x - edge0) / (edge1 - edge0), 0, 1)
    return t * t * (3 - 2 * t)
}

func mean(_ values: some Collection<Double>) -> Double {
    values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
}

func standardDeviation(_ values: some Collection<Double>) -> Double {
    guard values.count > 1 else { return 0 }
    let m = mean(values)
    return sqrt(values.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(values.count))
}

/// Maps a rate that spans orders of magnitude onto 0…1; `reference` maps to 1.
func logNormalized(_ rate: Double, reference: Double) -> Double {
    clamp(log1p(max(rate, 0)) / log1p(reference), 0, 1)
}
