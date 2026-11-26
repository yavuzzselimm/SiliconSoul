import Foundation

/// How strongly each pair of cores is "working together".
///
/// strength = co-activity × (0.5 + 0.5 × positive correlation)
///   co-activity: geometric mean of the two cores' average load, so idle cores never link.
///   correlation: Pearson correlation of their recent load; rising and falling
///                together (one multi-threaded job) doubles the link.
enum CoreLinks {
    /// Upper triangle, row-major: (0,1), (0,2), …, (0,n-1), (1,2), …
    static func pairCount(cores: Int) -> Int { cores * (cores - 1) / 2 }

    static func index(_ i: Int, _ j: Int, cores: Int) -> Int {
        precondition(i != j, "a core has no link to itself")
        let (a, b) = i < j ? (i, j) : (j, i)
        return a * (2 * cores - a - 1) / 2 + (b - a - 1)
    }

    static func compute(histories: [[Double]]) -> (strengths: [Double], coherence: Double) {
        let n = histories.count
        var strengths = [Double](repeating: 0, count: pairCount(cores: n))
        let means = histories.map { mean($0) }
        var weightedCorrelation = 0.0
        var totalWeight = 0.0

        for i in 0..<n {
            for j in (i + 1)..<n {
                let coActivity = sqrt(max(0, means[i]) * max(0, means[j]))
                let r = max(0, pearson(histories[i], histories[j]))
                strengths[index(i, j, cores: n)] = coActivity * (0.5 + 0.5 * r)
                weightedCorrelation += coActivity * r
                totalWeight += coActivity
            }
        }
        // Coherence: how much the active cores move as one, 0…1.
        let coherence = totalWeight > 1e-6 ? weightedCorrelation / totalWeight : 0
        return (strengths, coherence)
    }

    /// 0 when either series is flat (correlation is undefined there).
    static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let count = min(a.count, b.count)
        guard count > 2 else { return 0 }
        let x = a.suffix(count), y = b.suffix(count)
        let mx = mean(x), my = mean(y)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for (u, v) in zip(x, y) {
            sxy += (u - mx) * (v - my)
            sxx += (u - mx) * (u - mx)
            syy += (v - my) * (v - my)
        }
        guard sxx > 1e-8, syy > 1e-8 else { return 0 }
        return sxy / sqrt(sxx * syy)
    }
}
