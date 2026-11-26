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
        .executableTarget(
            name: "cpuart-probe",
            dependencies: ["CPUArtMetrics"]
        ),
        .testTarget(
            name: "CPUArtMetricsTests",
            dependencies: ["CPUArtMetrics"]
        ),
    ]
)
