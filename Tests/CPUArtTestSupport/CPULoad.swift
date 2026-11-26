import Dispatch
import Foundation
import Synchronization

// Tests from every target run in one process, in parallel. Tests that create
// CPU load, or measure a quiet baseline, must not overlap, so they all take
// this process-wide lock. It is recursive so a baseline section may contain
// a load section.
private let cpuLock = NSRecursiveLock()

/// Runs `body` while no other test is creating or measuring CPU load.
public func withExclusiveCPU<T>(_ body: () throws -> T) rethrows -> T {
    cpuLock.lock()
    defer { cpuLock.unlock() }
    return try body()
}

private final class StopFlag: Sendable {
    let value = Atomic<Bool>(false)
}

/// Runs `body` while `count` threads spin at the given QoS, then stops and joins them.
/// Background QoS keeps the threads on efficiency cores on Apple Silicon.
public func withBusyThreads<T>(count: Int, qos: QualityOfService, _ body: () throws -> T) rethrows -> T {
    try withExclusiveCPU {
        let flag = StopFlag()
        let group = DispatchGroup()
        for _ in 0..<count {
            group.enter()
            let thread = Thread {
                var x: UInt64 = 0
                while !flag.value.load(ordering: .relaxed) { x &+= 1 }
                _ = x
                group.leave()
            }
            thread.qualityOfService = qos
            thread.start()
        }
        defer {
            flag.value.store(true, ordering: .relaxed)
            group.wait()
        }
        return try body()
    }
}
