import Foundation
import Synchronization

/// Passes the headphone sound from one audio thread (the mixer's) to another (the second device's).
///
/// Each device has its own clock: two at «48 000 Hz» drift a few samples apart every second. The reader
/// corrects its speed very slightly (at most 0.4 %; in steady state, millionths) so that the reserve stays
/// at `target` samples. No locks and no new memory.
public final class PhonesRing: @unchecked Sendable {
    private static let size = 1 << 17
    private let l: UnsafeMutablePointer<Float>
    private let r: UnsafeMutablePointer<Float>
    private let head = Atomic<Int>(0)
    private let wantedDelay = Atomic<Int>(0)
    private let missed = Atomic<Int>(0)
    private let level = Atomic<Int>(0)
    private let block = Atomic<Int>(512)
    public let sampleRate: Double

    // Reader only.
    private var pos = 0.0
    private var primed = false
    private var average = 0.0
    private var gain: Float = 0
    private var margin = 512
    private var usedDelay = 0
    private var biggest = 0
    public private(set) var ratio = 1.0

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        l = .allocate(capacity: Self.size)
        r = .allocate(capacity: Self.size)
        l.initialize(repeating: 0, count: Self.size)
        r.initialize(repeating: 0, count: Self.size)
    }

    deinit {
        l.deallocate()
        r.deallocate()
    }

    /// Times the reader ran out of sound, and the mean reserve (samples).
    public var underruns: Int { missed.load(ordering: .relaxed) }
    public var reserve: Int { level.load(ordering: .relaxed) }
    /// Extra delay, to line up with the speakers.
    public func setDelay(_ frames: Int) { wantedDelay.store(max(0, min(Self.size / 2, frames)), ordering: .relaxed) }

    func write(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ n: Int) {
        let h = head.load(ordering: .relaxed), m = Self.size - 1
        for i in 0..<n {
            l[(h + i) & m] = a[i]
            r[(h + i) & m] = b[i]
        }
        block.store(n, ordering: .relaxed)
        head.store(h + n, ordering: .releasing)
    }

    /// Start from scratch: before starting the reading device.
    func reset() {
        primed = false
        gain = 0
        margin = 512
        biggest = 0
    }

    func read(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>, _ n: Int) {
        let h = head.load(ordering: .acquiring), delay = wantedDelay.load(ordering: .relaxed)
        biggest = max(biggest, n, block.load(ordering: .relaxed))
        // Just enough so neither block catches the other, and a margin that grows if it fell short.
        let target = Double(2 * biggest + margin + delay)
        if delay != usedDelay {
            usedDelay = delay
            primed = false
        }
        if !primed {
            guard Double(h) >= target else {
                a.update(repeating: 0, count: n)
                b.update(repeating: 0, count: n)
                return
            }
            pos = Double(h) - target
            average = target
            gain = 0
            primed = true
        }
        let fill = Double(h) - pos
        guard fill >= Double(n) * 1.01 + 4, fill < Double(Self.size - 8192) else {
            a.update(repeating: 0, count: n)
            b.update(repeating: 0, count: n)
            // No reserve because the mixer stopped is not falling short: it only counts if it was still writing.
            missed.add(1, ordering: .relaxed)
            margin = min(8192, margin + 256)
            primed = false
            return
        }
        average += (fill - average) * min(1, Double(n) / (0.5 * sampleRate))
        ratio = 1 + max(-0.004, min(0.004, (average - target) / (3 * sampleRate)))
        let m = Self.size - 1, up = Float(1 / (0.005 * sampleRate))
        for i in 0..<n {
            let k = Int(pos), f = Float(pos - Double(k))
            gain = min(1, gain + up)
            a[i] = Self.cubic(l[(k - 1) & m], l[k & m], l[(k + 1) & m], l[(k + 2) & m], f) * gain
            b[i] = Self.cubic(r[(k - 1) & m], r[k & m], r[(k + 1) & m], r[(k + 2) & m], f) * gain
            pos += ratio
        }
        level.store(Int(average), ordering: .relaxed)
    }

    @inline(__always) private static func cubic(_ y0: Float, _ y1: Float, _ y2: Float, _ y3: Float, _ t: Float) -> Float {
        let c1 = 0.5 * (y2 - y0), c2 = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3, c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
        return ((c3 * t + c2) * t + c1) * t + y1
    }
}

