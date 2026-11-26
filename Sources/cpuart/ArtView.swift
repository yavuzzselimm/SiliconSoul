import AppKit
import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import MetalKit

/// The Metal view plus its keyboard shortcuts.
final class ArtView: MTKView {
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "f":
            window?.toggleFullScreen(nil)
        case "\u{1b}":
            if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        default:
            super.keyDown(with: event)
        }
    }
}

/// Drives one frame per display refresh: frame source → renderer → screen.
@MainActor
final class ArtViewDelegate: NSObject, MTKViewDelegate {
    private let renderer: Renderer
    private let queue: MTLCommandQueue
    private let source: ScriptedFrameSource
    private let label: NSTextField
    private var frameTimes: [Double] = []
    private var lastLabelUpdate = 0.0

    init(view: ArtView, topology: CPUTopology) throws {
        guard let device = view.device, let queue = device.makeCommandQueue() else { throw RendererError.noDevice }
        self.queue = queue
        renderer = try Renderer(device: device, outputPixelFormat: view.colorPixelFormat, topology: topology)
        source = try ScriptedFrameSource(topology: topology)

        label = NSTextField(labelWithString: "")
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = NSColor(white: 1, alpha: 0.45)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = monotonicSeconds()
        let frame = source.frame(at: now)
        guard let drawable = view.currentDrawable, let commandBuffer = queue.makeCommandBuffer() else { return }
        renderer.encode(frame: frame, target: drawable.texture, commandBuffer: commandBuffer)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        updateLabel(now: now)
    }

    private func updateLabel(now: Double) {
        frameTimes.append(now)
        frameTimes.removeAll { now - $0 > 1 }
        guard now - lastLabelUpdate > 0.5 else { return }
        lastLabelUpdate = now
        let scene = ScriptedFrameSource.scene(at: source.elapsed(at: now))
        label.stringValue = "SYNTHETIC DEMO — scripted signals, not your CPU · "
            + "scene \(scene.index + 1)/\(ScriptedFrameSource.scenes.count): \(scene.scene.name) · "
            + "\(frameTimes.count) fps · f: fullscreen"
    }
}
