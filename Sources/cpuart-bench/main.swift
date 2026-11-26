import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import Foundation

// Measures what each part of CPU ART costs in CPU time, so overhead claims
// are numbers rather than guesses. Results are "% of one core".

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

func percent(_ cpu: Double, over wall: Double) -> String {
    String(format: "%5.2f%% of a core", cpu / wall * 100)
}

let seconds = CommandLine.arguments.firstIndex(of: "--seconds")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? Double(CommandLine.arguments[$0 + 1]) : nil } ?? 6
let only = CommandLine.arguments.firstIndex(of: "--only")
    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }

func section(_ name: String) -> Bool { only == nil || only == name }

if section("collector") {
    print("collector (each variant runs \(Int(seconds)) s)")
    let variants: [(String, Collector.Configuration)] = [
        ("default: 0.1 s, freq 0.25 s, procs 1 s", .init()),
        ("no frequency", .init(frequencyEnabled: false)),
        ("no process scan", .init(processScanEnabled: false)),
        ("neither", .init(frequencyEnabled: false, processScanEnabled: false)),
        ("freq 0.5 s, procs 2 s", .init(processSampleInterval: 2, frequencySampleInterval: 0.5)),
        ("interval 0.2 s", .init(sampleInterval: 0.2)),
    ]
    for (name, configuration) in variants {
        let collector = Collector(configuration: configuration)
        collector.start()
        Thread.sleep(forTimeInterval: 0.5)  // skip startup (IOReport subscription etc.)
        let cpu0 = cpuSeconds(), wall0 = monotonicSeconds()
        Thread.sleep(forTimeInterval: seconds)
        let cpu = cpuSeconds() - cpu0, wall = monotonicSeconds() - wall0
        collector.stop()
        print("  \(name.padding(toLength: 40, withPad: " ", startingAt: 0)) \(percent(cpu, over: wall))")
    }
}

if section("engine") {
    let source = try ScriptedFrameSource(topology: CPUTopology.detect())
    let frames = 3_600
    let cpu0 = cpuSeconds()
    for index in 0..<frames { _ = source.frame(at: Double(index) / 60) }
    let perFrame = (cpuSeconds() - cpu0) / Double(frames)
    print(String(format: "signal engine: %.3f ms per frame → %@ at 60 fps", perFrame * 1000, percent(perFrame * 60, over: 1)))
}

if section("render") {
    let topology = CPUTopology.detect()
    let source = try ScriptedFrameSource(topology: topology)
    let offscreen = try OffscreenRenderer(topology: topology, width: 2400, height: 1500)
    for index in 0..<30 { offscreen.render(source.frame(at: Double(index) / 60)) }  // warm up
    let frames = 600
    var frameList: [SignalFrame] = []
    for index in 30..<(30 + frames) { frameList.append(source.frame(at: Double(index) / 60)) }
    let cpu0 = cpuSeconds(), wall0 = monotonicSeconds()
    for frame in frameList { offscreen.render(frame) }
    let cpu = cpuSeconds() - cpu0, wall = monotonicSeconds() - wall0
    print(String(format: "renderer encode (2400×1500): %.3f ms CPU per frame → %@ at 60 fps; GPU-bound wall %.2f ms per frame",
                 cpu / Double(frames) * 1000, percent(cpu / Double(frames) * 60, over: 1), wall / Double(frames) * 1000))
}
