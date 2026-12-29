import AVFoundation
import Combine
import Foundation

/// SAMPLE: records the microphone while the session plays and leaves it in a cell, cut to whole bars. The
/// recording starts by itself on the next bar, so that whatever is sung or played over the music falls in place:
/// each sample carries the machine's time, and the delays the system declares for the output and the input are taken off.
///
/// With the music stopped, or with “Free”, it records until told to stop. All on the main thread, except the microphone.
public final class MicSampler: ObservableObject {
    public enum Phase: Equatable, Sendable { case idle, waiting, recording }

    public static let barChoices = [1, 2, 4, 8, 0]
    /// What fits in a free recording.
    public static let maxSeconds = 600.0

    @Published public private(set) var phase = Phase.idle
    /// Bars to record; 0: free, until it is stopped.
    @Published public var bars = 2
    /// Whether it plays as soon as it is ready.
    @Published public var launches = true
    /// Column it goes to; nil: the first one with an empty cell.
    @Published public var track: Int?
    /// 0-1.
    @Published public private(set) var level: Float = 0
    /// 0-1 of the bars asked for, or the seconds that have gone by if it is free.
    @Published public private(set) var progress = 0.0
    @Published public private(set) var message = ""
    /// The last thing recorded, whole: for “Process as a song”.
    @Published public private(set) var last: URL?

    /// Where the recordings go. Tests change it.
    nonisolated(unsafe) public static var directory: URL = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LoopGrid/Microphone", isDirectory: true)

    private unowned let session: SessionController
    private var engine: AVAudioEngine?
    private var ring: SampleRing?
    private var rate = 48000.0
    private var latency = 0.0
    private var samples: [Float] = []
    private var firstHost = 0.0
    private var startBeat: Double?
    private var takeBpm = 120.0
    private var timer: Timer?
    private let chunk = UnsafeMutablePointer<Float>.allocate(capacity: 1 << 15)

    init(session: SessionController) { self.session = session }
    deinit { chunk.deallocate() }

    public var free: Bool { bars == 0 || !session.transportPlaying }

    /// The record button: starts, or stops (keeping what there is only if it was free).
    public func toggle() {
        switch phase {
        case .idle:
            LiveListen.requestPermission { [weak self] ok in
                guard let self else { return }
                guard ok else { message = "LoopGrid has no permission for the microphone: System Settings › Privacy & Security › Microphone"; return }
                do { try startMic() } catch { message = "The microphone does not start: \(error)"; stopMic() }
            }
        case .waiting: cancel()
        case .recording: startBeat == nil ? finish() : cancel()
        }
    }

    public func cancel() {
        stopMic()
        message = "Not recorded"
    }

    private func startMic() throws {
        let e = AVAudioEngine(), input = e.inputNode, format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw LiveListen.Failure.noInput }
        let r = SampleRing(seconds: 3, sampleRate: format.sampleRate)
        r.isEnabled = true
        let node = AVAudioSinkNode { stamp, frames, list -> OSStatus in
            // Audio thread: copy the first channel and the time, nothing else.
            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            guard let p = abl.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let ts = stamp.pointee
            r.write(p, Int(frames), host: ts.mFlags.contains(.hostTimeValid) ? HostTime.seconds(ts.mHostTime) : HostTime.now)
            return noErr
        }
        e.attach(node)
        e.connect(input, to: node, format: format)
        try e.start()
        engine = e
        begin(ring: r, latency: input.presentationLatency + e.outputNode.presentationLatency)
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Without the microphone too: the tests write in the ring themselves and call `poll`.
    func begin(ring r: SampleRing, latency l: Double) {
        ring = r
        rate = r.sampleRate
        latency = l
        samples = []
        firstHost = 0
        level = 0
        progress = 0
        message = ""
        if free {
            startBeat = nil
            phase = .recording
        } else {
            let c = session.mixer.clock.snapshot()
            takeBpm = c.bpm
            // The next bar, with half a beat to take a breath.
            startBeat = ((c.beat + 0.5) / 4).rounded(.up) * 4
            phase = .waiting
        }
        trace("mic", "recording", ["bars": free ? 0 : bars, "rate": rate, "latency": latency, "startBeat": startBeat ?? -1])
    }

    func poll() {
        guard phase != .idle, let ring else { return }
        while let r = ring.read(into: chunk, max: 1 << 15) {
            if samples.isEmpty { firstHost = r.host }
            var peak: Float = 0
            for i in 0..<r.count { peak = max(peak, abs(chunk[i])) }
            samples.append(contentsOf: UnsafeBufferPointer(start: chunk, count: r.count))
            level = max(peak, level * 0.8)
        }
        guard let start = startBeat else {
            progress = Double(samples.count) / rate
            if progress >= Self.maxSeconds { finish() }
            return
        }
        let c = session.mixer.clock.snapshot()
        guard c.playing, abs(c.bpm - takeBpm) < 0.01 else {
            stopMic()
            message = "Not recorded: the music stopped or changed tempo"
            return
        }
        let beat = c.beat(at: HostTime.now)
        if phase == .waiting, beat >= start { phase = .recording }
        progress = max(0, min(1, (beat - start) / Double(bars * 4)))
        // Until the last sample of the last bar has come in.
        if index(of: start + Double(bars * 4), c) + Int(0.02 * rate) <= samples.count { finish() }
    }

