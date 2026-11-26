import Foundation

/// Command-line flags. Parsed separately from the config so that flags
/// override the file: defaults → config file → flags.
public struct CommandLineOptions: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case run
        case help
        case writeConfig(path: String?)
    }

    public var action: Action = .run
    public var demo = false
    public var configPath: String?
    public var snapshotPath: String?
    public var snapshotSeconds = 30.0
    public var snapshotWidth = 1600
    public var snapshotHeight = 1000
    /// Settings changed by flags, applied on top of the config file.
    public var overrides: [@Sendable (inout ArtConfiguration) -> Void] = []

    public init() {}

    public static func == (a: CommandLineOptions, b: CommandLineOptions) -> Bool {
        a.action == b.action && a.demo == b.demo && a.configPath == b.configPath
            && a.snapshotPath == b.snapshotPath && a.snapshotSeconds == b.snapshotSeconds
            && a.snapshotWidth == b.snapshotWidth && a.snapshotHeight == b.snapshotHeight
            && a.overrides.count == b.overrides.count
    }

    public enum ParseError: Error, CustomStringConvertible, Equatable {
        case missingValue(String)
        case badValue(String, String)
        case unknown(String)

        public var description: String {
            switch self {
            case .missingValue(let flag): "\(flag) needs a value"
            case .badValue(let flag, let value): "\(flag) can't use \"\(value)\""
            case .unknown(let flag): "unknown argument \(flag)"
            }
        }
    }

    public static let usage = """
    usage: cpuart [options]
      (no options)          open the window with live measurements
                            keys: f or double-click fullscreen, esc leave fullscreen,
                                  h hide/show status line, cmd-q quit
      --demo                scripted synthetic signals instead of your CPU (labelled on screen)
      --config FILE         read settings from FILE (default: ~/Library/Application Support/CPU ART/config.json)
      --write-config [FILE] write the current settings as JSON and exit
      --interval S          seconds between metric samples (0.02–10)
      --fps N               frames per second while active (15–120)
      --fixed-fps           don't drop to 30 fps while the machine is calm
      --particles N         maximum particles (0–262144)
      --no-frequency        don't use the IOReport frequency source
      --no-process-scan     don't scan processes for threads / context switches
      --fullscreen          start in fullscreen
      --no-status           start with the status line hidden
      --keep-awake          keep the display awake while the window is open
      --snapshot FILE.png   render headless and save a PNG (live mode records in real time)
      --seconds S           how long to run before the snapshot (default 30)
      --size WxH            snapshot size in pixels (default 1600x1000)
    """

    public static func parse(_ arguments: [String]) throws -> CommandLineOptions {
        var options = CommandLineOptions()
        var index = 1
        func value(_ flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw ParseError.missingValue(flag) }
            return arguments[index]
        }
        func number(_ flag: String) throws -> Double {
            let text = try value(flag)
            guard let number = Double(text), number.isFinite else { throw ParseError.badValue(flag, text) }
            return number
        }

        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "-h", "--help": options.action = .help
            case "--demo": options.demo = true
            case "--config": options.configPath = try value(argument)
            case "--write-config":
                let next = index + 1 < arguments.count ? arguments[index + 1] : nil
                if let next, !next.hasPrefix("-") {
                    index += 1
                    options.action = .writeConfig(path: next)
                } else {
                    options.action = .writeConfig(path: nil)
                }
            case "--interval":
                let v = try number(argument)
                options.overrides.append { $0.sampleInterval = v }
            case "--fps":
                let v = try number(argument)
                options.overrides.append { $0.framesPerSecond = Int(v) }
            case "--particles":
                let v = try number(argument)
                options.overrides.append { $0.maxParticles = Int(v) }
            case "--fixed-fps": options.overrides.append { $0.adaptiveFrameRate = false }
            case "--no-frequency": options.overrides.append { $0.frequencyEnabled = false }
            case "--no-process-scan": options.overrides.append { $0.processScanEnabled = false }
            case "--fullscreen": options.overrides.append { $0.startFullscreen = true }
            case "--no-status": options.overrides.append { $0.showStatusLine = false }
            case "--keep-awake": options.overrides.append { $0.keepDisplayAwake = true }
            case "--snapshot": options.snapshotPath = try value(argument)
            case "--seconds":
                let v = try number(argument)
                guard v >= 0 else { throw ParseError.badValue(argument, String(v)) }
                options.snapshotSeconds = v
            case "--size":
                let text = try value(argument)
                let parts = text.split(separator: "x").compactMap { Int($0) }
                guard parts.count == 2, parts.allSatisfy({ (64...8192).contains($0) }) else {
                    throw ParseError.badValue(argument, text)
                }
                options.snapshotWidth = parts[0]
                options.snapshotHeight = parts[1]
            default:
                // macOS may pass -NSDocumentRevisionsDebugMode YES (Xcode) or -psn_… (Finder).
                if argument.hasPrefix("-NS") {
                    index += 1
                } else if argument.hasPrefix("-psn_") {
                    // single-token process serial number; nothing to skip
                } else {
                    throw ParseError.unknown(argument)
                }
            }
            index += 1
        }
        return options
    }

    /// Defaults, then the config file (if any), then flags. Returns warnings to show the user.
    public func resolveConfiguration() throws -> (ArtConfiguration, [String]) {
        var configuration = ArtConfiguration()
        var warnings: [String] = []
        let url = configPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? ArtConfiguration.defaultURL
        if FileManager.default.fileExists(atPath: url.path) {
            let (loaded, loadWarnings) = try ArtConfiguration.load(from: url)
            configuration = loaded
            warnings += loadWarnings
        } else if configPath != nil {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        for override in overrides { override(&configuration) }
        let (valid, clampWarnings) = configuration.validated()
        return (valid, warnings + clampWarnings)
    }
}
