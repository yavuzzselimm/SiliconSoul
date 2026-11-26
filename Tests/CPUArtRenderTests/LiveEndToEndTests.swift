import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import CPUArtTestSupport
import Foundation
import Testing

/// The project's central claim, tested end to end: real CPU activity on this
/// machine (not a script) changes the picture, and in the right place.
@Suite(.serialized)
struct LiveEndToEndTests {
    /// Runs the live pipeline in real time for `seconds`, rendering at 60 FPS.
    private func runLive(_ source: LiveFrameSource, _ offscreen: OffscreenRenderer, seconds: Double) -> SignalFrame {
        let start = monotonicSeconds()
        var frame = source.frame(at: start)
        var index = 0
        while monotonicSeconds() - start < seconds {
            index += 1
            let wait = start + Double(index) / 60 - monotonicSeconds()
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            frame = source.frame(at: monotonicSeconds())
            offscreen.render(frame)
        }
        return frame
    }

    @Test func realLoadBrightensTheArtwork() throws {
        try withExclusiveCPU {
            let source = try LiveFrameSource()
            let offscreen = try OffscreenRenderer(topology: source.topology, width: 400, height: 250)
            source.start()
            defer { source.stop() }

            let quietFrame = runLive(source, offscreen, seconds: 2)
            let quiet = offscreen.meanBrightness()

            let cores = source.topology.cores.count
            let busyFrame = try withBusyThreads(count: cores, qos: .userInitiated) {
                runLive(source, offscreen, seconds: 2.5)
            }
            let busy = offscreen.meanBrightness()

            #expect(busyFrame.totalLoad > 0.8, "measured load under full spin was \(busyFrame.totalLoad)")
            #expect(busyFrame.totalLoad > quietFrame.totalLoad + 0.3)
            #expect(busy > quiet * 1.5, "busy brightness \(busy) vs quiet \(quiet)")
        }
    }

    /// Background work runs only on E cores, so the band of the picture where
    /// the E strands live must light up while the P bands stay comparatively dark.
    @Test func backgroundLoadLightsTheEfficiencyBand() throws {
        try withExclusiveCPU {
            let source = try LiveFrameSource()
            let topology = source.topology
            try #require(topology.provenance.isAvailable && topology.efficiencyCount > 0)
            let offscreen = try OffscreenRenderer(topology: topology, width: 400, height: 250)
            source.start()
            defer { source.stop() }

            let frame = withBusyThreads(count: topology.efficiencyCount, qos: .background) {
                runLive(source, offscreen, seconds: 2.5)
            }

            let eCores = topology.cores.filter { $0.kind == .efficiency }.map(\.logicalID)
            let pCores = topology.cores.filter { $0.kind == .performance }.map(\.logicalID)
            let eBand = offscreen.meanBrightness(rows: offscreen.rows(forCores: eCores))
            let pBand = offscreen.meanBrightness(rows: offscreen.rows(forCores: pCores))
            let eLoad = eCores.map { Double(frame.cores[$0].load) }.reduce(0, +) / Double(eCores.count)

            #expect(eLoad > 0.7, "E cores measured \(eLoad)")
            #expect(eBand > pBand * 1.5, "E band \(eBand) vs P band \(pBand)")
        }
    }
}
