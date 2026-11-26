import CPUArtMetrics
import Foundation

// Prints live metrics as plain numbers so they can be checked against
// Activity Monitor / powermetrics. This is a verification tool, not the art.

struct Options {
    var interval = 1.0
    var duration: Double?
    var plain = false

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--interval":
                options.interval = number(after: argument, iterator.next())
            case "--duration":
                options.duration = number(after: argument, iterator.next())
            case "--plain":
                options.plain = true
            case "-h", "--help":
                print("""
                usage: cpuart-probe [--interval SECONDS] [--duration SECONDS] [--plain]
                  --interval  seconds between samples (default 1.0, range 0.02–10)
                  --duration  stop after this many seconds (default: run until Ctrl-C)
                  --plain     append each frame instead of redrawing the screen
                """)
                exit(0)
            default:
                fail("unknown argument \(argument)")
            }
        }
        return options
    }

    private static func number(after flag: String, _ value: String?) -> Double {
        guard let value, let number = Double(value), number > 0 else {
            fail("\(flag) needs a positive number")
        }
        return number
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("cpuart-probe: \(message) (see --help)\n".utf8))
        exit(2)
    }
}

func gib(_ bytes: UInt64) -> String { String(format: "%.2f GiB", Double(bytes) / 1_073_741_824) }
func mib(_ bytes: UInt64) -> String { String(format: "%.1f MiB", Double(bytes) / 1_048_576) }
func pct(_ fraction: Double) -> String { String(format: "%5.1f", fraction * 100) }
func mhz(_ value: Double?) -> String { value.map { String(format: "%6.0f", $0) } ?? "     —" }
func rate(_ value: Double?) -> String {
    guard let value else { return "—" }
    return value >= 10_000 ? String(format: "%.1fk", value / 1000) : String(format: "%.0f", value)
}
func bar(_ fraction: Double, width: Int = 24) -> String {
    let filled = Int((fraction * Double(width)).rounded())
    return String(repeating: "█", count: max(0, min(width, filled))) + String(repeating: "·", count: max(0, width - filled))
}

func render(_ snapshot: MetricSnapshot, topology: CPUTopology, options: Options) -> String {
    var lines: [String] = []
    lines.append("CPU ART probe — \(topology.brand) · \(topology.cores.count) logical CPUs "
        + "(\(topology.efficiencyCount) E + \(topology.performanceCount) P) · "
        + String(format: "interval %.2f s", options.interval) + " · sample #\(snapshot.sequence)")
    lines.append("")

    if let cpu = snapshot.cpu {
        let freq = snapshot.frequency
        lines.append(" core   type  cl   user   sys  nice   busy  │ active  down    MHz")
        for (core, load) in zip(topology.cores, cpu.cores) {
            var line = String(format: " cpu%-2d   %@   %2d  ", core.logicalID, core.kind.rawValue, core.clusterID)
                + "\(pct(load.user)) \(pct(load.system)) \(pct(load.nice))  \(pct(load.busy))  │"
            if let f = freq?.cores[core.logicalID] {
                line += " \(pct(f.activeFraction)) \(pct(f.poweredDownFraction)) \(mhz(f.activeMHz))"
            } else {
                line += "      —     —      —"
            }
            lines.append(line + "  \(bar(load.busy))")
        }
        lines.append(" total             \(pct(cpu.total.user)) \(pct(cpu.total.system)) \(pct(cpu.total.nice))  \(pct(cpu.total.busy))  │                       \(bar(cpu.total.busy))")
        for cluster in topology.clusterIDs {
            let members = topology.cores.filter { $0.clusterID == cluster }
            let busy = members.map { cpu.cores[$0.logicalID].busy }.reduce(0, +) / Double(members.count)
            let kind = members.first?.kind.rawValue ?? "?"
            var line = " cluster \(cluster) (\(kind)) avg                \(pct(busy))  │"
            if let c = freq?.clusters.first(where: { $0.clusterID == cluster }) {
                line += String(format: "  %@ MHz  (range %.0f–%.0f)", mhz(c.activeMHz), c.minMHz, c.maxMHz)
            }
            lines.append(line)
        }
    } else {
        lines.append(" CPU load: warming up (needs two samples)")
    }
    lines.append("")

    if let load = snapshot.loadAverage {
        lines.append(String(format: " load average   %.2f  %.2f  %.2f", load.one, load.five, load.fifteen))
    }
    if let memory = snapshot.memory {
        lines.append(" memory         \(gib(memory.usedBytes)) / \(gib(memory.totalBytes)) used (\(pct(memory.usedFraction).trimmingCharacters(in: .whitespaces))%)")
        lines.append("                app \(gib(memory.appBytes)) · wired \(gib(memory.wiredBytes)) · compressed \(gib(memory.compressedBytes)) · cached \(gib(memory.cachedFileBytes)) · free \(gib(memory.freeBytes))")
        if let p = memory.paging {
            lines.append(" paging /s      faults \(rate(p.faults)) · page-in \(rate(p.pageIns)) · page-out \(rate(p.pageOuts)) · compress \(rate(p.compressions)) · decompress \(rate(p.decompressions)) · swap-in \(rate(p.swapIns)) · swap-out \(rate(p.swapOuts))")
        }
        if let swap = memory.swap {
            lines.append(" swap           \(gib(swap.usedBytes)) / \(gib(swap.totalBytes))")
        }
    }
    if let thermal = snapshot.thermal {
        lines.append(" thermal        \(thermal)")
    }
    if let p = snapshot.processes {
        lines.append(" processes      \(p.processCount) total · \(p.readableProcessCount) readable · threads \(p.threadCount) · ctx switches/s \(rate(p.contextSwitchesPerSecond)) · syscalls/s \(rate(p.syscallsPerSecond))  (readable only)")
    }
    if let me = snapshot.selfUsage {
        lines.append(" this probe     \(pct(me.cpuCores).trimmingCharacters(in: .whitespaces))% of one core · RSS \(mib(me.residentBytes))")
    }

    lines.append("")
    lines.append(" provenance")
    for id in MetricID.allCases {
        if let provenance = snapshot.provenance[id] {
            lines.append("   \(id.rawValue.padding(toLength: 22, withPad: " ", startingAt: 0)) \(provenance)")
        }
    }
    for (source, error) in snapshot.errors.sorted(by: { $0.key < $1.key }) {
        lines.append(" ERROR \(source): \(error)")
    }
    return lines.joined(separator: "\n")
}

let options = Options.parse(CommandLine.arguments)
let collector = Collector(configuration: .init(sampleInterval: options.interval))
collector.start()

let startedAt = monotonicSeconds()
var lastPrinted: UInt64 = 0
while options.duration.map({ monotonicSeconds() - startedAt < $0 }) ?? true {
    if let snapshot = collector.latest(), snapshot.sequence != lastPrinted {
        lastPrinted = snapshot.sequence
        let frame = render(snapshot, topology: collector.topology, options: options)
        print(options.plain ? frame + "\n" : "\u{1B}[H\u{1B}[2J" + frame)
        fflush(stdout)
    }
    Thread.sleep(forTimeInterval: min(0.05, options.interval / 4))
}
collector.stop()
