import CPUArtMetrics
import Foundation

/// The one line of text under the artwork. It states where the data comes
/// from, what is missing, and what the app itself costs.
public enum StatusLine {
    public static func make(
        frame: SignalFrame,
        snapshot: MetricSnapshot?,
        topology: CPUTopology,
        synthetic: Bool,
        fps: Int,
        sceneName: String? = nil
    ) -> String {
        var parts: [String] = []

        if synthetic {
            parts.append("SYNTHETIC DEMO — scripted signals, not your CPU" + (sceneName.map { " · scene: \($0)" } ?? ""))
        } else if frame.dataAge > 2 {
            parts.append(String(format: "LIVE · no new data for %.0f s", frame.dataAge.isFinite ? frame.dataAge : 0))
        } else if frame.dataAge.isInfinite {
            parts.append("LIVE · waiting for first samples")
        } else {
            parts.append("LIVE · \(topology.brand)")
        }

        parts.append(String(format: "load %.0f%%", frame.totalLoad * 100))
        parts.append(frame.availability.frequency ? "freq derived (IOReport)" : "freq n/a")

        if let snapshot, !synthetic {
            let thermal = snapshot.thermal.map { "thermal \($0)" } ?? "thermal n/a"
            parts.append("temp n/a · \(thermal)")
            if let processes = snapshot.processes {
                parts.append("ctx partial \(processes.readableProcessCount)/\(processes.processCount)")
            }
            if let me = snapshot.selfUsage {
                parts.append(String(format: "this app %.1f%% of a core", me.cpuCores * 100))
            }
            if !snapshot.errors.isEmpty {
                parts.append("errors: " + snapshot.errors.keys.sorted().joined(separator: ", "))
            }
        }

        parts.append("\(fps) fps")
        parts.append("h: hide · f: fullscreen")
        return parts.joined(separator: " · ")
    }
}
