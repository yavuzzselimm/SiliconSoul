import CPUArtMetrics
import Foundation
import Testing
@testable import CPUArtSignals

/// Drives the engine with exact synthetic sequences: 10 Hz samples, 60 Hz frames.
private struct Harness {
    let engine: SignalEngine
    var time = 0.0
    var lastSample = -1.0

    init(cores: Int = 4) throws {
        let topology = CPUTopology(
            brand: "test",
            cores: (0..<cores).map { .init(logicalID: $0, kind: $0 < cores / 2 ? .efficiency : .performance, clusterID: $0 < cores / 2 ? 0 : 1) },
            provenance: .measured(source: "test")
        )
        engine = try SignalEngine(topology: topology)
    }

    /// Runs for `seconds`, feeding `busy(time)` every 0.1 s, and returns the last frame.
    @discardableResult
    mutating func run(_ seconds: Double, busy: (Double) -> [Double]) -> SignalFrame {
        var frame = engine.advance(to: time)
        let end = time + seconds
        while time < end - 1e-9 {
            time += 1.0 / 60
            if time - lastSample >= 0.1 - 1e-9 {
                lastSample = time
                engine.ingest(SignalInput(timestamp: time, coreBusy: busy(time), memoryUsed: 0.5))
            }
            frame = engine.advance(to: time)
        }
        return frame
    }
}

struct SignalEngineTests {
    @Test func idleMachineStaysCalm() throws {
        var h = try Harness()
        let frame = h.run(5) { _ in [0, 0, 0, 0] }
        #expect(frame.totalLoad < 0.001)
        #expect(frame.energy < 0.001)
        #expect(frame.spike == 0)
        #expect(frame.links.allSatisfy { $0 == 0 })
        for core in frame.cores {
            #expect(core.load < 0.001)
            #expect(core.harmonics[0] > 0.999, "idle cores keep the calm fundamental")
        }
    }

    @Test func loadGlidesInsteadOfJumping() throws {
        var h = try Harness()
        h.run(1) { _ in [0, 0, 0, 0] }
        var previous = h.run(0) { _ in [0, 0, 0, 0] }.cores[0].load
        var largestStep: Float = 0
        for _ in 0..<60 {
            let load = h.run(1.0 / 60) { _ in [1, 0, 0, 0] }.cores[0].load
            largestStep = max(largestStep, load - previous)
            previous = load
        }
        #expect(previous > 0.95, "reaches the target within a second")
        #expect(largestStep < 0.2, "no single frame jumps more than 0.2 (was \(largestStep))")
    }

    @Test func suddenJumpSparksThenFades() throws {
        var h = try Harness()
        h.run(1) { _ in [0.1, 0.1, 0.1, 0.1] }
        let sparked = h.run(0.2) { _ in [0.9, 0.1, 0.1, 0.1] }
        #expect(sparked.cores[0].spike > 0.5)
        #expect(sparked.cores[1].spike == 0)
        let later = h.run(3) { _ in [0.9, 0.1, 0.1, 0.1] }
        #expect(later.cores[0].spike < 0.05)
    }

    @Test func energyRisesFasterThanItCalms() throws {
        var h = try Harness()
        let charged = h.run(3) { _ in [1, 1, 1, 1] }
        let rise = charged.energy
        let calmed = h.run(3) { _ in [0, 0, 0, 0] }
        #expect(rise > 0.7)
        // Same 3 s each way: charging covered most of the distance, calming far less of it.
        #expect(calmed.energy > 0.4, "energy only fades slowly (was \(calmed.energy))")
    }

    @Test func burstyCoreGetsComplexShape() throws {
        var h = try Harness()
        // Core 0 flickers every sample; core 1 is steady at the same average.
        let frame = h.run(8) { t in
            let flicker = Int((t * 10).rounded()) % 2 == 0 ? 0.9 : 0.1
            return [flicker, 0.5, 0, 0]
        }
        #expect(frame.cores[0].complexity > frame.cores[1].complexity + 0.3)
        #expect(frame.cores[0].volatility > 0.3)
        #expect(frame.cores[1].harmonics[0] > 0.99)
    }

    @Test func coresSharingWorkAreLinked() throws {
        var h = try Harness()
        let frame = h.run(6) { t in
            let swell = 0.5 + 0.4 * sin(t * 2)
            return [swell, swell, 0, 0]
        }
        #expect(frame.link(0, 1) > 0.3)
        #expect(frame.link(2, 3) == 0)
        #expect(frame.link(0, 2) == 0)
    }

    @Test func seedComesFromMeasurements() {
        let a = SignalInput(timestamp: 0, coreBusy: [0.1, 0.2], memoryUsed: 0.5)
        let b = SignalInput(timestamp: 99, coreBusy: [0.1, 0.2], memoryUsed: 0.5)
        let c = SignalInput(timestamp: 0, coreBusy: [0.1, 0.3], memoryUsed: 0.5)
        #expect(SignalEngine.seed(from: a) == SignalEngine.seed(from: b), "the clock doesn't feed the seed")
        #expect(SignalEngine.seed(from: a) != SignalEngine.seed(from: c))
    }

    @Test func sameInputsGiveSameFrames() throws {
        var first = try Harness()
        var second = try Harness()
        let pattern: (Double) -> [Double] = { t in [abs(sin(t)), abs(cos(t * 3)), 0.2, t.truncatingRemainder(dividingBy: 1)] }
        let a = first.run(4, busy: pattern)
        let b = second.run(4, busy: pattern)
        #expect(a.cores.map(\.load) == b.cores.map(\.load))
        #expect(a.links == b.links)
        #expect(a.energy == b.energy)
    }

