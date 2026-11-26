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
        .target(
            name: "CPUArtRender",
            dependencies: ["CPUArtMetrics", "CPUArtSignals"],
            linkerSettings: [.linkedFramework("Metal")]
        ),
        .target(
            name: "CPUArtConfig",
            dependencies: ["CPUArtMetrics", "CPUArtRender"]
        ),
        .executableTarget(
            name: "cpuart",
            dependencies: ["CPUArtMetrics", "CPUArtSignals", "CPUArtRender", "CPUArtConfig"],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("MetalKit")]
        ),
        .executableTarget(
            name: "cpuart-probe",
            dependencies: ["CPUArtMetrics"]
        ),
        .executableTarget(
            name: "cpuart-bench",
            dependencies: ["CPUArtMetrics", "CPUArtSignals", "CPUArtRender"]
        ),
        .executableTarget(
            name: "cpuart-signals",
            dependencies: ["CPUArtMetrics", "CPUArtSignals"]
        ),
        .target(
            name: "CPUArtTestSupport",
            path: "Tests/CPUArtTestSupport"
        ),
        .testTarget(
            name: "CPUArtMetricsTests",
            dependencies: ["CPUArtMetrics", "CPUArtTestSupport"]
        ),
        .testTarget(
            name: "CPUArtSignalsTests",
            dependencies: ["CPUArtSignals"]
        ),
        .testTarget(
            name: "CPUArtRenderTests",
            dependencies: ["CPUArtRender", "CPUArtSignals", "CPUArtMetrics", "CPUArtTestSupport"]
        ),
        .testTarget(
            name: "CPUArtConfigTests",
            dependencies: ["CPUArtConfig"]
        ),
    ]
)
