/// Fixed-size history: once full, each append drops the oldest element.
public struct RingBuffer<Element>: Sequence {
    public let capacity: Int
    public private(set) var count = 0
    private var storage: [Element?]
    private var nextIndex = 0

    public init(capacity: Int) {
        precondition(capacity > 0, "RingBuffer capacity must be positive")
        self.capacity = capacity
        storage = Array(repeating: nil, count: capacity)
    }

    public mutating func append(_ element: Element) {
        storage[nextIndex] = element
        nextIndex = (nextIndex + 1) % capacity
        count = Swift.min(count + 1, capacity)
    }

    public var last: Element? {
        count == 0 ? nil : storage[(nextIndex - 1 + capacity) % capacity]
    }

    /// The newest `n` elements, oldest first. Costs O(n), not O(count).
    public func suffix(_ n: Int) -> [Element] {
        let n = Swift.max(0, Swift.min(n, count))
        return (0..<n).compactMap { storage[(nextIndex - n + $0 + capacity) % capacity] }
    }

    /// Oldest first.
    public func makeIterator() -> AnyIterator<Element> {
        let start = (nextIndex - count + capacity) % capacity
        var offset = 0
        return AnyIterator { [storage, count, capacity] in
            guard offset < count else { return nil }
            defer { offset += 1 }
            return storage[(start + offset) % capacity]
        }
    }
}

extension RingBuffer: Sendable where Element: Sendable {}
