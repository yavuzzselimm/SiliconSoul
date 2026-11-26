import AppKit
import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import Foundation

let options = AppOptions.parse(CommandLine.arguments)

if let path = options.snapshotPath {
    do {
        let topology = CPUTopology.detect()
        let offscreen = try OffscreenRenderer(topology: topology, width: options.snapshotWidth, height: options.snapshotHeight)
        let frames = max(1, Int(options.snapshotSeconds * 60))
        let label: String

        if options.demo {
            // Scripted: play the timeline on a fixed 60 FPS clock, as fast as the GPU allows.
            let source = try ScriptedFrameSource(topology: topology)
            for index in 0..<frames {
                offscreen.render(source.frame(at: Double(index) / 60))
            }
            label = "SYNTHETIC scene \"\(ScriptedFrameSource.scene(at: options.snapshotSeconds).scene.name)\""
        } else {
            // Live: measurements arrive in real time, so the snapshot takes real time too.
            let source = try LiveFrameSource(configuration: options.collectorConfiguration)
            source.start()
            let start = monotonicSeconds()
            var frame = source.frame(at: start)
            for index in 0..<frames {
                let due = start + Double(index) / 60
                let wait = due - monotonicSeconds()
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
        FileHandle.standardError.write(Data("cpuart: snapshot failed: \(error)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate(options: options)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
