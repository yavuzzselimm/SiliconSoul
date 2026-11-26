import AppKit
import CPUArtConfig
import CPUArtMetrics
import CPUArtSignals
import IOKit.pwr_mgt
import MetalKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let demo: Bool
    private let configuration: ArtConfiguration
    private let warnings: [String]
    private var window: NSWindow?
    private var view: ArtView?
    private var viewDelegate: ArtViewDelegate?
    private var liveSource: LiveFrameSource?
    private var displayAssertion: IOPMAssertionID?

    init(demo: Bool, configuration: ArtConfiguration, warnings: [String]) {
        self.demo = demo
        self.configuration = configuration
        self.warnings = warnings
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()

        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalStartup("This Mac has no Metal device.")
        }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = screen.insetBy(dx: screen.width * 0.1, dy: screen.height * 0.1)

        let view = ArtView(frame: NSRect(origin: .zero, size: frame.size), device: device)
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.preferredFramesPerSecond = configuration.framesPerSecond
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        self.view = view

        do {
            let source: FrameSource
            if demo {
                source = try ScriptedFrameSource(topology: CPUTopology.detect())
            } else {
                let live = try LiveFrameSource(configuration: configuration.collector)
                live.start()
                liveSource = live
                source = live
            }
            viewDelegate = try ArtViewDelegate(
                view: view, source: source, renderer: configuration.renderer,
                frameRate: FrameRatePolicy(
                    active: configuration.framesPerSecond,
                    calm: configuration.adaptiveFrameRate ? configuration.calmFramesPerSecond : configuration.framesPerSecond
                ),
                showStatus: configuration.showStatusLine,
                startupNotice: warnings.isEmpty ? nil : "config: \(warnings.count) warning(s), see terminal"
            )
        } catch {
            fatalStartup("Could not start: \(error)")
        }
        view.delegate = viewDelegate

        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = demo ? "CPU ART — synthetic demo" : "CPU ART"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = view
        window.acceptsMouseMovedEvents = true
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        self.window = window

        // Nothing to look at → nothing to draw. Measurements keep running so
        // the picture is current when the window comes back.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                self.view?.isPaused = !window.occlusionState.contains(.visible)
            }
        }

        if configuration.keepDisplayAwake { keepDisplayAwake() }
        NSApp.activate()
        if configuration.startFullscreen { window.toggleFullScreen(nil) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        liveSource?.stop()
        if let displayAssertion { IOPMAssertionRelease(displayAssertion) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func keepDisplayAwake() {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "CPU ART is on display" as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            displayAssertion = id
        } else {
            FileHandle.standardError.write(Data("cpuart: warning: could not keep the display awake (\(result))\n".utf8))
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit CPU ART", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        return menu
    }

    private func fatalStartup(_ message: String) -> Never {
        let alert = NSAlert()
        alert.messageText = "CPU ART can't start"
        alert.informativeText = message
        alert.runModal()
        exit(1)
    }
}
