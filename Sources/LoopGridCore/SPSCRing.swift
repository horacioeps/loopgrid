import Synchronization

/// Lock-free single-producer, single-consumer queue.
///
/// It is the only path between the main thread and the audio thread: commands to the
/// audio, events and retired clips back. Neither side ever waits
/// for the other; if the queue is full, `push` returns false.
public final class SPSCRing<T>: @unchecked Sendable {
    private let capacity: Int
    private let slots: UnsafeMutablePointer<T?>
    private let head = Atomic<Int>(0) // next position to write (producer)
    private let tail = Atomic<Int>(0) // next position to read (consumer)

    public init(capacity: Int) {
        self.capacity = capacity
        slots = .allocate(capacity: capacity)
        slots.initialize(repeating: nil, count: capacity)
    }

    deinit {
        slots.deinitialize(count: capacity)
        slots.deallocate()
    }

    @discardableResult
    public func push(_ value: T) -> Bool {
        let h = head.load(ordering: .relaxed)
        let t = tail.load(ordering: .acquiring)
        if h - t >= capacity { return false }
        slots[h % capacity] = value
        head.store(h + 1, ordering: .releasing)
        return true
    }

    public func pop() -> T? {
        let t = tail.load(ordering: .relaxed)
        let h = head.load(ordering: .acquiring)
        if t == h { return nil }
        let value = slots[t % capacity]
        slots[t % capacity] = nil
        tail.store(t + 1, ordering: .releasing)
        return value
    }
}