/// What the audio thread does with the two outputs: splits off the headphone part and, if asked,
/// delays the speakers so both reach the ear at the same time.
public final class PhonesTap: @unchecked Sendable {
    public let ring: PhonesRing
    private let separate = Atomic<Bool>(false)
    private let mainDelay = Atomic<Int>(0)
    private let volumeBits = Atomic<UInt32>(Float(0.8).bitPattern)
    private static let maxFrames = 16384, line = 1 << 16
    private let cl: UnsafeMutablePointer<Float>
    private let cr: UnsafeMutablePointer<Float>
    private let dl: UnsafeMutablePointer<Float>
    private let dr: UnsafeMutablePointer<Float>
    private let split = Atomic<Bool>(false)
    /// With a split cable: speakers (mono) and headphones (mono), waiting for `readSplit`.
    private let sl: UnsafeMutablePointer<Float>
    private let sr: UnsafeMutablePointer<Float>
    private var splitHead = 0
    private(set) var splitTail = 0
    private var at = 0
    private var delay = 0
    private var volume: Float = 0.8

    public init(sampleRate: Double) {
        ring = PhonesRing(sampleRate: sampleRate)
        func zeros(_ n: Int) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: n)
            p.initialize(repeating: 0, count: n)
            return p
        }
        (cl, cr, dl, dr) = (zeros(Self.maxFrames), zeros(Self.maxFrames), zeros(Self.line), zeros(Self.line))
        (sl, sr) = (zeros(Self.line), zeros(Self.line))
    }

    deinit { [cl, cr, dl, dr, sl, sr].forEach { $0.deallocate() } }

    /// On: headphones go their own way. Off: everything through the same output.
    public func setSeparate(_ on: Bool) { separate.store(on, ordering: .relaxed) }
    /// One stereo output with a DJ split cable: speakers on the left, headphones on the right. What `render`
    /// leaves in its buffers is still the stereo mix (that is what gets recorded); the split comes from `readSplit`.
    public func setSplit(_ on: Bool) { split.store(on, ordering: .relaxed) }
    public func setVolume(_ v: Float) { volumeBits.store(v.bitPattern, ordering: .relaxed) }
    /// Samples the speakers wait (up to 1.3 s at 48 kHz).
    public func setMainDelay(_ frames: Int) { mainDelay.store(max(0, min(Self.line - Self.maxFrames, frames)), ordering: .relaxed) }

    /// Full `bus`, with its own on each side. `recent`: what is kept for sharing (without the delay).
    public func render(_ bus: DeckBus, frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, hostTime: UInt64, recent: RecentAudio?) {
        let toRing = separate.load(ordering: .relaxed), toSplit = split.load(ordering: .relaxed) && n <= Self.maxFrames
        if toRing || toSplit, n <= Self.maxFrames {
            cl.update(repeating: 0, count: n)
            cr.update(repeating: 0, count: n)
            bus.render(frames: n, left: left, right: right, phones: (cl, cr), hostTime: hostTime)
            let to = Float(bitPattern: volumeBits.load(ordering: .relaxed)), k: Float = 1 / 480
            for i in 0..<n {
                volume += (to - volume) * k
                cl[i] = Mixer.softClip(cl[i] * volume)
                cr[i] = Mixer.softClip(cr[i] * volume)
            }
            if toRing { ring.write(cl, cr, n) }
        } else {
            bus.render(frames: n, left: left, right: right, hostTime: hostTime)
        }
        recent?.write(left, right, frames: n)
        hold(left, right, n)
        guard toSplit else { return }
        let m = Self.line - 1
        for i in 0..<n {
            sl[(splitHead + i) & m] = 0.5 * (left[i] + right[i])
            sr[(splitHead + i) & m] = 0.5 * (cl[i] + cr[i])
        }
        splitHead += n
    }

    /// The two sides of the split cable. Same audio thread as `render`; if it runs first, it goes one block behind.
    func readSplit(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        guard split.load(ordering: .relaxed), splitHead - splitTail >= n else {
            l.update(repeating: 0, count: n)
            r.update(repeating: 0, count: n)
            return
        }
        // Left over from a change of block size or from being off: only the newest counts.
        if splitHead - splitTail > n + Self.maxFrames { splitTail = splitHead - n }
        let m = Self.line - 1
        for i in 0..<n {
            l[i] = sl[(splitTail + i) & m]
            r[i] = sr[(splitTail + i) & m]
        }
        splitTail += n
    }

    private func hold(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        let m = Self.line - 1, new = mainDelay.load(ordering: .relaxed), old = delay
        guard n <= Self.maxFrames else { return }
        for i in 0..<n {
            dl[(at + i) & m] = l[i]
            dr[(at + i) & m] = r[i]
        }
        if new != 0 || old != 0 {
            for i in 0..<n {
                let w = new == old ? 1 : Float(i + 1) / Float(n) // on a change, fade in this block
                let a = (at + i - new) & m, b = (at + i - old) & m
                l[i] = dl[a] * w + dl[b] * (1 - w)
                r[i] = dr[a] * w + dr[b] * (1 - w)
            }
        }
        delay = new
        at = (at + n) & m
    }
}
