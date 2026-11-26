import Dispatch
import Foundation
import Synchronization
import Testing
@testable import CPUArtMetrics

/// These tests read the real machine and create real CPU load to prove the
/// numbers react to it. Serialized so one test's load doesn't leak into another.
@Suite(.serialized)
struct LiveMeasurementTests {
    @Test func topologyMatchesSysctl() throws {
        let topology = CPUTopology.detect()
        #expect(topology.cores.count == Int(try Sysctl.integer("hw.ncpu")))

        // IORegistry and sysctl are independent sources; they must agree.
        if topology.provenance.isAvailable, (try? Sysctl.integer("hw.nperflevels")) == 2 {
            #expect(topology.performanceCount == Int(try Sysctl.integer("hw.perflevel0.logicalcpu")))
            #expect(topology.efficiencyCount == Int(try Sysctl.integer("hw.perflevel1.logicalcpu")))
        }
    }

    @Test func spinningEveryCoreDrivesLoadNearFull() throws {
        let cores = Int(try Sysctl.integer("hw.ncpu"))
        let source = CPULoadSource()
        var snapshot = MetricSnapshot(sequence: 0, timestamp: 0)

        let loaded = try withBusyThreads(count: cores, qos: .userInitiated) {
            Thread.sleep(forTimeInterval: 0.3)  // let the scheduler spread the threads out
            try source.sample(into: &snapshot, now: 0)
            Thread.sleep(forTimeInterval: 1.0)
            try source.sample(into: &snapshot, now: 1)
            return try #require(snapshot.cpu)
        }

        #expect(loaded.total.busy > 0.85, "total busy was \(loaded.total.busy)")
        for (index, core) in loaded.cores.enumerated() {
            #expect(core.busy > 0.6, "cpu\(index) busy was \(core.busy)")
        }
    }

    /// Apple Silicon runs background-QoS threads only on efficiency cores. If our
    /// per-core array lines up with the device-tree ids, the E cluster must light up.
    @Test func backgroundWorkLandsOnEfficiencyCores() throws {
        let topology = CPUTopology.detect()
        try #require(topology.provenance.isAvailable && topology.efficiencyCount > 0)
        let source = CPULoadSource()
        var snapshot = MetricSnapshot(sequence: 0, timestamp: 0)

        let loaded = try withBusyThreads(count: topology.efficiencyCount, qos: .background) {
            Thread.sleep(forTimeInterval: 0.3)
            try source.sample(into: &snapshot, now: 0)
            Thread.sleep(forTimeInterval: 1.0)
            try source.sample(into: &snapshot, now: 1)
            return try #require(snapshot.cpu)
        }

        func mean(_ kind: CPUTopology.CoreKind) -> Double {
            let members = topology.cores.filter { $0.kind == kind }
            return members.map { loaded.cores[$0.logicalID].busy }.reduce(0, +) / Double(members.count)
        }
        let e = mean(.efficiency), p = mean(.performance)
        #expect(e > 0.7, "E cluster busy was \(e)")
        #expect(e > p + 0.3, "E \(e) vs P \(p)")
    }

    @Test func selfUsageSeesOwnWork() throws {
        let source = SelfUsageSource()
        var snapshot = MetricSnapshot(sequence: 0, timestamp: 0)
        try source.sample(into: &snapshot, now: monotonicSeconds())

        let end = monotonicSeconds() + 0.5
        var x: UInt64 = 0
        while monotonicSeconds() < end { x &+= 1 }
        try source.sample(into: &snapshot, now: monotonicSeconds())

        let usage = try #require(snapshot.selfUsage)
        #expect(usage.cpuCores > 0.7, "self usage was \(usage.cpuCores) (spun \(x) times)")
        #expect(usage.residentBytes > 0)
    }

    @Test func memoryMatchesInstalledRAM() throws {
        let source = MemorySource()
        var snapshot = MetricSnapshot(sequence: 0, timestamp: 0)
        try source.sample(into: &snapshot, now: monotonicSeconds())
        Thread.sleep(forTimeInterval: 0.2)
        try source.sample(into: &snapshot, now: monotonicSeconds())

        let memory = try #require(snapshot.memory)
        #expect(memory.totalBytes == UInt64(try Sysctl.integer("hw.memsize")))
        #expect(memory.usedBytes > 0 && memory.usedBytes <= memory.totalBytes)
        #expect(memory.paging != nil)
        #expect(snapshot.provenance[.memory]?.isAvailable == true)
    }

    @Test func processScanReadsAtLeastOurOwnProcess() throws {
        let source = ProcessActivitySource(minimumInterval: 0)
        var snapshot = MetricSnapshot(sequence: 0, timestamp: 0)
        try source.sample(into: &snapshot, now: monotonicSeconds())
        Thread.sleep(forTimeInterval: 0.2)
        try source.sample(into: &snapshot, now: monotonicSeconds())

        let processes = try #require(snapshot.processes)
        #expect(processes.processCount > 10)
        #expect(processes.readableProcessCount >= 1)
        #expect(processes.threadCount >= 1)
        #expect((processes.contextSwitchesPerSecond ?? -1) >= 0)
    }

    @Test func collectorSamplesOnItsOwnThreadAndStopsPromptly() throws {
        let collector = Collector(configuration: .init(sampleInterval: 0.05))
        collector.start()
        Thread.sleep(forTimeInterval: 0.5)

        let stopStarted = monotonicSeconds()
        collector.stop()
        #expect(monotonicSeconds() - stopStarted < 0.2)

        let history = collector.recentSnapshots()
        #expect(history.count >= 5)
        #expect(history.map(\.sequence) == history.map(\.sequence).sorted())
        let latest = try #require(collector.latest())
        #expect(latest.cpu != nil)
        #expect(latest.errors.isEmpty, "errors: \(latest.errors)")
        #expect(latest.provenance[.cpuFrequency]?.isAvailable == false)
        #expect(latest.provenance[.cpuTemperature]?.isAvailable == false)
    }
}

private final class StopFlag: Sendable {
    let value = Atomic<Bool>(false)
}

/// Runs `body` while `count` threads spin at the given QoS, then stops and joins them.
private func withBusyThreads<T>(count: Int, qos: QualityOfService, _ body: () throws -> T) rethrows -> T {
    let flag = StopFlag()
    let group = DispatchGroup()
    for _ in 0..<count {
        group.enter()
        let thread = Thread {
            var x: UInt64 = 0
            while !flag.value.load(ordering: .relaxed) { x &+= 1 }
            _ = x
            group.leave()
        }
        thread.qualityOfService = qos
        thread.start()
    }
    defer {
        flag.value.store(true, ordering: .relaxed)
        group.wait()
    }
    return try body()
}
