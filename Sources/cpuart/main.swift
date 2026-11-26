import AppKit
import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import Foundation

let options = AppOptions.parse(CommandLine.arguments)

if let path = options.snapshotPath {
    // Headless: play the timeline at a fixed 60 FPS clock (trails and particles
    // need every frame), then save the last frame.
    do {
        let topology = CPUTopology.detect()
        let source = try ScriptedFrameSource(topology: topology)
        let offscreen = try OffscreenRenderer(topology: topology, width: options.snapshotWidth, height: options.snapshotHeight)
        let frames = max(1, Int(options.snapshotSeconds * 60))
        var frame = source.frame(at: 0)
        for index in 0..<frames {
            frame = source.frame(at: Double(index) / 60)
            offscreen.render(frame)
        }
        try offscreen.writePNG(to: URL(fileURLWithPath: path))
        let scene = ScriptedFrameSource.scene(at: options.snapshotSeconds)
        print("wrote \(path) — SYNTHETIC scene \"\(scene.scene.name)\" at \(options.snapshotSeconds) s, "
            + String(format: "mean brightness %.3f", offscreen.meanBrightness()))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("cpuart: snapshot failed: \(error)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
