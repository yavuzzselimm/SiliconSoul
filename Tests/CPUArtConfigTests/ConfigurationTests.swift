import Foundation
import Testing
@testable import CPUArtConfig

private func temporaryFile(_ contents: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cpuart-config-\(UUID().uuidString).json")
    try Data(contents.utf8).write(to: url)
    return url
}

struct ArtConfigurationTests {
    @Test func partialFileKeepsDefaultsForMissingKeys() throws {
        let url = try temporaryFile(#"{ "framesPerSecond": 30, "showStatusLine": false }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let (config, warnings) = try ArtConfiguration.load(from: url)
        #expect(config.framesPerSecond == 30)
        #expect(config.showStatusLine == false)
        #expect(config.sampleInterval == ArtConfiguration().sampleInterval)
        #expect(warnings.isEmpty)
    }

    @Test func unknownKeysAreReportedNotFatal() throws {
        let url = try temporaryFile(#"{ "framesPerSecnd": 30 }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let (config, warnings) = try ArtConfiguration.load(from: url)
        #expect(config == ArtConfiguration())
        #expect(warnings.count == 1)
        #expect(warnings[0].contains("framesPerSecnd"))
    }

    @Test func wrongTypeIsAnError() throws {
        let url = try temporaryFile(#"{ "framesPerSecond": "fast" }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: DecodingError.self) { try ArtConfiguration.load(from: url) }
    }

    @Test func outOfRangeValuesAreClampedWithWarnings() {
        var config = ArtConfiguration()
        config.sampleInterval = 0.001
        config.framesPerSecond = 500
        config.maxParticles = -5
        let (valid, warnings) = config.validated()
        #expect(valid.sampleInterval == 0.02)
        #expect(valid.framesPerSecond == 120)
        #expect(valid.maxParticles == 0)
        #expect(warnings.count == 3)
    }

    @Test func dependentIntervalsStayConsistent() {
        var config = ArtConfiguration()
        config.sampleInterval = 2
        config.frequencySampleInterval = 0.5
        let (valid, warnings) = config.validated()
        #expect(valid.frequencySampleInterval == 2, "frequency can't be sampled faster than the main loop")
        #expect(warnings.contains { $0.contains("frequencySampleInterval") })
    }

    @Test func writtenFileReadsBackIdentically() throws {
        var config = ArtConfiguration()
        config.exposure = 2.0
        config.keepDisplayAwake = true
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cpuart-\(UUID().uuidString)/config.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try config.write(to: url)
        let (loaded, warnings) = try ArtConfiguration.load(from: url)
        #expect(loaded == config)
        #expect(warnings.isEmpty)
    }

    @Test func mapsOntoCollectorAndRenderer() {
        var config = ArtConfiguration()
        config.frequencyEnabled = false
        config.maxParticles = 1000
        #expect(config.collector.frequencyEnabled == false)
        #expect(config.renderer.maxParticles == 1000)
    }
}

struct CommandLineTests {
    @Test func flagsParse() throws {
        let options = try CommandLineOptions.parse(["cpuart", "--demo", "--fps", "30", "--snapshot", "a.png", "--size", "800x600"])
        #expect(options.demo)
        #expect(options.snapshotPath == "a.png")
        #expect(options.snapshotWidth == 800 && options.snapshotHeight == 600)
        #expect(options.overrides.count == 1)
    }

    @Test func badInputIsRejected() {
        #expect(throws: CommandLineOptions.ParseError.unknown("--fsp")) { try CommandLineOptions.parse(["cpuart", "--fsp"]) }
        #expect(throws: CommandLineOptions.ParseError.missingValue("--fps")) { try CommandLineOptions.parse(["cpuart", "--fps"]) }
        #expect(throws: CommandLineOptions.ParseError.badValue("--size", "big")) { try CommandLineOptions.parse(["cpuart", "--size", "big"]) }
    }

    @Test func writeConfigTakesAnOptionalPath() throws {
        #expect(try CommandLineOptions.parse(["cpuart", "--write-config"]).action == .writeConfig(path: nil))
        #expect(try CommandLineOptions.parse(["cpuart", "--write-config", "x.json"]).action == .writeConfig(path: "x.json"))
    }

    @Test func flagsOverrideTheFile() throws {
        let url = try temporaryFile(#"{ "framesPerSecond": 30, "maxParticles": 100 }"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let options = try CommandLineOptions.parse(["cpuart", "--config", url.path, "--fps", "90"])
        let (config, _) = try options.resolveConfiguration()
        #expect(config.framesPerSecond == 90, "flag wins")
        #expect(config.maxParticles == 100, "file still applies where no flag was given")
    }

    @Test func missingExplicitConfigFileIsAnError() throws {
        let options = try CommandLineOptions.parse(["cpuart", "--config", "/nonexistent/cpuart.json"])
        #expect(throws: (any Error).self) { try options.resolveConfiguration() }
    }
}

struct LaunchArgumentTests {
    @Test func finderAndXcodeArgumentsAreIgnored() throws {
        let options = try CommandLineOptions.parse(["cpuart", "-psn_0_12345", "-NSDocumentRevisionsDebugMode", "YES"])
        #expect(options.action == .run)
        #expect(options.overrides.isEmpty)
    }
}