    /// Which sample sounded (for whoever was listening to the music) at that beat.
    private func index(of beat: Double, _ c: TransportClock.Snapshot) -> Int {
        Int(((c.host + (beat - c.beat) * 60 / c.bpm + latency - firstHost) * rate).rounded())
    }

    private func finish() {
        let x = samples, r = rate, start = startBeat, n = bars, bpm = takeBpm
        let at = start.map { index(of: $0, session.mixer.clock.snapshot()) }
        stopMic()
        guard var cut = Self.cut(x, rate: r, at: at, frames: at == nil ? nil : Int((Double(n * 4) * 60 / bpm * r).rounded())) else {
            message = "Nothing was heard: check which microphone the Mac is using"
            return
        }
        if let peak = cut.max(by: { abs($0) < abs($1) }).map({ abs($0) }) {
            // Up to −3 dB, without raising the noise of the room more than 24 dB.
            let g = min(0.708 / peak, 15.8)
            for i in cut.indices { cut[i] *= g }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Mic \(f.string(from: Date()))" + (start == nil ? "" : " \(Int(bpm.rounded())) bpm \(n)c")
        let url = Self.directory.appendingPathComponent(name + ".wav")
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try AudioIO.writeWAV(StereoBuffer(left: cut, right: cut, sampleRate: r), to: url)
        } catch { message = "It could not be saved: \(error)"; return }
        last = url
        let seconds = Double(cut.count) / r
        trace("mic", "recorded", ["seconds": seconds, "bars": start == nil ? 0 : n])
        guard start != nil || seconds <= 30 else { message = "Recorded (\(Int(seconds)) s). It is long for a cell: process it as a song to get its clips"; return }
        guard let id = cell() else { message = "Recorded, but there is no empty cell\(track == nil ? "" : " in that column"). It is in Music › LoopGrid › Microphone"; return }
        // It was sung in the key that was playing: it is left as it is.
        session.load(url, into: id, kindOverride: start == nil ? .oneShot : .loop, autoPitch: false)
        if launches { pending = (id, url.path, Date()) }
        message = "In \(session.mix[id.track].title), scene \(id.scene + 1)"
    }

    /// Waiting for its cell to be ready to launch it.
    private var pending: (id: SlotID, path: String, since: Date)?

    /// Every `pump()` of the session.
    func tick() {
        guard let p = pending else { return }
        let i = session.slot(p.id)
        if i.path != p.path || Date().timeIntervalSince(p.since) > 20 { pending = nil } else if i.status == .ready {
            pending = nil
            session.launch(p.id)
        }
    }

    private func cell() -> SlotID? {
        for t in track.map({ [$0] }) ?? Array((0..<SessionController.tracks).reversed()) {
            if let s = (0..<SessionController.scenes).first(where: { session.slot(SlotID(track: t, scene: $0)).status == .empty }) { return SlotID(track: t, scene: s) }
        }
        return nil
    }

    /// The slice from `at`, `frames` long, with the end crossed into what came just before the beginning: the loop closes
    /// without a click. Without `at`: everything, without the silence at the ends. nil: silence.
    static func cut(_ x: [Float], rate: Double, at: Int?, frames: Int?) -> [Float]? {
        let floor: Float = 0.002
        if let at, let frames {
            guard at >= 0, at + frames <= x.count else { return nil }
            var out = Array(x[at..<(at + frames)])
            guard out.contains(where: { abs($0) > floor }) else { return nil }
            let n = min(Int(0.012 * rate), at, frames / 4)
            for i in 0..<n {
                let k = Float(i + 1) / Float(n + 1)
                out[frames - n + i] = out[frames - n + i] * (1 - k) + x[at - n + i] * k
            }
            return out
        }
        guard let a = x.firstIndex(where: { abs($0) > floor * 4 }), let b = x.lastIndex(where: { abs($0) > floor * 4 }), b - a > Int(0.05 * rate) else { return nil }
        var out = Array(x[max(0, a - Int(0.01 * rate))...min(x.count - 1, b + Int(0.15 * rate))])
        let n = Int(0.005 * rate)
        for i in 0..<min(n, out.count / 2) { out[i] *= Float(i) / Float(n); out[out.count - 1 - i] *= Float(i) / Float(n) }
        return out
    }

    private func stopMic() {
        timer?.invalidate()
        timer = nil
        engine?.stop()
        engine = nil
        ring = nil
        samples = []
        phase = .idle
        level = 0
        progress = 0
    }
}
