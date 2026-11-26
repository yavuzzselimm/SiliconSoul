/// Chooses the frame rate: full speed while something is happening, a lower
/// rate while the machine is calm. Speeds up at once; slows down only after a
/// few calm seconds so it doesn't flip back and forth.
public struct FrameRatePolicy: Sendable, Equatable {
    public let active: Int
    public let calm: Int
    public var calmDelay = 3.0
    public private(set) var current: Int
    private var calmSince: Double?

    public init(active: Int, calm: Int) {
        self.active = active
        self.calm = min(calm, active)
        current = active
    }

    /// Spikes are left out on purpose: on a real idle Mac some core bursts
    /// almost every second, and those brief flashes look fine at the calm rate.
    public static func isCalm(_ frame: SignalFrame) -> Bool {
        frame.energy < 0.12 && frame.totalLoad < 0.15
    }

    public mutating func update(frame: SignalFrame, now: Double) -> Int {
        guard Self.isCalm(frame) else {
            calmSince = nil
            current = active
            return current
        }
        let since = calmSince ?? now
        calmSince = since
        if now - since >= calmDelay { current = calm }
        return current
    }
}
