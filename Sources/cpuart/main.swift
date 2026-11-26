import AppKit
import CPUArtConfig
import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import Foundation

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data("cpuart: \(message)\n".utf8))
    exit(code)
}

let options: CommandLineOptions
do {
    options = try CommandLineOptions.parse(CommandLine.arguments)
} catch {
    fail("\(error) (see --help)")
}

let configuration: ArtConfiguration
let warnings: [String]
do {
    (configuration, warnings) = try options.resolveConfiguration()
} catch {
    fail("could not read the configuration: \(error)")
}
for warning in warnings {
    FileHandle.standardError.write(Data("cpuart: warning: \(warning)\n".utf8))
}

switch options.action {
case .help:
    print(CommandLineOptions.usage)
    exit(0)
case .writeConfig(let path):
    let url = path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? ArtConfiguration.defaultURL
    do {
        try configuration.write(to: url)
        print("wrote \(url.path)")
        exit(0)
    } catch {
        fail("could not write \(url.path): \(error)", code: 1)
    }
case .run:
    break
}

if let path = options.snapshotPath {
    do {
        let topology = CPUTopology.detect()
        let offscreen = try OffscreenRenderer(topology: topology, width: options.snapshotWidth,
                                              height: options.snapshotHeight, configuration: configuration.renderer)
        let fps = Double(configuration.framesPerSecond)
        let frames = max(1, Int(options.snapshotSeconds * fps))
        let label: String

        if options.demo {
            // Scripted: play the timeline on a fixed clock, as fast as the GPU allows.
            let source = try ScriptedFrameSource(topology: topology)
            for index in 0..<frames {
                offscreen.render(source.frame(at: Double(index) / fps))
            }
            label = "SYNTHETIC scene \"\(ScriptedFrameSource.scene(at: options.snapshotSeconds).scene.name)\""
        } else {
            // Live: measurements arrive in real time, so the snapshot takes real time too.
            let source = try LiveFrameSource(configuration: configuration.collector)
            source.start()
            let start = monotonicSeconds()
            var frame = source.frame(at: start)
            for index in 0..<frames {
                let wait = start + Double(index) / fps - monotonicSeconds()
                if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                frame = source.frame(at: monotonicSeconds())
                offscreen.render(frame)
            }
            source.stop()
            label = String(format: "LIVE, total load %.0f%%, energy %.2f", frame.totalLoad * 100, frame.energy)
        }

        try offscreen.writePNG(to: URL(fileURLWithPath: path))
        print("wrote \(path) — \(label) after \(options.snapshotSeconds) s, "
            + String(format: "mean brightness %.3f", offscreen.meanBrightness()))
        exit(0)
    } catch {
        fail("snapshot failed: \(error)", code: 1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate(demo: options.demo, configuration: configuration, warnings: warnings)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
