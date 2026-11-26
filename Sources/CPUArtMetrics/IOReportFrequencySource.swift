import Darwin
import Foundation
import IOKit

// CPU frequency on Apple Silicon has no public API. IOReport (a private
// framework) reports how long each core spent in each DVFS state, and the
// power manager's device-tree node lists the frequency of each state.
// Weighting frequencies by residency gives the average frequency.
// Because this relies on private interfaces, it is labelled "derived" and
// switches itself off if anything doesn't look the way we expect.

public struct CoreFrequency: Sendable, Equatable {
    /// Share of the interval spent running at some DVFS state.
    public let activeFraction: Double
    /// Share of the interval the core was power-gated (DOWN).
    public let poweredDownFraction: Double
    /// Residency-weighted mean frequency while active; nil if the core never ran.
    public let activeMHz: Double?
}

public struct ClusterFrequency: Sendable {
    public let clusterID: Int
    public let kind: CPUTopology.CoreKind
    public let activeMHz: Double?
    public let minMHz: Double
    public let maxMHz: Double
}

public struct FrequencySample: Sendable {
    /// Indexed by logical CPU id.
    public let cores: [CoreFrequency]
    public let clusters: [ClusterFrequency]
}

enum FrequencyError: Error, CustomStringConvertible {
    case libraryMissing(String)
    case subscriptionFailed
    case sampleFailed
    case tableMissing(String)
    case implausibleTable(String)
    case channelMismatch(String)
    case stateOutOfTable(String, Int)

    var description: String {
        switch self {
        case .libraryMissing(let what): "IOReport unavailable: \(what)"
        case .subscriptionFailed: "IOReport subscription failed"
        case .sampleFailed: "IOReport sample failed"
        case .tableMissing(let key): "frequency table \(key) not found in pmgr"
        case .implausibleTable(let detail): "frequency table looks wrong: \(detail)"
        case .channelMismatch(let detail): "IOReport channels don't match topology: \(detail)"
        case .stateOutOfTable(let state, let count): "state \(state) is beyond the \(count)-entry frequency table"
        }
    }
}

/// Function pointers resolved at runtime, so a missing library degrades to "unavailable".
final class IOReportLibrary {
    typealias CopyChannels = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias CreateSubscription = @convention(c) (
        UnsafeMutableRawPointer?, CFMutableDictionary,
        UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?
    ) -> OpaquePointer?
    typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias CreateSamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias ChannelString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias StateCount = @convention(c) (CFDictionary) -> Int32
    typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    typealias StateResidency = @convention(c) (CFDictionary, Int32) -> Int64

    let copyChannelsInGroup: CopyChannels
    let createSubscription: CreateSubscription
    let createSamples: CreateSamples
    let createSamplesDelta: CreateSamplesDelta
    let channelName: ChannelString
    let stateCount: StateCount
    let stateName: StateName
    let stateResidency: StateResidency

    init() throws {
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else {
            throw FrequencyError.libraryMissing("dlopen libIOReport.dylib")
        }
        func load<T>(_ name: String, as _: T.Type) throws -> T {
            guard let pointer = dlsym(handle, name) else { throw FrequencyError.libraryMissing(name) }
            return unsafeBitCast(pointer, to: T.self)
        }
        copyChannelsInGroup = try load("IOReportCopyChannelsInGroup", as: CopyChannels.self)
        createSubscription = try load("IOReportCreateSubscription", as: CreateSubscription.self)
        createSamples = try load("IOReportCreateSamples", as: CreateSamples.self)
        createSamplesDelta = try load("IOReportCreateSamplesDelta", as: CreateSamplesDelta.self)
        channelName = try load("IOReportChannelGetChannelName", as: ChannelString.self)
        stateCount = try load("IOReportStateGetCount", as: StateCount.self)
        stateName = try load("IOReportStateGetNameForIndex", as: StateName.self)
        stateResidency = try load("IOReportStateGetResidency", as: StateResidency.self)
    }
}

/// Frequency of each DVFS state, in MHz, from the power manager's device-tree node.
struct FrequencyTables: Sendable {
    let efficiency: [Double]
    let performance: [Double]

