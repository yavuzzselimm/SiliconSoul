import Foundation

struct AppOptions {
    /// Render headless to this PNG instead of opening a window.
    var snapshotPath: String?
    var snapshotSeconds = 30.0
    var snapshotWidth = 1600
    var snapshotHeight = 1000

    static func parse(_ arguments: [String]) -> AppOptions {
        var options = AppOptions()
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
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
                usage: cpuart [--snapshot FILE.png [--seconds S] [--size WxH]]
                  (no options)  open the window. Keys: f fullscreen, esc leave fullscreen, cmd-q quit
                  --snapshot    render headless and save a PNG
                  --seconds     how far into the timeline to render (default 30)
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
