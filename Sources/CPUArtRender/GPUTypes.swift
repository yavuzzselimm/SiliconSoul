import CPUArtMetrics
import CPUArtSignals

/// Mirrors `struct Globals` in the shader. Only 4-byte scalars, so Swift and
/// Metal agree on the layout without padding surprises.
struct GlobalUniforms {
    var time: Float = 0
    var dt: Float = 0
    var aspect: Float = 1
    var pixelSize: Float = 0
    var totalLoad: Float = 0
    var energy: Float = 0
    var coherence: Float = 0
    var spike: Float = 0
    var memoryUsed: Float = 0
    var memoryTraffic: Float = 0
    var loadPerCore: Float = 0
    var thermal: Float = 0
    var contextSwitches: Float = 0
    var fade: Float = 0
    var lineWidth: Float = 0
    var exposure: Float = 1
    var coreCount: UInt32 = 0
    var strands: UInt32 = 0
    var segments: UInt32 = 0
    var particleCount: UInt32 = 0
    var activeParticles: UInt32 = 0
    var linkCount: UInt32 = 0
    var seed: UInt32 = 0
    var drift: Float = 0
    /// Share of this frame's light kept on the canvas; equals `fade`, so the canvas is
    /// a moving average and a still line shows its true brightness at any trail length.
    var deposit: Float = 0
}

/// Offsets into the flat 32-float record that mirrors `struct CoreParams`.
enum CoreParamsLayout {
    static let stride = 32
    static let harmonicCount = 16
    static let harmonics = 8
    static let color = 24
    static let baseY = 27
    static let phase = 28
}

/// Where each core lives on screen and what colour it is. Fixed for a topology.
struct CoreLayout {
    let baseY: [Float]
    let colors: [SIMD3<Float>]

    static let violet = SIMD3<Float>(0.62, 0.36, 1.0)
    static let cyan = SIMD3<Float>(0.15, 0.85, 1.0)
    static let electricBlue = SIMD3<Float>(0.22, 0.45, 1.0)

    /// Cores are stacked top to bottom in logical order, with a wider gap
    /// between clusters. E cores are violet; P clusters alternate cyan / blue.
    init(topology: CPUTopology) {
        let cores = topology.cores
        var slots: [Double] = []
        var position = 0.0
        for (index, core) in cores.enumerated() {
            if index > 0, core.clusterID != cores[index - 1].clusterID { position += 0.8 }
            slots.append(position)
            position += 1
        }
        let span = max(slots.last ?? 0, 1)
        baseY = slots.map { Float(0.74 - 1.48 * $0 / span) }

        let performanceClusters = Array(Set(cores.filter { $0.kind != .efficiency }.map(\.clusterID))).sorted()
        colors = cores.map { core in
            if core.kind == .efficiency { return Self.violet }
            let order = performanceClusters.firstIndex(of: core.clusterID) ?? 0
            return order % 2 == 0 ? Self.cyan : Self.electricBlue
        }
    }
}

/// Packs per-core signals into the flat layout the shader reads.
func packCores(_ frame: SignalFrame, layout: CoreLayout, phases: [Double]) -> [Float] {
    var data = [Float](repeating: 0, count: max(frame.cores.count, 1) * CoreParamsLayout.stride)
    for (index, core) in frame.cores.enumerated() {
        let base = index * CoreParamsLayout.stride
        data[base + 0] = core.load
        data[base + 1] = core.loadVelocity
        data[base + 2] = core.systemShare
        data[base + 3] = core.frequency
        data[base + 4] = core.poweredDown
        data[base + 5] = core.volatility
        data[base + 6] = core.spike
        data[base + 7] = core.complexity
        for (k, weight) in core.harmonics.prefix(CoreParamsLayout.harmonicCount).enumerated() {
            data[base + CoreParamsLayout.harmonics + k] = weight
        }
        let color = layout.colors[index]
        data[base + CoreParamsLayout.color + 0] = color.x
        data[base + CoreParamsLayout.color + 1] = color.y
        data[base + CoreParamsLayout.color + 2] = color.z
        data[base + CoreParamsLayout.baseY] = layout.baseY[index]
        data[base + CoreParamsLayout.phase] = Float(phases[index])
    }
    return data
}
