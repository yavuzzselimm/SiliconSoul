/// One kind of measurement. Sources keep state between samples (previous
/// counters) and are only ever called from the collector's sampling thread.
protocol MetricSource: AnyObject {
    var name: String { get }
    var provides: [MetricID] { get }
    func sample(into snapshot: inout MetricSnapshot, now: Double) throws
}
