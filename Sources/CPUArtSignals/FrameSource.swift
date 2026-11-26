import CPUArtMetrics

/// Anything that can hand the renderer a SignalFrame for a given moment.
public protocol FrameSource: AnyObject {
    /// True when the signals are scripted rather than measured; the UI must say so.
    var isSynthetic: Bool { get }
    var topology: CPUTopology { get }
    func frame(at now: Double) -> SignalFrame
}

extension ScriptedFrameSource: FrameSource {
    public var isSynthetic: Bool { true }
}

/// The real pipeline: collector thread (measurements) → signal engine (per frame).
public final class LiveFrameSource: FrameSource {
    public let collector: Collector
    public let engine: SignalEngine
    public var isSynthetic: Bool { false }
    public var topology: CPUTopology { collector.topology }

    public init(configuration: Collector.Configuration = Collector.Configuration()) throws {
        collector = Collector(configuration: configuration)
        engine = try SignalEngine(topology: collector.topology)
    }

    public func start() { collector.start() }
    public func stop() { collector.stop() }

    public func frame(at now: Double) -> SignalFrame {
        engine.update(from: collector, now: now)
    }

    /// The newest raw measurements, for the status line.
    public func latestSnapshot() -> MetricSnapshot? {
        collector.latest()
    }
}
