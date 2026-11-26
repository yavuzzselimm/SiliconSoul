import Testing
@testable import CPUArtMetrics

struct RingBufferTests {
    @Test func keepsInsertionOrderBeforeFull() {
        var buffer = RingBuffer<Int>(capacity: 4)
        [1, 2, 3].forEach { buffer.append($0) }
        #expect(Array(buffer) == [1, 2, 3])
        #expect(buffer.last == 3)
        #expect(buffer.count == 3)
    }

    @Test func dropsOldestWhenFull() {
        var buffer = RingBuffer<Int>(capacity: 3)
        (1...7).forEach { buffer.append($0) }
        #expect(Array(buffer) == [5, 6, 7])
        #expect(buffer.last == 7)
        #expect(buffer.count == 3)
    }

    @Test func emptyBufferHasNoLast() {
        let buffer = RingBuffer<Int>(capacity: 2)
        #expect(buffer.last == nil)
        #expect(Array(buffer).isEmpty)
    }
}

struct CPULoadMathTests {
    // Tick array order: user, system, idle, nice.

    @Test func fractionsComeFromTickDeltas() {
        let load = CPULoadSource.load(from: [100, 50, 1000, 0], to: [130, 60, 1060, 0])
        #expect(abs(load.user - 0.3) < 1e-9)
        #expect(abs(load.system - 0.1) < 1e-9)
        #expect(abs(load.idle - 0.6) < 1e-9)
        #expect(abs(load.busy - 0.4) < 1e-9)
    }

    @Test func handlesCounterWraparound() {
        let load = CPULoadSource.load(from: [UInt32.max - 9, 0, 0, 0], to: [10, 0, 0, 20])
        #expect(abs(load.user - 0.5) < 1e-9)
        #expect(abs(load.nice - 0.5) < 1e-9)
    }

    @Test func noElapsedTicksMeansIdle() {
        #expect(CPULoadSource.load(from: [5, 5, 5, 5], to: [5, 5, 5, 5]) == .idleCore)
    }

    @Test func averageIsMeanOfCores() {
        let a = CoreLoad(user: 1, system: 0, nice: 0, idle: 0)
        let b = CoreLoad.idleCore
        let avg = CPULoadSource.average([a, b])
        #expect(abs(avg.busy - 0.5) < 1e-9)
    }
}

struct FrequencyMathTests {
    @Test func parsesVoltageStateIndex() {
        #expect(IOReportFrequencySource.voltageIndex("V3P15") == 3)
        #expect(IOReportFrequencySource.voltageIndex("V12P6") == 12)
        #expect(IOReportFrequencySource.voltageIndex("IDLE") == nil)
        #expect(IOReportFrequencySource.voltageIndex("DOWN") == nil)
        #expect(IOReportFrequencySource.voltageIndex("V") == nil)
    }

    @Test func detectsTableUnits() throws {
        // M4 stores kHz, earlier chips store Hz; both must come out in MHz.
        #expect(try FrequencyTables.megahertz(raw: [1_020_000, 2_592_000]) == [1020, 2592])
        #expect(try FrequencyTables.megahertz(raw: [600_000_000, 3_228_000_000]) == [600, 3228])
        #expect(throws: FrequencyError.self) { try FrequencyTables.megahertz(raw: [42, 99]) }
    }

    @Test func weightsFrequencyByResidency() throws {
        let table = [1000.0, 2000.0, 3000.0]
        let totals = try IOReportFrequencySource.summarize(
            [("DOWN", 100), ("IDLE", 500), ("V0P2", 100), ("V2P0", 300)],
            table: table
        )
        let f = totals.frequency
        #expect(abs(f.activeFraction - 0.4) < 1e-9)
        #expect(abs(f.poweredDownFraction - 0.1) < 1e-9)
        // (100 × 1000 + 300 × 3000) / 400
        #expect(abs((f.activeMHz ?? 0) - 2500) < 1e-9)
    }

    @Test func idleCoreHasNoFrequency() throws {
        let totals = try IOReportFrequencySource.summarize([("IDLE", 1000)], table: [1000])
        #expect(totals.frequency.activeMHz == nil)
        #expect(totals.frequency.activeFraction == 0)
    }

    @Test func rejectsStateBeyondTable() {
        #expect(throws: FrequencyError.self) {
            try IOReportFrequencySource.summarize([("V5P0", 10)], table: [1000, 2000])
        }
    }
}

struct RingBufferSuffixTests {
    @Test func suffixReturnsNewestInOrder() {
        var buffer = RingBuffer<Int>(capacity: 4)
        (1...6).forEach { buffer.append($0) }
        #expect(buffer.suffix(2) == [5, 6])
        #expect(buffer.suffix(10) == [3, 4, 5, 6])
        #expect(buffer.suffix(0).isEmpty)
    }
}
