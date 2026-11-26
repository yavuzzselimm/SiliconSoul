import Darwin

/// Seconds on a monotonic clock that does not jump when the wall clock changes.
public func monotonicSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
}

enum Sysctl {
    static func integer(_ name: String) throws -> Int64 {
        var buffer = [UInt8](repeating: 0, count: 8)
        var size = buffer.count
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            throw MetricError.sysctl(name: name, errno: errno)
        }
        // Some keys are 32-bit, some 64-bit; the kernel tells us which via `size`.
        switch size {
        case 4: return Int64(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        case 8: return buffer.withUnsafeBytes { $0.load(as: Int64.self) }
        default: throw MetricError.sysctl(name: name, errno: EINVAL)
        }
    }

    static func string(_ name: String) throws -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else {
            throw MetricError.sysctl(name: name, errno: errno)
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            throw MetricError.sysctl(name: name, errno: errno)
        }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func value<T: BitwiseCopyable>(_ name: String, initial: T) throws -> T {
        var value = initial
        var size = MemoryLayout<T>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else {
            throw MetricError.sysctl(name: name, errno: errno)
        }
        return value
    }
}
