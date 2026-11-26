import CPUArtMetrics
import CPUArtSignals
import Foundation

// Runs the real pipeline (collector → signal engine at 60 Hz) and prints the
// signal frame as text, with a rough waveform preview per core.

struct Options {
    var duration: Double?
    var plain = false
    var interval = 0.1

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--duration": options.duration = number(argument, iterator.next())
            case "--interval": options.interval = number(argument, iterator.next())
            case "--plain": options.plain = true
            case "-h", "--help":
                print("""
                usage: cpuart-signals [--interval SECONDS] [--duration SECONDS] [--plain]
                  --interval  metric sampling interval (default 0.1)
                  --duration  stop after this many seconds (default: run until Ctrl-C)
                  --plain     append frames instead of redrawing the screen
                """)
                exit(0)
            default:
                fail("unknown argument \(argument)")
            }
        }
        return options
    }

    private static func number(_ flag: String, _ value: String?) -> Double {
        guard let value, let number = Double(value), number > 0 else { fail("\(flag) needs a positive number") }
        return number
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("cpuart-signals: \(message) (see --help)\n".utf8))
        exit(2)
    }
}

let levels = Array("▁▂▃▄▅▆▇█")

/// Harmonics give the shape, load the amplitude, frequency how fast it drifts.
func waveform(_ core: CoreSignal, time: Double, width: Int = 48) -> String {
    let speed = 0.5 + 2.0 * Double(core.frequency)
    return String((0..<width).map { column in
        let x = Double(column) / Double(width)
        var y = 0.0
        for (k, weight) in core.harmonics.enumerated() where weight > 0.001 {
            let n = Double(k + 1)
            y += Double(weight) * sin(2 * .pi * n * x + time * speed * n)
        }
        let level = (y * Double(core.load) + 1) / 2
        return levels[min(levels.count - 1, max(0, Int(level * Double(levels.count))))]
    })
}

func bar(_ value: Float, width: Int = 16) -> String {
    let filled = Int((Double(value) * Double(width)).rounded())
    return String(repeating: "█", count: max(0, min(width, filled))) + String(repeating: "·", count: max(0, width - filled))
}

func render(_ frame: SignalFrame) -> String {
    let f = frame
    let a = f.availability
    func flag(_ ok: Bool) -> String { ok ? "✓" : "✗" }
    var lines: [String] = []
    lines.append(String(format: "CPU ART signals — seed %016llx · t %.1f s · data age %.2f s · self %.1f%% of a core",
                        f.seed, f.time, f.dataAge, f.selfCores * 100))
    lines.append(String(format: " energy    %@ %.2f    total %.2f    coherence %.2f    spike %.2f",
                        bar(f.energy), f.energy, f.totalLoad, f.coherence, f.spike))
    lines.append(String(format: " memory %.2f (compressed %.2f) · traffic %.2f · load/core %.2f · thermal %.2f · ctx %.2f",
                        f.memoryUsed, f.memoryCompressed, f.memoryTraffic, f.loadPerCore, f.thermal, f.contextSwitches))
    lines.append(" inputs: frequency \(flag(a.frequency)) memory \(flag(a.memory)) traffic \(flag(a.memoryTraffic)) "
        + "load \(flag(a.loadAverage)) thermal \(flag(a.thermal)) ctx \(flag(a.contextSwitches)) (readable processes only)")
    lines.append("")
    lines.append(" core     load  freq   vol  cplx  down  spike  waveform preview")
    for (index, core) in f.cores.enumerated() {
        let spike = core.spike > 0.05 ? String(format: "✶%.2f", core.spike) : "     "
        lines.append(String(format: " cpu%-2d %@  %.2f  %.2f  %.2f  %.2f  %.2f  %@  ",
                            index, core.kind.rawValue, core.load, core.frequency, core.volatility,
                            core.complexity, core.poweredDown, spike)
            + waveform(core, time: f.time))
    }

    var pairs: [(i: Int, j: Int, strength: Float)] = []
    for i in 0..<f.cores.count {
        for j in (i + 1)..<f.cores.count { pairs.append((i, j, f.link(i, j))) }
    }
    let strongest = pairs.sorted { $0.strength > $1.strength }.prefix(4)
        .filter { $0.strength > 0.01 }
        .map { String(format: "cpu%d–cpu%d %.2f", $0.i, $0.j, $0.strength) }
    lines.append("")
    lines.append(" strongest links: " + (strongest.isEmpty ? "none (cores idle)" : strongest.joined(separator: " · ")))
    return lines.joined(separator: "\n")
}

let options = Options.parse(CommandLine.arguments)
let collector = Collector(configuration: .init(sampleInterval: options.interval))
let engine: SignalEngine
do {
    engine = try SignalEngine(topology: collector.topology)
} catch {
    FileHandle.standardError.write(Data("cpuart-signals: could not create the signal engine: \(error)\n".utf8))
    exit(1)
}
collector.start()

let startedAt = monotonicSeconds()
var frameCount = 0
while options.duration.map({ monotonicSeconds() - startedAt < $0 }) ?? true {
    // Advance at 60 Hz like the renderer will; print every sixth frame.
    let frame = engine.update(from: collector, now: monotonicSeconds())
    if frameCount % 6 == 0 {
        let text = render(frame)
        print(options.plain ? text + "\n" : "\u{1B}[H\u{1B}[2J" + text)
        fflush(stdout)
    }
    frameCount += 1
    Thread.sleep(forTimeInterval: 1.0 / 60)
}
collector.stop()