    @Test func missingInputsAreReportedNotZeroed() throws {
        var h = try Harness()
        let frame = h.run(1) { _ in [0.5, 0.5, 0.5, 0.5] }
        #expect(frame.availability.memory)
        #expect(!frame.availability.frequency)
        #expect(!frame.availability.thermal)
    }

    @Test func realCollectorFeedsTheEngine() throws {
        let collector = Collector()
        collector.sampleNow()
        Thread.sleep(forTimeInterval: 0.3)
        collector.sampleNow()
        let engine = try SignalEngine(topology: collector.topology)
        let frame = engine.update(from: collector, now: monotonicSeconds())
        #expect(frame.cores.count == collector.topology.cores.count)
        #expect(frame.dataAge < 1)
        #expect(frame.seed != 0)
        #expect(frame.availability.memory)
    }
}

struct SlowSignalStartTests {
    @Test func slowSignalsStartAtTheirFirstMeasurement() throws {
        let topology = CPUTopology(brand: "t", cores: [.init(logicalID: 0, kind: .performance, clusterID: 0)], provenance: .measured(source: "t"))
        let engine = try SignalEngine(topology: topology)
        engine.ingest(SignalInput(timestamp: 0, coreBusy: [0], memoryUsed: 0.8, loadPerCore: 0.3))
        let frame = engine.advance(to: 0.016)
        #expect(abs(frame.memoryUsed - 0.8) < 1e-6)
        #expect(abs(frame.loadPerCore - 0.3) < 1e-6)
        #expect(frame.cores[0].load == 0, "load still rises from darkness")
    }
}

struct StatusLineTests {
    private func frame(dataAge: Double) throws -> SignalFrame {
        let topology = CPUTopology(brand: "Test CPU", cores: [.init(logicalID: 0, kind: .performance, clusterID: 0)], provenance: .measured(source: "t"))
        var frame = try SignalEngine(topology: topology).advance(to: 0)
        frame.dataAge = dataAge
        return frame
    }

    private let topology = CPUTopology(brand: "Test CPU", cores: [.init(logicalID: 0, kind: .performance, clusterID: 0)], provenance: .measured(source: "t"))

    @Test func syntheticSourceIsAnnounced() throws {
        let text = StatusLine.make(frame: try frame(dataAge: 0), snapshot: nil, topology: topology,
                                   synthetic: true, fps: 60, sceneName: "idle")
        #expect(text.hasPrefix("SYNTHETIC DEMO"))
        #expect(text.contains("scene: idle"))
    }

    @Test func liveSourceNamesTheMachineAndMissingData() throws {
        let text = StatusLine.make(frame: try frame(dataAge: 0.05), snapshot: nil, topology: topology, synthetic: false, fps: 60)
        #expect(text.hasPrefix("LIVE · Test CPU"))
        #expect(text.contains("freq n/a"))
    }

    @Test func staleDataIsCalledOut() throws {
        let text = StatusLine.make(frame: try frame(dataAge: 5), snapshot: nil, topology: topology, synthetic: false, fps: 60)
        #expect(text.contains("no new data for 5 s"))
    }
}

struct SpikeNoiseTests {
    @Test func everydayJitterDoesNotSpark() throws {
        let topology = CPUTopology(brand: "t", cores: [.init(logicalID: 0, kind: .efficiency, clusterID: 0)], provenance: .measured(source: "t"))
        let engine = try SignalEngine(topology: topology)
        var highest: Float = 0
        for index in 0..<100 {
            let t = Double(index) / 10
            // Typical idle core: hops between 5 % and 25 % from one 100 ms sample to the next.
            engine.ingest(SignalInput(timestamp: t, coreBusy: [index % 2 == 0 ? 0.05 : 0.25]))
            highest = max(highest, engine.advance(to: t).cores[0].spike)
        }
        #expect(highest == 0)
    }
}

struct FrameRatePolicyTests {
    private func frame(load: Double, seconds: Double) throws -> SignalFrame {
        let topology = CPUTopology(brand: "t", cores: [.init(logicalID: 0, kind: .performance, clusterID: 0)], provenance: .measured(source: "t"))
        let engine = try SignalEngine(topology: topology)
        var t = 0.0
        var frame = engine.advance(to: 0)
        while t < seconds {
            t += 0.1
            engine.ingest(SignalInput(timestamp: t, coreBusy: [load]))
            frame = engine.advance(to: t)
        }
        return frame
    }

    @Test func slowsDownOnlyAfterSustainedCalm() throws {
        let calm = try frame(load: 0, seconds: 1)
        var policy = FrameRatePolicy(active: 60, calm: 30)
        #expect(policy.update(frame: calm, now: 0) == 60)
        #expect(policy.update(frame: calm, now: 2.9) == 60)
        #expect(policy.update(frame: calm, now: 3.1) == 30)
    }

    @Test func speedsUpImmediatelyUnderLoad() throws {
        let calm = try frame(load: 0, seconds: 1)
        let busy = try frame(load: 1, seconds: 3)
        var policy = FrameRatePolicy(active: 60, calm: 30)
        _ = policy.update(frame: calm, now: 0)
        _ = policy.update(frame: calm, now: 5)
        #expect(policy.current == 30)
        #expect(policy.update(frame: busy, now: 5.1) == 60)
    }

    @Test func calmRateNeverExceedsActiveRate() {
        #expect(FrameRatePolicy(active: 24, calm: 30).calm == 24)
    }
}
