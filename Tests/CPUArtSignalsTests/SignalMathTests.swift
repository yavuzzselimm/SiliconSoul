import Foundation
import Testing
@testable import CPUArtSignals

struct SpringTests {
    @Test func reachesTargetWithoutOvershoot() {
        var spring = CriticallyDampedSpring(value: 0, halfLife: 0.2)
        var highest = 0.0
        for _ in 0..<120 {
            spring.step(toward: 1, dt: 1.0 / 60)
            highest = max(highest, spring.value)
        }
        #expect(abs(spring.value - 1) < 0.01)
        #expect(highest <= 1.0 + 1e-9)
    }

    @Test func staysStableWithHugeTimeStep() {
        var spring = CriticallyDampedSpring(value: 0, halfLife: 0.1)
        spring.step(toward: 1, dt: 100)
        #expect(spring.value.isFinite && abs(spring.value - 1) < 1e-6)
    }

    @Test func velocityPointsTowardTarget() {
        var spring = CriticallyDampedSpring(value: 0, halfLife: 0.2)
        spring.step(toward: 1, dt: 1.0 / 60)
        #expect(spring.velocity > 0)
    }
}

struct SpectrumTests {
    let analyzer = try! SpectrumAnalyzer(size: 64, harmonicCount: 16)

    @Test func steadyLoadIsAPureFundamental() {
        let history = Array(repeating: 0.7, count: 64)
        let amplitudes = analyzer.amplitudes(of: history)
        #expect(amplitudes.allSatisfy { $0 < 1e-6 })
        let result = SpectrumAnalyzer.harmonicShape(amplitudes: amplitudes, fluctuation: 0)
        #expect(result.shape[0] == 1)
        #expect(result.complexity == 0)
    }

    @Test func periodicLoadPeaksInItsBin() {
        // 4 whole periods in the window → bin 4 → harmonic index 3.
        let history = (0..<64).map { 0.5 + 0.3 * sin(2 * .pi * 4 * Double($0) / 64) }
        let amplitudes = analyzer.amplitudes(of: history)
        #expect(amplitudes.indices.max { amplitudes[$0] < amplitudes[$1] } == 3)
        #expect(abs(amplitudes[3] - 0.3) < 0.03, "amplitude was \(amplitudes[3])")

        let result = SpectrumAnalyzer.harmonicShape(amplitudes: amplitudes, fluctuation: standardDeviation(history))
        #expect(result.shape.indices.max { result.shape[$0] < result.shape[$1] } == 3)
        #expect(abs(result.shape.reduce(0, +) - 1) < 1e-9)
    }

    @Test func fasterFlickerMeansHigherComplexity() {
        let slow = (0..<64).map { 0.5 + 0.3 * sin(2 * .pi * 2 * Double($0) / 64) }
        let fast = (0..<64).map { 0.5 + 0.3 * sin(2 * .pi * 12 * Double($0) / 64) }
        func complexity(_ h: [Double]) -> Double {
            SpectrumAnalyzer.harmonicShape(amplitudes: analyzer.amplitudes(of: h), fluctuation: standardDeviation(h)).complexity
        }
        #expect(complexity(fast) > complexity(slow) + 0.3)
    }

    @Test func shortHistoryIsPaddedNotCrashed() {
        let amplitudes = analyzer.amplitudes(of: [0.1, 0.9, 0.1])
        #expect(amplitudes.count == 16)
        #expect(amplitudes.allSatisfy { $0.isFinite })
    }
}

struct CoreLinkTests {
    @Test func pairIndexCoversUpperTriangle() {
        let n = 12
        var seen = Set<Int>()
        for i in 0..<n {
            for j in (i + 1)..<n {
                let index = CoreLinks.index(i, j, cores: n)
                #expect(index == CoreLinks.index(j, i, cores: n))
                seen.insert(index)
            }
        }
        #expect(seen == Set(0..<CoreLinks.pairCount(cores: n)))
    }

    @Test func idleCoresNeverLink() {
        let idle = Array(repeating: 0.0, count: 32)
        let result = CoreLinks.compute(histories: [idle, idle])
        #expect(result.strengths == [0])
        #expect(result.coherence == 0)
    }

    @Test func coreMovingTogetherLinkTwiceAsStrong() {
        // Both series average exactly 0.5, so co-activity is equal and only correlation differs.
        let wave = (0..<32).map { $0 % 4 < 2 ? 0.1 : 0.9 }
        let opposite = wave.map { 1 - $0 }
        let together = CoreLinks.compute(histories: [wave, wave])
        let apart = CoreLinks.compute(histories: [wave, opposite])
        #expect(abs(together.strengths[0] - 2 * apart.strengths[0]) < 1e-6)
        #expect(together.coherence > 0.99)
        #expect(apart.coherence == 0)
    }

    @Test func flatSeriesHaveNoCorrelation() {
        #expect(CoreLinks.pearson(Array(repeating: 1, count: 10), Array(repeating: 1, count: 10)) == 0)
    }
}
