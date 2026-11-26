import CPUArtMetrics
import Foundation

/// Made-up, deterministic CPU activity for developing the renderer
/// independently of whatever the machine happens to be doing.
///
/// Everything this produces is SYNTHETIC. It goes through the real signal
/// engine, but the inputs are scripted, so the app must label it on screen.
public final class ScriptedFrameSource {
    public struct Scene: Sendable {
        public let name: String
        public let duration: Double
    }

    public static let scenes: [Scene] = [
        Scene(name: "idle", duration: 6),
        Scene(name: "background work on E cores", duration: 7),
        Scene(name: "one P core flickering", duration: 7),
        Scene(name: "multi-threaded swell on a P cluster", duration: 8),
        Scene(name: "all cores saturated", duration: 8),
        Scene(name: "cooling down", duration: 8),
    ]

    public static var cycleDuration: Double { scenes.reduce(0) { $0 + $1.duration } }

    public let engine: SignalEngine
    public let sampleInterval = 0.1

    private let topology: CPUTopology
    private let efficiency: [Int]
    private let firstPerformance: [Int]
    private let otherPerformance: [Int]
    private var startTime: Double?
    private var nextSample: Double?

    public init(topology: CPUTopology) throws {
        self.topology = topology
        engine = try SignalEngine(topology: topology)

        efficiency = topology.cores.filter { $0.kind == .efficiency }.map(\.logicalID)
        let performance = topology.cores.filter { $0.kind != .efficiency }
        let firstCluster = performance.map(\.clusterID).min()
        firstPerformance = performance.filter { $0.clusterID == firstCluster }.map(\.logicalID)
        otherPerformance = performance.filter { $0.clusterID != firstCluster }.map(\.logicalID)
    }

    /// Which scene is playing `elapsed` seconds into the loop.
    public static func scene(at elapsed: Double) -> (index: Int, scene: Scene, local: Double) {
        var t = elapsed.truncatingRemainder(dividingBy: cycleDuration)
        if t < 0 { t += cycleDuration }
        for (index, scene) in scenes.enumerated() {
            if t < scene.duration { return (index, scene, t) }
            t -= scene.duration
        }
        return (scenes.count - 1, scenes[scenes.count - 1], scenes[scenes.count - 1].duration)
    }

    public func elapsed(at now: Double) -> Double {
        now - (startTime ?? now)
    }

    /// Feeds any scripted samples due by `now` (10 Hz), then advances the engine.
    public func frame(at now: Double) -> SignalFrame {
        let start = startTime ?? now
        startTime = start
        var next = nextSample ?? now
        // After a long pause (sleep, debugger) jump ahead instead of replaying minutes of samples.
        if now - next > 2 { next = now }
        while next <= now {
            engine.ingest(input(elapsed: next - start, timestamp: next))
            next += sampleInterval
        }
        nextSample = next
        return engine.advance(to: now)
    }

    func input(elapsed: Double, timestamp: Double) -> SignalInput {
        let (index, _, t) = Self.scene(at: elapsed)
        let sample = Int((elapsed / sampleInterval).rounded())
        var busy = [Double](repeating: 0, count: topology.cores.count)
        var down = [Double](repeating: 0, count: topology.cores.count)
        let performance = firstPerformance + otherPerformance
        var traffic = 300.0
        var thermal = 0.0

        switch index {
        case 0:
            for (k, core) in efficiency.enumerated() { busy[core] = 0.04 + 0.02 * sin(elapsed * 0.7 + Double(k)) }
            for core in performance { down[core] = 0.85 }
        case 1:
            for (k, core) in efficiency.enumerated() { busy[core] = 0.75 + 0.2 * sin(elapsed * 0.9 + Double(k) * 0.5) }
            for core in performance { busy[core] = 0.02; down[core] = 0.8 }
            traffic = 600
        case 2:
            for core in efficiency { busy[core] = 0.1 }
            if let flicker = firstPerformance.first { busy[flicker] = sample % 2 == 0 ? 0.9 : 0.1 }
            for core in otherPerformance { down[core] = 0.6 }
            traffic = 900
        case 3:
            let swell = 0.5 + 0.45 * sin(t * 1.6)
            for core in efficiency { busy[core] = 0.15 }
            for core in firstPerformance { busy[core] = swell }
            for core in otherPerformance { down[core] = 0.7 }
            traffic = 1_500
        case 4:
            let level = min(1, t / 2)
            for core in busy.indices { busy[core] = level }
            traffic = 8_000
            thermal = t > 4 ? 1.0 / 3.0 : 0
        default:
            for core in efficiency { busy[core] = 0.02 }
            for core in performance { down[core] = min(0.9, t / 4) }
            traffic = 150
        }

        let frequency: [Double?] = busy.map { $0 < 0.01 ? nil : 0.25 + 0.75 * $0 }
        let average = busy.reduce(0, +) / Double(max(busy.count, 1))
        return SignalInput(
            timestamp: timestamp,
            coreBusy: busy,
            coreSystemShare: busy.map { $0 * 0.2 },
            coreFrequency: frequency,
            corePoweredDown: down,
            memoryUsed: 0.78 + 0.06 * average,
            memoryCompressed: 0.3,
            memoryTraffic: traffic,
            loadPerCore: average,
            thermal: thermal,
            contextSwitchRate: 2_000 + 60_000 * average,
            selfCores: 0
        )
    }
}
