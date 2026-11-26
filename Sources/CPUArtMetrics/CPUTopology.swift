import Foundation
import IOKit

/// Which logical CPU is an efficiency or a performance core, and which cluster it sits in.
public struct CPUTopology: Sendable {
    public enum CoreKind: String, Sendable {
        case efficiency = "E"
        case performance = "P"
        case unknown = "?"
    }

    public struct Core: Sendable, Equatable {
        public let logicalID: Int
        public let kind: CoreKind
        public let clusterID: Int

        public init(logicalID: Int, kind: CoreKind, clusterID: Int) {
            self.logicalID = logicalID
            self.kind = kind
            self.clusterID = clusterID
        }
    }

    public let brand: String
    /// Indexed by logical CPU id, the same order host_processor_info reports.
    public let cores: [Core]
    public let provenance: Provenance

    public init(brand: String, cores: [Core], provenance: Provenance) {
        self.brand = brand
        self.cores = cores
        self.provenance = provenance
    }

    public var efficiencyCount: Int { cores.filter { $0.kind == .efficiency }.count }
    public var performanceCount: Int { cores.filter { $0.kind == .performance }.count }
    public var clusterIDs: [Int] { Array(Set(cores.map(\.clusterID))).sorted() }

    public static func detect() -> CPUTopology {
        let brand = (try? Sysctl.string("machdep.cpu.brand_string")) ?? "unknown CPU"
        let logicalCount = Int((try? Sysctl.integer("hw.ncpu")) ?? 0)

        if let cores = readDeviceTree(), cores.count == logicalCount {
            return CPUTopology(
                brand: brand,
                cores: cores,
                provenance: .measured(source: "IORegistry IODeviceTree:/cpus (cluster-type, logical-cpu-id)")
            )
        }
        let unknown = (0..<logicalCount).map { Core(logicalID: $0, kind: .unknown, clusterID: 0) }
        return CPUTopology(
            brand: brand,
            cores: unknown,
            provenance: .unavailable(reason: "device tree did not describe \(logicalCount) CPUs; core types unknown")
        )
    }

    static func readDeviceTree() -> [Core]? {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return nil }
        defer { IOObjectRelease(cpus) }

        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var cores: [Core] = []
        var child = IOIteratorNext(iterator)
        while child != 0 {
            if let id = integerProperty(child, "logical-cpu-id") {
                let kind: CoreKind = switch stringProperty(child, "cluster-type") {
                case "E": .efficiency
                case "P": .performance
                default: .unknown
                }
                let cluster = integerProperty(child, "logical-cluster-id") ?? 0
                cores.append(Core(logicalID: id, kind: kind, clusterID: cluster))
            }
            IOObjectRelease(child)
            child = IOIteratorNext(iterator)
        }

        cores.sort { $0.logicalID < $1.logicalID }
        // Ids must be exactly 0..<n, otherwise they can't line up with the per-CPU load array.
        guard !cores.isEmpty, cores.map(\.logicalID) == Array(0..<cores.count) else { return nil }
        return cores
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func integerProperty(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        switch property(entry, key) {
        case let number as NSNumber:
            return number.intValue
        case let data as Data where data.count >= 4:
            return Int(data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        default:
            return nil
        }
    }

    private static func stringProperty(_ entry: io_registry_entry_t, _ key: String) -> String? {
        switch property(entry, key) {
        case let data as Data: String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        case let string as String: string
        default: nil
        }
    }
}
