import AppKit
import CPUArtMetrics
import CPUArtRender
import CPUArtSignals
import MetalKit

/// The Metal view plus keyboard, double-click and mouse-idle tracking.
final class ArtView: MTKView {
    var onToggleStatus: (() -> Void)?
    private(set) var lastMouseMove = monotonicSeconds()

    var isFullScreen: Bool { window?.styleMask.contains(.fullScreen) == true }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        lastMouseMove = monotonicSeconds()
        super.mouseMoved(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        lastMouseMove = monotonicSeconds()
        if event.clickCount == 2 { window?.toggleFullScreen(nil) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "f":
            window?.toggleFullScreen(nil)
        case "h":
            lastMouseMove = monotonicSeconds()
            onToggleStatus?()
        case "\u{1b}":
            if isFullScreen { window?.toggleFullScreen(nil) }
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
    private let source: FrameSource
    private let label: NSTextField
    private let startupNotice: String?
    private let startedAt = monotonicSeconds()
    private var frameRate: FrameRatePolicy
    private var statusWanted: Bool
    private var cursorHidden = false
    private var frameTimes: [Double] = []
    private var lastLabelUpdate = 0.0

    init(view: ArtView, source: FrameSource, renderer configuration: Renderer.Configuration,
         frameRate: FrameRatePolicy, showStatus: Bool, startupNotice: String?) throws {
        self.frameRate = frameRate
        guard let device = view.device, let queue = device.makeCommandQueue() else { throw RendererError.noDevice }
        self.queue = queue
        self.source = source
        self.statusWanted = showStatus
        self.startupNotice = startupNotice
        renderer = try Renderer(device: device, outputPixelFormat: view.colorPixelFormat,
                                topology: source.topology, configuration: configuration)

        label = NSTextField(labelWithString: "")
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = NSColor(white: 1, alpha: 0.45)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -14),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        super.init()
        view.onToggleStatus = { [weak self] in self?.statusWanted.toggle() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = monotonicSeconds()
        let frame = source.frame(at: now)
        guard let drawable = view.currentDrawable, let commandBuffer = queue.makeCommandBuffer() else { return }
        renderer.encode(frame: frame, target: drawable.texture, commandBuffer: commandBuffer)
        commandBuffer.present(drawable)
        commandBuffer.commit()

        frameTimes.append(now)
        frameTimes.removeAll { now - $0 > 1 }
        let fps = frameRate.update(frame: frame, now: now)
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
        if let view = view as? ArtView { updateChrome(view, frame: frame, now: now) }
    }

    /// In fullscreen the artwork stands alone: cursor and status line fade
    /// away when the mouse is still, and return when it moves.
    private func updateChrome(_ view: ArtView, frame: SignalFrame, now: Double) {
        let idle = now - view.lastMouseMove
        var showLabel = statusWanted
        if view.isFullScreen {
            if idle > 2, !cursorHidden {
                NSCursor.setHiddenUntilMouseMoves(true)
                cursorHidden = true
            } else if idle <= 2 {
                cursorHidden = false
            }
            showLabel = statusWanted && idle < 3
        }
        let alpha: CGFloat = showLabel ? 1 : 0
        if label.alphaValue != alpha {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.6; label.animator().alphaValue = alpha }
        }
        guard showLabel, now - lastLabelUpdate > 0.5 else { return }
        lastLabelUpdate = now

        var sceneName: String?
        if let scripted = source as? ScriptedFrameSource {
            sceneName = ScriptedFrameSource.scene(at: scripted.elapsed(at: now)).scene.name
        }
        var text = StatusLine.make(
            frame: frame,
            snapshot: (source as? LiveFrameSource)?.latestSnapshot(),
            topology: source.topology,
            synthetic: source.isSynthetic,
            fps: frameTimes.count,
            sceneName: sceneName
        )
        if let startupNotice, now - startedAt < 10 { text = startupNotice + " · " + text }
        label.stringValue = text
    }
}
