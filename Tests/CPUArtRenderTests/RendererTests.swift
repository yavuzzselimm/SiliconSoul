import CPUArtMetrics
import CPUArtSignals
import CPUArtTestSupport
import Foundation
import Metal
import Testing
@testable import CPUArtRender

private func testTopology() -> CPUTopology {
    CPUTopology(
        brand: "test",
        cores: [
            .init(logicalID: 0, kind: .efficiency, clusterID: 0),
            .init(logicalID: 1, kind: .efficiency, clusterID: 0),
            .init(logicalID: 2, kind: .performance, clusterID: 1),
            .init(logicalID: 3, kind: .performance, clusterID: 1),
            .init(logicalID: 4, kind: .performance, clusterID: 2),
            .init(logicalID: 5, kind: .performance, clusterID: 2),
        ],
        provenance: .measured(source: "test")
    )
}

struct GPULayoutTests {
    @Test func globalsAreTwentyFiveScalars() {
        // Must match `struct Globals` in the shader field for field.
        #expect(MemoryLayout<GlobalUniforms>.size == 25 * 4)
        #expect(MemoryLayout<GlobalUniforms>.stride == 25 * 4)
    }

    @Test func corePackingPutsFieldsWhereTheShaderReadsThem() throws {
        let topology = testTopology()
        let engine = try SignalEngine(topology: topology)
        engine.ingest(SignalInput(timestamp: 0, coreBusy: [0, 0, 0, 0, 0, 0]))
        engine.ingest(SignalInput(timestamp: 0.1, coreBusy: [0, 0, 1, 0, 0, 0]))
        let frame = engine.advance(to: 1)
        let layout = CoreLayout(topology: topology)
        let data = packCores(frame, layout: layout, phases: [0, 0, 1.5, 0, 0, 0])

        #expect(data.count == 6 * CoreParamsLayout.stride)
        let core2 = 2 * CoreParamsLayout.stride
        #expect(data[core2] == frame.cores[2].load)
        #expect(data[core2 + CoreParamsLayout.harmonics] == frame.cores[2].harmonics[0])
        #expect(data[core2 + CoreParamsLayout.baseY] == layout.baseY[2])
        #expect(data[core2 + CoreParamsLayout.phase] == 1.5)
    }

    @Test func layoutStacksCoresAndColoursByKind() {
        let layout = CoreLayout(topology: testTopology())
        #expect(layout.baseY == layout.baseY.sorted(by: >), "top to bottom in logical order")
        #expect(layout.baseY.allSatisfy { abs($0) <= 0.75 })
        #expect(layout.colors[0] == CoreLayout.violet)
        #expect(layout.colors[2] == CoreLayout.cyan)
        #expect(layout.colors[4] == CoreLayout.electricBlue)
        // Wider gap between clusters than within one.
        #expect(layout.baseY[1] - layout.baseY[2] > layout.baseY[0] - layout.baseY[1])
    }
}

@Suite(.serialized)
struct RenderingTests {
    /// Renders `seconds` of frames at 60 FPS with every core held at `load`.
    private func render(load: Double, seconds: Double = 2) throws -> OffscreenRenderer {
        // Rendering keeps a CPU thread busy; don't let it overlap tests that measure CPU load.
        try withExclusiveCPU { try renderUnlocked(load: load, seconds: seconds) }
    }

    private func renderUnlocked(load: Double, seconds: Double) throws -> OffscreenRenderer {
        let topology = testTopology()
        let engine = try SignalEngine(topology: topology)
        let offscreen = try OffscreenRenderer(topology: topology, width: 320, height: 200)
        let frames = Int(seconds * 60)
        for index in 0...frames {
            let t = Double(index) / 60
            if index % 6 == 0 {
                engine.ingest(SignalInput(timestamp: t, coreBusy: Array(repeating: load, count: 6), memoryUsed: 0.8))
            }
            offscreen.render(engine.advance(to: t))
        }
        return offscreen
    }

    @Test func shadersCompileAndAFrameRenders() throws {
        let offscreen = try render(load: 0.5, seconds: 0.2)
        #expect(offscreen.pixels().count == 320 * 200 * 4)
    }

    @Test func idleMachineIsNearlyBlack() throws {
        let brightness = try render(load: 0).meanBrightness()
        #expect(brightness < 0.04, "idle mean brightness was \(brightness)")
    }

    @Test func busyMachineIsMuchBrighterThanIdle() throws {
        let idle = try render(load: 0).meanBrightness()
        let busy = try render(load: 1).meanBrightness()
        #expect(busy > idle * 4, "busy \(busy) vs idle \(idle)")
    }

    @Test func snapshotWritesAPNG() throws {
        let offscreen = try render(load: 0.7, seconds: 0.5)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cpuart-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try offscreen.writePNG(to: url)
        let header = try Data(contentsOf: url).prefix(8)
        #expect(header == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }
}

struct ScriptedSourceTests {
    @Test func scenesLoopAndCoverTheCycle() {
        #expect(ScriptedFrameSource.scene(at: 0).index == 0)
        #expect(ScriptedFrameSource.scene(at: 6.5).index == 1)
        #expect(ScriptedFrameSource.scene(at: ScriptedFrameSource.cycleDuration + 0.1).index == 0)
    }

    @Test func scriptIsDeterministic() throws {
        let a = try ScriptedFrameSource(topology: testTopology())
        let b = try ScriptedFrameSource(topology: testTopology())
        var lastA: SignalFrame?
        var lastB: SignalFrame?
        for index in 0..<600 {
            lastA = a.frame(at: Double(index) / 60)
            lastB = b.frame(at: Double(index) / 60)
        }
        #expect(lastA?.cores.map(\.load) == lastB?.cores.map(\.load))
        #expect(lastA?.seed == lastB?.seed)
    }
}

@Suite(.serialized)
struct RendererConfigurationTests {
    @Test func zeroParticlesStillRenders() throws {
        try withExclusiveCPU { try zeroParticles() }
    }

    private func zeroParticles() throws {
        var configuration = Renderer.Configuration()
        configuration.maxParticles = 0
        let topology = CPUTopology(brand: "t", cores: [.init(logicalID: 0, kind: .performance, clusterID: 0)], provenance: .measured(source: "t"))
        let engine = try SignalEngine(topology: topology)
        let offscreen = try OffscreenRenderer(topology: topology, width: 160, height: 100, configuration: configuration)
        for index in 0..<60 {
            let t = Double(index) / 60
            if index % 6 == 0 { engine.ingest(SignalInput(timestamp: t, coreBusy: [1])) }
            offscreen.render(engine.advance(to: t))
        }
        #expect(offscreen.meanBrightness() > 0.02, "the strands are still drawn")
    }
}
