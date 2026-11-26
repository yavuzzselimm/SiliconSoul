import CPUArtMetrics
import Foundation

struct AppOptions {
    /// Use the scripted, synthetic source instead of real measurements.
    var demo = false
    /// Seconds between metric samples.
    var sampleInterval = 0.1
    /// Render headless to this PNG instead of opening a window.
    var snapshotPath: String?
    var snapshotSeconds = 30.0
    var snapshotWidth = 1600
    var snapshotHeight = 1000

    var collectorConfiguration: Collector.Configuration {
        Collector.Configuration(sampleInterval: sampleInterval)
    }

    static func parse(_ arguments: [String]) -> AppOptions {
        var options = AppOptions()
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--demo":
                options.demo = true
            case "--interval":
                guard let value = iterator.next().flatMap(Double.init), value >= 0.02, value <= 10 else {
                    fail("--interval needs a number between 0.02 and 10")
                }
                options.sampleInterval = value
            case "--snapshot":
                guard let path = iterator.next() else { fail("--snapshot needs a file path") }
                options.snapshotPath = path
            case "--seconds":
                guard let value = iterator.next().flatMap(Double.init), value >= 0 else { fail("--seconds needs a number") }
                options.snapshotSeconds = value
            case "--size":
                let parts = iterator.next()?.split(separator: "x").compactMap { Int($0) } ?? []
                guard parts.count == 2, parts.allSatisfy({ $0 >= 64 && $0 <= 8192 }) else { fail("--size needs WIDTHxHEIGHT") }
                options.snapshotWidth = parts[0]
                options.snapshotHeight = parts[1]
            case "-h", "--help":
                print("""
                usage: cpuart [--demo] [--interval S] [--snapshot FILE.png [--seconds S] [--size WxH]]
                  (no options)  open the window with live measurements
                                keys: f fullscreen, esc leave fullscreen, h hide status line, cmd-q quit
                  --demo        scripted synthetic signals instead of your CPU (labelled on screen)
                  --interval    seconds between metric samples (default 0.1, range 0.02–10)
                  --snapshot    render headless and save a PNG (live: records for --seconds in real time)
                  --seconds     how long to run before the snapshot (default 30)
                  --size        snapshot size in pixels (default 1600x1000)
                """)
                exit(0)
            default:
                // macOS may pass -NSDocumentRevisionsDebugMode etc. when launched from Xcode.
                if argument.hasPrefix("-NS") { _ = iterator.next(); continue }
                fail("unknown argument \(argument)")
            }
        }
        return options
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("cpuart: \(message) (see --help)\n".utf8))
        exit(2)
    }
}