    static func read() throws -> FrequencyTables {
        let pmgr = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        guard pmgr != 0 else { throw FrequencyError.tableMissing("IODeviceTree:/arm-io/pmgr") }
        defer { IOObjectRelease(pmgr) }
        return FrequencyTables(
            efficiency: try megahertz(raw: rawTable(pmgr, "voltage-states1-sram")),
            performance: try megahertz(raw: rawTable(pmgr, "voltage-states5-sram"))
        )
    }

    /// Each entry is a (frequency, voltage) pair of little-endian UInt32s; we keep the frequency.
    private static func rawTable(_ entry: io_registry_entry_t, _ key: String) throws -> [UInt32] {
        let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        guard let data = value as? Data, data.count >= 8 else { throw FrequencyError.tableMissing(key) }
        return stride(from: 0, to: data.count - 7, by: 8).map { offset in
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
    }

    /// M1–M3 store Hz, M4 stores kHz. A top state above 100 million can only be Hz.
    static func megahertz(raw: [UInt32]) throws -> [Double] {
        guard let maxRaw = raw.max(), maxRaw > 0 else { throw FrequencyError.implausibleTable("empty") }
        let divisor: Double = maxRaw > 100_000_000 ? 1_000_000 : 1_000
        let table = raw.map { Double($0) / divisor }
        let top = Double(maxRaw) / divisor
        guard (500...7000).contains(top) else {
            throw FrequencyError.implausibleTable("top state \(top) MHz")
        }
        return table
    }
}

/// Residency totals for one core (or, summed, one cluster) over an interval.
struct StateTotals: Equatable {
    var total = 0.0
    var active = 0.0
    var down = 0.0
    /// Σ residency × MHz over active states.
    var weightedMHz = 0.0

    static let zero = StateTotals()

    static func + (a: StateTotals, b: StateTotals) -> StateTotals {
        StateTotals(total: a.total + b.total, active: a.active + b.active,
                    down: a.down + b.down, weightedMHz: a.weightedMHz + b.weightedMHz)
    }

    var frequency: CoreFrequency {
        CoreFrequency(
            activeFraction: total > 0 ? active / total : 0,
            poweredDownFraction: total > 0 ? down / total : 0,
            activeMHz: active > 0 ? weightedMHz / active : nil
        )
    }
}

final class IOReportFrequencySource: MetricSource {
    let name = "frequency"
    let provides: [MetricID] = [.cpuFrequency]

    struct Channel {
        let name: String
        let states: [(name: String, residency: Int64)]
    }

    private struct Session {
        let library: IOReportLibrary
        let subscription: OpaquePointer
        let subscribed: CFMutableDictionary
        let tables: FrequencyTables
    }

    private let topology: CPUTopology
    private let minimumInterval: Double
    private var session: Session?
    private var setupFailure: String?
    private var previous: CFDictionary?
    private var lastTime: Double?
    private var lastResult: FrequencySample?

    private static let provenance = Provenance.derived(
        method: "IOReport DVFS state residency × pmgr frequency table (private API)"
    )

    init(topology: CPUTopology, minimumInterval: Double) {
        self.topology = topology
        self.minimumInterval = minimumInterval
    }

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        if let setupFailure {
            snapshot.provenance[.cpuFrequency] = .unavailable(reason: setupFailure)
            return
        }
        if let lastTime, now - lastTime < minimumInterval {
            if let lastResult { apply(lastResult, to: &snapshot) }
            return
        }

        let session: Session
        do {
            session = try self.session ?? Self.openSession()
            self.session = session
        } catch {
            // Missing capability, not a transient error: remember it and stop retrying.
            setupFailure = "\(error)"
            snapshot.provenance[.cpuFrequency] = .unavailable(reason: "\(error)")
            return
        }

        guard let current = session.library.createSamples(session.subscription, session.subscribed, nil)?.takeRetainedValue() else {
            throw FrequencyError.sampleFailed
        }
        let previous = self.previous
        self.previous = current
        lastTime = now
        guard let previous else { return }

        guard let delta = session.library.createSamplesDelta(previous, current, nil)?.takeRetainedValue() else {
            throw FrequencyError.sampleFailed
        }
        let result = try Self.buildSample(
            channels: Self.readChannels(delta, library: session.library),
            topology: topology,
            tables: session.tables
        )
        lastResult = result
        apply(result, to: &snapshot)
    }

