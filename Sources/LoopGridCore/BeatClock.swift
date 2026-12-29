import Darwin
import Foundation
import Synchronization

/// Machine clock (`mach_absolute_time`) in seconds. The timestamps of the mic and of
/// the audio output come on this scale, so they can be compared with each other.
public enum HostTime {
    private static let factor: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    public static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * factor }
    public static func ticks(_ seconds: Double) -> UInt64 { UInt64(max(0, seconds / factor).rounded()) }
    public static var now: Double { seconds(mach_absolute_time()) }
}

/// Where the mixer transport is, published from the audio thread without locks
/// (a "seqlock": the reader retries if the writer was halfway).
public final class TransportClock: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        /// Mixer frame and musical time (in beats) at the end of the last block.
        public var frame: Int64 = 0
        public var beat: Double = 0
        /// Effective tempo (the session's times the FOLLOW nudge).
        public var bpm: Double = 120
        /// Machine clock time (s) at which that frame leaves the audio output.
        public var host: Double = 0
        public var playing = false

        /// Musical time at time `t` (same scale as `host`), extrapolated at the current tempo.
        public func beat(at t: Double) -> Double { beat + (t - host) * bpm / 60 }
    }

    private let seq = Atomic<Int>(0)
    private let frame = Atomic<Int64>(0)
    private let beat = Atomic<UInt64>(0)
    private let bpm = Atomic<UInt64>(0)
    private let host = Atomic<UInt64>(0)
    private let playing = Atomic<Bool>(false)

    public init() {}

    /// Audio thread only.
    func publish(frame f: Int64, beat b: Double, bpm t: Double, host h: Double, playing p: Bool) {
        seq.add(1, ordering: .sequentiallyConsistent)
        frame.store(f, ordering: .sequentiallyConsistent)
        beat.store(b.bitPattern, ordering: .sequentiallyConsistent)
        bpm.store(t.bitPattern, ordering: .sequentiallyConsistent)
        host.store(h.bitPattern, ordering: .sequentiallyConsistent)
        playing.store(p, ordering: .sequentiallyConsistent)
        seq.add(1, ordering: .sequentiallyConsistent)
    }

    public func snapshot() -> Snapshot {
        for _ in 0..<1000 {
            let s1 = seq.load(ordering: .sequentiallyConsistent)
            if s1 & 1 == 1 { continue }
            let s = Snapshot(frame: frame.load(ordering: .sequentiallyConsistent),
                             beat: Double(bitPattern: beat.load(ordering: .sequentiallyConsistent)),
                             bpm: Double(bitPattern: bpm.load(ordering: .sequentiallyConsistent)),
                             host: Double(bitPattern: host.load(ordering: .sequentiallyConsistent)),
                             playing: playing.load(ordering: .sequentiallyConsistent))
            if seq.load(ordering: .sequentiallyConsistent) == s1 { return s }
        }
        return Snapshot()
    }
}

/// Mono samples from a producer (audio thread) to a consumer (analysis thread), with the
/// time of each block. The producer only copies into already reserved memory; if the consumer
/// falls behind, it skips ahead and loses the oldest.
public final class SampleRing: @unchecked Sendable {
    public struct Stamp: Sendable {
        public var index: Int
        public var host: Double
    }

    public let sampleRate: Double
    private let capacity: Int
    private let mask: Int
    private let data: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let stamps = SPSCRing<Stamp>(capacity: 1024)
    /// Turned on by the consumer; off, the producer copies nothing.
    private let on = Atomic<Bool>(false)

    // Consumer side.
    private var readPos = 0
    private var lastStamp: Stamp?

    public init(seconds: Double, sampleRate: Double) {
        self.sampleRate = sampleRate
        var c = 1
        while c < Int(seconds * sampleRate) { c <<= 1 }
        capacity = c
        mask = c - 1
        data = .allocate(capacity: c)
        data.initialize(repeating: 0, count: c)
    }

    deinit { data.deallocate() }

    public var isEnabled: Bool {
        get { on.load(ordering: .relaxed) }
        set { on.store(newValue, ordering: .relaxed) }
    }

    // MARK: Producer (real time: no allocating or locking)

    @inline(__always) private func stamp(_ host: Double) -> Int {
        let w = written.load(ordering: .relaxed)
        _ = stamps.push(Stamp(index: w, host: host))
        return w
    }

    public func write(_ p: UnsafePointer<Float>, _ n: Int, host: Double) {
        guard isEnabled, n > 0 else { return }
        let w = stamp(host)
        for i in 0..<n { data[(w + i) & mask] = p[i] }
        written.store(w + n, ordering: .releasing)
    }

    /// Stereo to mono (average of the two channels).
    public func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int, host: Double) {
        guard isEnabled, n > 0 else { return }
        let w = stamp(host)
        for i in 0..<n { data[(w + i) & mask] = 0.5 * (l[i] + r[i]) }
        written.store(w + n, ordering: .releasing)
    }

    // MARK: Consumer

    /// Copies the new data into `out` (at most `max`) and gives the time of its first sample.
    public func read(into out: UnsafeMutablePointer<Float>, max: Int) -> (count: Int, host: Double)? {
        while let s = stamps.pop() { lastStamp = s }
        let w = written.load(ordering: .acquiring)
        if w - readPos > capacity - 4096 { readPos = w - capacity / 2 }
        let n = min(max, w - readPos)
        guard n > 0, let s = lastStamp else { return nil }
        for i in 0..<n { out[i] = data[(readPos + i) & mask] }
        let host = s.host + Double(readPos - s.index) / sampleRate
        readPos += n
        return (n, host)
    }

    /// Forgets what is pending (on turning on again).
    public func reset() {
        while stamps.pop() != nil {}
        readPos = written.load(ordering: .acquiring)
        lastStamp = nil
    }
}
