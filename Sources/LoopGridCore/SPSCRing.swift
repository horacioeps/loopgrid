import Synchronization

/// Cola de un productor y un consumidor sin bloqueos.
///
/// Es la única vía entre el hilo principal y el hilo de audio: órdenes hacia el
/// audio, eventos y clips retirados de vuelta. Ninguno de los dos lados espera
/// nunca al otro; si la cola está llena, `push` devuelve false.
public final class SPSCRing<T>: @unchecked Sendable {
    private let capacity: Int
    private let slots: UnsafeMutablePointer<T?>
    private let head = Atomic<Int>(0) // siguiente posición a escribir (productor)
    private let tail = Atomic<Int>(0) // siguiente posición a leer (consumidor)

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
