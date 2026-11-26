import Foundation

/// The only thermal signal macOS exposes through a supported API.
/// It is a coarse pressure level, not a temperature.
public enum ThermalLevel: Int, Sendable, CustomStringConvertible {
    case nominal, fair, serious, critical

    /// 0 for nominal … 1 for critical.
    public var normalized: Double { Double(rawValue) / 3 }

    public var description: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        }
    }
}

final class ThermalSource: MetricSource {
    let name = "thermal"
    let provides: [MetricID] = [.thermalState]

    func sample(into snapshot: inout MetricSnapshot, now: Double) throws {
        snapshot.thermal = switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: nil
        }
        if snapshot.thermal != nil {
            snapshot.provenance[.thermalState] = .measured(source: "ProcessInfo.thermalState")
        }
    }
}
