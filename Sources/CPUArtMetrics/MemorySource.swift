import Darwin

public struct MemorySample: Sendable {
    public let totalBytes: UInt64
    /// Anonymous memory owned by processes (internal pages minus purgeable).
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    /// Physical memory occupied by the compressor.
    public let compressedBytes: UInt64
    /// File-backed and purgeable pages; the system can drop these at will.
    public let cachedFileBytes: UInt64
    public let freeBytes: UInt64
    public let paging: PagingRates?
    public let swap: SwapUsage?

    /// Same definition as Activity Monitor's "Memory Used".
    public var usedBytes: UInt64 { appBytes + wiredBytes + compressedBytes }
    public var usedFraction: Double {
        totalBytes == 0 ? 0 : min(1, Double(usedBytes) / Double(totalBytes))
    }
}

/// Events per second over the last interval.
public struct PagingRates: Sendable {
    public let faults: Double
    public let pageIns: Double
    public let pageOuts: Double
    public let compressions: Double
    public let decompressions: Double
    public let swapIns: Double
    public let swapOuts: Double
}

public struct SwapUsage: Sendable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
}

final class MemorySource: MetricSource {
    let name = "memory"
    let provides: [MetricID] = [.memory, .paging, .swap]

    private struct Counters {
        let time: Double
        let faults, pageIns, pageOuts, compressions, decompressions, swapIns, swapOuts: UInt64
    }

    private let host = mach_host_self()
    private var previous: Counters?

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        let pageSize = try Self.pageSize(host: host)
        let totalBytes = UInt64(try Sysctl.integer("hw.memsize"))
        let stats = try Self.vmStatistics(host: host)

        let counters = Counters(
            time: now,
            faults: stats.faults,
            pageIns: stats.pageins,
            pageOuts: stats.pageouts,
            compressions: stats.compressions,
            decompressions: stats.decompressions,
            swapIns: stats.swapins,
            swapOuts: stats.swapouts
        )
        let paging = previous.flatMap { Self.rates(from: $0, to: counters) }
        previous = counters

        let swap: SwapUsage?
        do {
            let usage = try Sysctl.value("vm.swapusage", initial: xsw_usage())
            swap = SwapUsage(totalBytes: usage.xsu_total, usedBytes: usage.xsu_used)
            snapshot.provenance[.swap] = .measured(source: "sysctl vm.swapusage")
        } catch {
            swap = nil
            snapshot.provenance[.swap] = .unavailable(reason: "\(error)")
        }

        func bytes(_ pages: UInt32) -> UInt64 { UInt64(pages) * pageSize }
        let purgeable = stats.purgeable_count
        snapshot.memory = MemorySample(
            totalBytes: totalBytes,
            appBytes: bytes(stats.internal_page_count &- min(purgeable, stats.internal_page_count)),
            wiredBytes: bytes(stats.wire_count),
            compressedBytes: bytes(stats.compressor_page_count),
            cachedFileBytes: bytes(stats.external_page_count) + bytes(purgeable),
            freeBytes: bytes(stats.free_count),
            paging: paging,
            swap: swap
        )
        snapshot.provenance[.memory] = .measured(source: "host_statistics64(HOST_VM_INFO64)")
        if paging != nil {
            snapshot.provenance[.paging] = .measured(source: "host_statistics64 counter deltas")
        }
    }

    private static func rates(from old: Counters, to new: Counters) -> PagingRates? {
        let dt = new.time - old.time
        guard dt > 0 else { return nil }
        func rate(_ a: UInt64, _ b: UInt64) -> Double { Double(b &- a) / dt }
        return PagingRates(
            faults: rate(old.faults, new.faults),
            pageIns: rate(old.pageIns, new.pageIns),
            pageOuts: rate(old.pageOuts, new.pageOuts),
            compressions: rate(old.compressions, new.compressions),
            decompressions: rate(old.decompressions, new.decompressions),
            swapIns: rate(old.swapIns, new.swapIns),
            swapOuts: rate(old.swapOuts, new.swapOuts)
        )
    }

    private static func pageSize(host: host_t) throws -> UInt64 {
        var size: vm_size_t = 0
        let result = host_page_size(host, &size)
        guard result == KERN_SUCCESS else { throw MetricError.kernel(call: "host_page_size", code: result) }
        return UInt64(size)
    }

    private static func vmStatistics(host: host_t) throws -> vm_statistics64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw MetricError.kernel(call: "host_statistics64", code: result) }
        return stats
    }
}
