import CPUArtMetrics
import CPUArtRender
import Foundation

/// Everything a user can tune. Stored as JSON; every key is optional, so a
/// file only needs the settings it changes. Values out of range are clamped
/// and reported, never silently accepted.
public struct ArtConfiguration: Equatable, Sendable {
    // Measurement
    public var sampleInterval = 0.1
    public var frequencyEnabled = true
    public var frequencySampleInterval = 0.5
    public var processScanEnabled = true
    public var processSampleInterval = 1.0
    // Rendering
    public var framesPerSecond = 60
    /// Drop to `calmFramesPerSecond` while the machine is quiet (less observer effect at idle).
    public var adaptiveFrameRate = true
    public var calmFramesPerSecond = 30
    public var maxParticles = 65_536
    public var strandsPerCore = 5
    public var exposure = 1.3
    public var lineWidth = 1.6
    // Window
    public var showStatusLine = true
    public var startFullscreen = false
    public var keepDisplayAwake = false

    public init() {}

    public var collector: Collector.Configuration {
        Collector.Configuration(
            sampleInterval: sampleInterval,
            processSampleInterval: processSampleInterval,
            frequencySampleInterval: frequencySampleInterval,
            frequencyEnabled: frequencyEnabled,
            processScanEnabled: processScanEnabled
        )
    }

    public var renderer: Renderer.Configuration {
        var configuration = Renderer.Configuration()
        configuration.maxParticles = maxParticles
        configuration.strandsPerCore = strandsPerCore
        configuration.exposure = Float(exposure)
        configuration.lineWidthPixels = Float(lineWidth)
        return configuration
    }

    /// Clamps every value into its supported range. Returns one warning per change.
    public func validated() -> (ArtConfiguration, [String]) {
        var c = self
        var warnings: [String] = []
        func clampValue<T: Comparable>(_ name: String, _ value: inout T, _ range: ClosedRange<T>) {
            let clamped = min(max(value, range.lowerBound), range.upperBound)
            if clamped != value {
                warnings.append("\(name) \(value) is outside \(range.lowerBound)…\(range.upperBound); using \(clamped)")
                value = clamped
            }
        }
        clampValue("sampleInterval", &c.sampleInterval, 0.02...10)
        clampValue("frequencySampleInterval", &c.frequencySampleInterval, c.sampleInterval...10)
        clampValue("processSampleInterval", &c.processSampleInterval, c.sampleInterval...60)
        clampValue("framesPerSecond", &c.framesPerSecond, 15...120)
        clampValue("calmFramesPerSecond", &c.calmFramesPerSecond, 15...c.framesPerSecond)
        clampValue("maxParticles", &c.maxParticles, 0...262_144)
        clampValue("strandsPerCore", &c.strandsPerCore, 1...12)
        clampValue("exposure", &c.exposure, 0.2...5)
        clampValue("lineWidth", &c.lineWidth, 0.5...6)
        return (c, warnings)
    }

    // MARK: - Files

    /// ~/Library/Application Support/CPU ART/config.json
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CPU ART", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    /// Reads a config file on top of the defaults. Unknown keys become warnings
    /// (usually a typo the user would want to know about).
    public static func load(from url: URL) throws -> (ArtConfiguration, [String]) {
        let data = try Data(contentsOf: url)
        let configuration = try JSONDecoder().decode(ArtConfiguration.self, from: data)
        var warnings: [String] = []
        if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let known = Set(CodingKeys.allCases.map(\.rawValue))
            for key in object.keys.sorted() where !known.contains(key) {
                warnings.append("unknown setting \"\(key)\" in \(url.lastPathComponent) was ignored")
            }
        }
        let (valid, clampWarnings) = configuration.validated()
        return (valid, warnings + clampWarnings)
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonData().write(to: url, options: .atomic)
    }
}

extension ArtConfiguration: Codable {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case sampleInterval, frequencyEnabled, frequencySampleInterval, processScanEnabled, processSampleInterval
        case framesPerSecond, adaptiveFrameRate, calmFramesPerSecond, maxParticles, strandsPerCore, exposure, lineWidth
        case showStatusLine, startFullscreen, keepDisplayAwake
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var c = ArtConfiguration()
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
            if let decoded = try container.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        try read(.sampleInterval, &c.sampleInterval)
        try read(.frequencyEnabled, &c.frequencyEnabled)
        try read(.frequencySampleInterval, &c.frequencySampleInterval)
        try read(.processScanEnabled, &c.processScanEnabled)
        try read(.processSampleInterval, &c.processSampleInterval)
        try read(.framesPerSecond, &c.framesPerSecond)
        try read(.adaptiveFrameRate, &c.adaptiveFrameRate)
        try read(.calmFramesPerSecond, &c.calmFramesPerSecond)
        try read(.maxParticles, &c.maxParticles)
        try read(.strandsPerCore, &c.strandsPerCore)
        try read(.exposure, &c.exposure)
        try read(.lineWidth, &c.lineWidth)
        try read(.showStatusLine, &c.showStatusLine)
        try read(.startFullscreen, &c.startFullscreen)
        try read(.keepDisplayAwake, &c.keepDisplayAwake)
        self = c
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sampleInterval, forKey: .sampleInterval)
        try container.encode(frequencyEnabled, forKey: .frequencyEnabled)
        try container.encode(frequencySampleInterval, forKey: .frequencySampleInterval)
        try container.encode(processScanEnabled, forKey: .processScanEnabled)
        try container.encode(processSampleInterval, forKey: .processSampleInterval)
        try container.encode(framesPerSecond, forKey: .framesPerSecond)
        try container.encode(adaptiveFrameRate, forKey: .adaptiveFrameRate)
        try container.encode(calmFramesPerSecond, forKey: .calmFramesPerSecond)
        try container.encode(maxParticles, forKey: .maxParticles)
        try container.encode(strandsPerCore, forKey: .strandsPerCore)
        try container.encode(exposure, forKey: .exposure)
        try container.encode(lineWidth, forKey: .lineWidth)
        try container.encode(showStatusLine, forKey: .showStatusLine)
        try container.encode(startFullscreen, forKey: .startFullscreen)
        try container.encode(keepDisplayAwake, forKey: .keepDisplayAwake)
    }
}
