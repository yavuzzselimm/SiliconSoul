import AppKit
import CPUArtMetrics
import CPUArtSignals
import MetalKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: AppOptions
    private var window: NSWindow?
    private var viewDelegate: ArtViewDelegate?
    private var liveSource: LiveFrameSource?

    init(options: AppOptions) {
        self.options = options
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
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        do {
            let source: FrameSource
            if options.demo {
                source = try ScriptedFrameSource(topology: CPUTopology.detect())
            } else {
                let live = try LiveFrameSource(configuration: options.collectorConfiguration)
                live.start()
                liveSource = live
                source = live
            }
            viewDelegate = try ArtViewDelegate(view: view, source: source)
        } catch {
            fatalStartup("Could not start: \(error)")
        }
        view.delegate = viewDelegate

        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = options.demo ? "CPU ART — synthetic demo" : "CPU ART"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        self.window = window
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        liveSource?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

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