    private func apply(_ result: FrequencySample, to snapshot: inout MetricSnapshot) {
        snapshot.frequency = result
        snapshot.provenance[.cpuFrequency] = Self.provenance
    }

    private static func openSession() throws -> Session {
        let library = try IOReportLibrary()
        let tables = try FrequencyTables.read()
        guard let channels = library.copyChannelsInGroup(
            "CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0
        )?.takeRetainedValue(),
            let mutable = CFDictionaryCreateMutableCopy(nil, 0, channels)
        else { throw FrequencyError.subscriptionFailed }

        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = library.createSubscription(nil, mutable, &subscribed, 0, nil),
              let subscribed = subscribed?.takeRetainedValue()
        else { throw FrequencyError.subscriptionFailed }
        return Session(library: library, subscription: subscription, subscribed: subscribed, tables: tables)
    }

    private static func readChannels(_ delta: CFDictionary, library: IOReportLibrary) -> [Channel] {
        guard let items = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return [] }
        return items.compactMap { item in
            let channel = item as CFDictionary
            guard let name = library.channelName(channel)?.takeUnretainedValue() as String? else { return nil }
            let count = library.stateCount(channel)
            guard count > 0 else { return nil }
            let states = (0..<count).map { index in
                (name: library.stateName(channel, index)?.takeUnretainedValue() as String? ?? "",
                 residency: library.stateResidency(channel, index))
            }
            return Channel(name: name, states: states)
        }
    }

    /// Channels are named like ECPU010 / PCPU120 (kind, cluster, core). Sorted by
    /// name they follow the same order as the logical CPU ids of that core kind.
    static func buildSample(channels: [Channel], topology: CPUTopology, tables: FrequencyTables) throws -> FrequencySample {
        var totals = [StateTotals](repeating: .zero, count: topology.cores.count)

        for (prefix, kind, table) in [("ECPU", CPUTopology.CoreKind.efficiency, tables.efficiency),
                                      ("PCPU", .performance, tables.performance)] {
            let kindChannels = channels.filter { $0.name.hasPrefix(prefix) }.sorted { $0.name < $1.name }
            let kindCores = topology.cores.filter { $0.kind == kind }
            guard kindChannels.count == kindCores.count else {
                throw FrequencyError.channelMismatch("\(kindChannels.count) \(prefix) channels for \(kindCores.count) \(kind.rawValue) cores")
            }
            for (channel, core) in zip(kindChannels, kindCores) {
                totals[core.logicalID] = try summarize(channel.states, table: table)
            }
        }

        let clusters = topology.clusterIDs.map { clusterID in
            let members = topology.cores.filter { $0.clusterID == clusterID }
            let kind = members.first?.kind ?? .unknown
            let table = kind == .efficiency ? tables.efficiency : tables.performance
            let sum = members.reduce(StateTotals.zero) { $0 + totals[$1.logicalID] }
            return ClusterFrequency(
                clusterID: clusterID,
                kind: kind,
                activeMHz: sum.frequency.activeMHz,
                minMHz: table.min() ?? 0,
                maxMHz: table.max() ?? 0
            )
        }
        return FrequencySample(cores: totals.map(\.frequency), clusters: clusters)
    }

    /// States are DOWN (power-gated), IDLE (clock-gated) and V<n>P<m>, where n
    /// indexes the frequency table.
    static func summarize(_ states: [(name: String, residency: Int64)], table: [Double]) throws -> StateTotals {
        var totals = StateTotals.zero
        for (name, residency) in states where residency > 0 {
            let ticks = Double(residency)
            totals.total += ticks
            if name == "DOWN" || name == "OFF" {
                totals.down += ticks
            } else if let index = voltageIndex(name) {
                guard index < table.count else { throw FrequencyError.stateOutOfTable(name, table.count) }
                totals.active += ticks
                totals.weightedMHz += ticks * table[index]
            }
            // IDLE and any unknown state count toward the total only.
        }
        return totals
    }

    static func voltageIndex(_ state: String) -> Int? {
        guard state.first == "V" else { return nil }
        let digits = state.dropFirst().prefix { $0.isNumber }
        return digits.isEmpty ? nil : Int(digits)
    }
}
