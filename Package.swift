// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "CPUArt",
    platforms: [.macOS(.v15)],
    targets: [
        .target(
            name: "CPUArtMetrics",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .target(
            name: "CPUArtSignals",
            dependencies: ["CPUArtMetrics"],
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        .executableTarget(
            name: "cpuart-probe",
            dependencies: ["CPUArtMetrics"]
        ),
        .executableTarget(
            name: "cpuart-signals",
            dependencies: ["CPUArtMetrics", "CPUArtSignals"]
        ),
        .testTarget(
            name: "CPUArtMetricsTests",
            dependencies: ["CPUArtMetrics"]
        ),
        .testTarget(
            name: "CPUArtSignalsTests",
            dependencies: ["CPUArtSignals"]
        ),
    ]
)
