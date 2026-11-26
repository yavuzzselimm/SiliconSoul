import Dispatch
import Foundation
import Synchronization

/// Samples every source on its own thread at a fixed interval and keeps a short
/// history. Readers (the renderer later on) only take the lock for a copy.
public final class Collector: @unchecked Sendable {
    // @unchecked: `sources` and `sequence` are only touched by the sampling
    // thread, or by sampleNow() before start(). Shared state sits behind `history`.

    public struct Configuration: Sendable {
        /// Seconds between samples.
        public var sampleInterval: Double
        /// Seconds between full process scans (more expensive than the rest).
        public var processSampleInterval: Double
        /// Seconds between IOReport frequency samples (~3 ms of kernel work each).
        public var frequencySampleInterval: Double
        public var historyCapacity: Int

        public init(
            sampleInterval: Double = 0.1,
            processSampleInterval: Double = 1.0,
            frequencySampleInterval: Double = 0.25,
            historyCapacity: Int = 600
        ) {
            self.sampleInterval = min(max(sampleInterval, 0.02), 10)
            self.processSampleInterval = max(processSampleInterval, self.sampleInterval)
            self.frequencySampleInterval = max(frequencySampleInterval, self.sampleInterval)
            self.historyCapacity = max(historyCapacity, 1)
        }
    }

    public let configuration: Configuration
    public let topology: CPUTopology

    private let sources: [any MetricSource]
    private var sequence: UInt64 = 0
    private let history: Mutex<RingBuffer<MetricSnapshot>>
    private let running = Atomic<Bool>(false)
    private let started = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    private let finished = DispatchSemaphore(value: 0)

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        let topology = CPUTopology.detect()
        self.topology = topology
        history = Mutex(RingBuffer(capacity: configuration.historyCapacity))
        sources = [
            CPULoadSource(),
            IOReportFrequencySource(topology: topology, minimumInterval: configuration.frequencySampleInterval),
            MemorySource(),
            LoadAverageSource(),
            ThermalSource(),
            ProcessActivitySource(minimumInterval: configuration.processSampleInterval),
            SelfUsageSource(),
        ]
    }

    /// Starts the sampling thread. A collector runs once; make a new one to restart.
    public func start() {
        let (exchanged, _) = started.compareExchange(expected: false, desired: true, ordering: .relaxed)
        precondition(exchanged, "Collector.start() called twice")
        running.store(true, ordering: .relaxed)

        let thread = Thread { [self] in runLoop() }
        thread.name = "cpuart.collector"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// Stops sampling and waits for the thread to exit.
    public func stop() {
        guard running.exchange(false, ordering: .relaxed) else { return }
        wake.signal()
        finished.wait()
    }

    public func latest() -> MetricSnapshot? {
        history.withLock { $0.last }
    }

    /// Oldest first.
    public func recentSnapshots() -> [MetricSnapshot] {
        history.withLock { Array($0) }
    }

    /// Snapshots newer than `sequence`, oldest first.
    public func snapshots(after sequence: UInt64) -> [MetricSnapshot] {
        history.withLock { $0.filter { $0.sequence > sequence } }
    }

    /// Takes one sample on the calling thread. Only valid before start().
    @discardableResult
    public func sampleNow() -> MetricSnapshot {
        precondition(!started.load(ordering: .relaxed), "sampleNow() must not race the sampling thread")
        let snapshot = takeSample()
        history.withLock { $0.append(snapshot) }
        return snapshot
    }

    private func runLoop() {
        var deadline = monotonicSeconds()
        while running.load(ordering: .relaxed) {
            let snapshot = takeSample()
            history.withLock { $0.append(snapshot) }

            deadline += configuration.sampleInterval
            let now = monotonicSeconds()
            // After a stall (e.g. the Mac slept) skip ahead instead of bursting to catch up.
            if deadline < now { deadline = now }
            // Waiting on a semaphore instead of sleeping lets stop() wake us immediately.
            _ = wake.wait(timeout: .now() + (deadline - now))
        }
        finished.signal()
    }

    private func takeSample() -> MetricSnapshot {
        sequence += 1
        let now = monotonicSeconds()
        var snapshot = MetricSnapshot(sequence: sequence, timestamp: now, provenance: baseProvenance())

        for source in sources {
            for id in source.provides {
                snapshot.provenance[id] = .unavailable(reason: "warming up (needs two samples)")
            }
            do {
                try source.sample(into: &snapshot, now: now)
            } catch {
                snapshot.errors[source.name] = "\(error)"
                for id in source.provides {
                    snapshot.provenance[id] = .unavailable(reason: "\(error)")
                }
            }
        }
        return snapshot
    }

    private func baseProvenance() -> [MetricID: Provenance] {
        [
            .coreTopology: topology.provenance,
            .interrupts: .unavailable(reason: "no system-wide interrupt counter is readable without root"),
            .cpuTemperature: .unavailable(reason: "no supported API; only the thermal pressure level is public"),
        ]
    }
}
