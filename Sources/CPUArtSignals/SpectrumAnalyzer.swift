import Accelerate

/// Fourier analysis of a core's recent load history. The result describes
/// *how* the load moves: steady load has no spectrum, slow swells land in
/// the low bins, rapid flicker in the high ones.
final class SpectrumAnalyzer {
    let size: Int
    let harmonicCount: Int

    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private let windowSum: Float
    private let zeros: [Float]

    init(size: Int, harmonicCount: Int) throws {
        precondition(harmonicCount >= 1 && harmonicCount < size / 2, "harmonics must fit below Nyquist")
        self.size = size
        self.harmonicCount = harmonicCount
        dft = try vDSP.DiscreteFourierTransform(
            previous: nil, count: size, direction: .forward,
            transformType: .complexComplex, ofType: Float.self
        )
        // A Hann window keeps the history's hard start/end edges from smearing energy across all bins.
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        windowSum = vDSP.sum(window)
        zeros = [Float](repeating: 0, count: size)
    }

    /// Amplitude of bins 1…harmonicCount of the mean-removed, windowed history.
    /// A sine of amplitude A that fits k whole periods in the window shows up as ≈A in bin k.
    func amplitudes(of history: [Double]) -> [Double] {
        let recent = history.suffix(size)
        let average = mean(recent)
        // Right-aligned; missing early samples count as "no deviation".
        var signal = zeros
        for (offset, value) in recent.enumerated() {
            signal[size - recent.count + offset] = Float(value - average)
        }
        let windowed = vDSP.multiply(signal, window)
        var real = zeros
        var imaginary = zeros
        dft.transform(inputReal: windowed, inputImaginary: zeros, outputReal: &real, outputImaginary: &imaginary)
        return (1...harmonicCount).map { bin in
            Double(hypot(real[bin], imaginary[bin]) * 2 / windowSum)
        }
    }

    /// Turns amplitudes into a waveform recipe: weights that sum to 1.
    /// With little fluctuation the weight sits on the fundamental (a calm
    /// sine); as fluctuation grows the measured spectrum takes over.
    static func harmonicShape(amplitudes: [Double], fluctuation: Double) -> (shape: [Double], complexity: Double) {
        var shape = [Double](repeating: 0, count: amplitudes.count)
        guard !shape.isEmpty else { return ([], 0) }
        let total = amplitudes.reduce(0, +)
        let weight = total > 1e-9 ? smoothstep(0.005, 0.06, fluctuation) : 0

        shape[0] = 1 - weight
        if weight > 0 {
            for index in amplitudes.indices {
                shape[index] += weight * amplitudes[index] / total
            }
        }
        // Spectral centroid, scaled to 0…1.
        let centroid = shape.indices.reduce(0) { $0 + shape[$1] * Double($1) }
        let complexity = amplitudes.count > 1 ? centroid / Double(amplitudes.count - 1) : 0
        return (shape, complexity)
    }
}
