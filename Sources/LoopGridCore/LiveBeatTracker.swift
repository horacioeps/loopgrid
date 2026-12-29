import Accelerate
import Foundation

/// Listens to rhythmic music (the mic) and gets its tempo, where the beats fall and which is the "one".
///
/// In steps, like BTrack or aubio:
/// 1. Onsets: spectral flux in five bands (more weight on the lows, where the kick is),
///    on a log scale relative to each band's level, every 5.3 ms.
/// 2. What LoopGrid plays is subtracted first (see "Not following itself", below).
/// 3. Tempo: autocorrelation of the last 6 s of onsets and a comb (the tempo and its multiples),
///    between 60 and 180 BPM. If double or half score almost the same, the closest to the
///    session tempo wins (`preferredBpm`).
/// 4. Phase: a Kalman filter with two states (time of a hit and period). Half a beat after
///    each predicted hit it measures where it really fell (comb over the last hits) and
///    corrects; if four in a row fall far off, the phase is set again.
/// 5. "One": on each hit, kick minus snare accumulates by position within the bar of 4.
///
/// Not following itself: the mixer leaves a copy of what goes out (`Mixer.monitor`) with its
/// time. It is analyzed likewise, and the round-trip delay (speaker → mic) is measured by crossing its
/// onsets with the mic's. In each band it estimates how much of the output reaches the mic (the
/// lower envelope of the mic/output ratio: outside music can only raise it) and
/// subtracts it, with a margin, before looking for onsets. What's left is "outside"; if its share is
/// small, confidence drops and, if it stays so, it's deemed lost rather than following LoopGrid.
///
/// Times are machine times, in seconds: the mic's, as they arrive (capture time), and
/// the output's, the time the block leaves the mixer. No memory is allocated while processing
/// except in the tempo estimate (4 times per second, outside any audio thread).
public final class LiveBeatTracker {
    public struct Params: Sendable {
        public var minBpm = 60.0
        public var maxBpm = 180.0
        public var fftSize = 1024
        /// Step between analyses (at 48 kHz, 256 samples).
        public var hopSeconds = 256.0 / 48000
        /// Autocorrelation window.
        public var acfSeconds = 6.0
        /// Assumed round trip (output → mic) while it can't be measured.
        public var roundTrip = 0.03
        public init() {}
    }

    public struct State: Sendable, Equatable {
        /// Outside tempo (the last good one if lost; 0 if there never was one).
        public var bpm: Double = 0
        public var period: Double = 0.5
        /// Time (mic) of a recent hit and its number.
        public var beatTime: Double = 0
        public var beatIndex: Int = 0
        /// Hits n with (n − downbeat) a multiple of 4 are the "one".
        public var downbeat: Int = 0
        public var downbeatConfidence: Double = 0
        /// 0…1
        public var confidence: Double = 0
        public var tempoConfidence: Double = 0
        public var phaseConfidence: Double = 0
        /// How much the hits stand out (peak / mean between hits).
        public var salience: Double = 0
        /// There is a tempo and phase hypothesis.
        public var tracking = false
        /// No hypothesis (silence, noise or the music changed): `bpm` is kept.
        public var lost = true
        /// Mic level (dBFS).
        public var levelDb: Double = -120
        /// Share of what the mic hears that isn't LoopGrid (0…1).
        public var externalShare: Double = 1
        /// Correlation of mic onsets with those of the output (0…1): high = it hears itself.
        public var selfCorrelation: Double = 0
        /// Round trip output → mic (s), measured if `echoMeasured`.
        public var roundTrip: Double = 0.03
        public var echoMeasured = false
        /// Last analyzed time (mic).
        public var time: Double = 0

        /// Hit number (with decimals) at mic time `t`.
        public func beatPosition(at t: Double) -> Double { Double(beatIndex) + (t - beatTime) / period }
        /// Position within the outside bar (0…4) at mic time `t`.
        public func barPosition(at t: Double) -> Double {
            let b = beatPosition(at: t) - Double(downbeat)
            let m = b.truncatingRemainder(dividingBy: 4)
            return m < 0 ? m + 4 : m
        }
    }

    public let params: Params
    /// Session tempo: decides between double and half when they score almost the same.
    public var preferredBpm = 120.0
    /// Tests: how much of the output reaches the mic, per band, and each band's level.
    public var debugEcho: String {
        func list(_ v: [Double], _ f: String) -> String { v.map { String(format: f, $0) }.joined(separator: " ") }
        let g: String = list(gain, "%.2f"), r: String = list(refSlow, "%.1e"), m: String = list(micSlow, "%.1e")
        return "g \(g) refSlow \(r) micSlow \(m)"
    }
    public private(set) var state = State()

    // MARK: - Band analysis

    static let bandEdges: [Double] = [30, 120, 300, 1000, 4000, 12000]
    static let bandWeights: [Double] = [3.0, 1.5, 0.6, 0.5, 0.4]
    static let nb = 5

    /// Sliding window of a signal and its per-band magnitudes at each step.
    final class BandFramer {
        let sampleRate: Double
        let size: Int
        let hop: Int
        private let fft: RealFFT
        private var window: [Float]
        private var staged: [Float]
        private var pending = 0
        private var mags: [Float]
        private let bins: [Range<Int>]
        private(set) var band = [Double](repeating: 0, count: LiveBeatTracker.nb)
        /// Mean energy of the last step.
        private(set) var energy = 0.0

        init(sampleRate: Double, size: Int, hopSeconds: Double) {
            self.sampleRate = sampleRate
            self.size = size
            hop = max(32, Int((hopSeconds * sampleRate).rounded()))
            fft = RealFFT(size: size)
            window = [Float](repeating: 0, count: size)
            staged = [Float](repeating: 0, count: hop)
            mags = [Float](repeating: 0, count: size / 2)
            let nyq = sampleRate / 2
            let edges = LiveBeatTracker.bandEdges.map { min($0, nyq * 0.95) }
            bins = (0..<LiveBeatTracker.nb).map { b in
                let lo = max(1, Int(edges[b] / sampleRate * Double(size)))
                let hi = max(lo + 1, Int(edges[b + 1] / sampleRate * Double(size)))
                return lo..<min(size / 2, hi)
            }
        }

        var hopSeconds: Double { Double(hop) / sampleRate }

        /// `host`: time of the first sample. `onFrame(t)`: with `band` already computed; `t` is the
        /// time of the window's center.
        func push(_ p: UnsafePointer<Float>, _ n: Int, host: Double, _ onFrame: (Double) -> Void) {
            var i = 0
            while i < n {
                let take = min(hop - pending, n - i)
                for k in 0..<take { staged[pending + k] = p[i + k] }
                pending += take
                i += take
                if pending == hop {
                    pending = 0
                    window.withUnsafeMutableBufferPointer { w in
                        let base = w.baseAddress!
                        (base).update(from: base + hop, count: size - hop)
                        staged.withUnsafeBufferPointer { (base + size - hop).update(from: $0.baseAddress!, count: hop) }
                    }
                    var e: Float = 0
                    staged.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress!, 1, &e, vDSP_Length(hop)) }
                    energy = Double(e)
                    fft.magnitudes(window, offset: 0, into: &mags)
                    let scale = 2.0 / Double(size)
                    for b in 0..<LiveBeatTracker.nb {
                        var s: Float = 0
                        mags.withUnsafeBufferPointer { m in
                            vDSP_meanv(m.baseAddress! + bins[b].lowerBound, 1, &s, vDSP_Length(bins[b].count))
                        }
                        band[b] = Double(s) * scale
                    }
                    // Time of the window's center: the last sample came in at i−1.
                    let lastSample = host + Double(i - 1) / sampleRate
                    onFrame(lastSample - Double(size / 2) / sampleRate)
                }
            }
        }
    }

    /// Ring of values with absolute index.
    struct Ring {
        private var buf: [Double]
        let cap: Int
        private(set) var count = 0
        init(_ cap: Int) { self.cap = cap; buf = [Double](repeating: 0, count: cap) }
        mutating func append(_ v: Double) { buf[count % cap] = v; count += 1 }
        var oldest: Int { max(0, count - cap) }
        subscript(i: Int) -> Double { i >= oldest && i < count ? buf[i % cap] : 0 }
        mutating func reset() { count = 0; for i in 0..<cap { buf[i] = 0 } }
    }

    // Micro.
    private let mic: BandFramer
    private let hopDur: Double
    private var odf: Ring          // onsets of the outside sound (without LoopGrid), mean already removed
    private var rawOdf: Ring       // onsets of everything the mic hears
    private var lowOdf: Ring       // kick (bands 0-1), for the "one"
    private var midOdf: Ring       // snare (bands 2-3)
    private var lastFrameTime = 0.0
    private var micSlow = [Double](repeating: 0, count: nb)
    private var prevRes = [[Double]](repeating: [Double](repeating: 0, count: nb), count: 2)
    private var prevRaw = [[Double]](repeating: [Double](repeating: 0, count: nb), count: 2)
    private var meanRes = 0.0, meanRaw = 0.0
    private var levelEma = 0.0
    private var resEma = 0.0, rawEma = 0.0
    private var gain = [Double](repeating: 0, count: nb)
    private var refMaxBuf = [Double](repeating: 0, count: nb)
    private var refAtBuf = [Double](repeating: 0, count: nb)

    // LoopGrid output.
    private let ref: BandFramer
    private let refCap = 1024
    private var refMag: [Double]
    private var refTime: [Double]
    private var refOdf: Ring
    private var refCount = 0
    private var refSlow = [Double](repeating: 0, count: nb)
    private var refPrev = [[Double]](repeating: [Double](repeating: 0, count: nb), count: 2)
    private var refMean = 0.0
    private var roundTripPrior: Double
    private var framesSinceEcho = 0

    // Tempo.
    private var framesSinceTempo = 0
    private var tempoQ = 0.0
    private var disagree = 0
    private var disagreeBpm = 0.0
    private var acfBuf: [Float] = []
    private var acf: [Double] = []

    // Phase (Kalman: time of hit `n` and period, with their covariance).
    private var kTau = 0.0, kP = 0.5, kN = 0
    private var c00 = 0.0, c01 = 0.0, c11 = 0.0
    private var outliers = 0
    private var offbeatVotes = 0
    private var phaseQ = 0.0
    private var downAcc = [Double](repeating: 0, count: 4)
    private var lowSince = 0.0
    private var absentSince = 0.0
    private var trackLevel = -120.0

    public init(micRate: Double, outputRate: Double, params: Params = Params()) {
        self.params = params
        mic = BandFramer(sampleRate: micRate, size: params.fftSize, hopSeconds: params.hopSeconds)
        ref = BandFramer(sampleRate: outputRate, size: params.fftSize, hopSeconds: params.hopSeconds)
        hopDur = mic.hopSeconds
        let cap = Int(9 / hopDur)
        odf = Ring(cap)
        rawOdf = Ring(cap)
        lowOdf = Ring(cap)
        midOdf = Ring(cap)
        refOdf = Ring(refCap)
        refMag = [Double](repeating: 0, count: refCap * Self.nb)
        refTime = [Double](repeating: -1e9, count: refCap)
        roundTripPrior = params.roundTrip
        state.roundTrip = params.roundTrip
    }

    /// Round trip per the system (input and output latencies): the center of the search.
    public func setRoundTripPrior(_ s: Double) {
        roundTripPrior = s
        if !state.echoMeasured { state.roundTrip = s }
    }

    /// What LoopGrid outputs (mono), with the time of its first sample. Before the mic.
    public func feedOutput(_ p: UnsafePointer<Float>, _ n: Int, host: Double) {
        ref.push(p, n, host: host) { t in refFrame(t) }
    }

    /// What the mic hears (mono), with the capture time of its first sample.
    public func feedMic(_ p: UnsafePointer<Float>, _ n: Int, host: Double) {
        mic.push(p, n, host: host) { t in micFrame(t) }
    }

    /// Starts over (other music, or when FOLLOW is turned on).
    public func reset() {
        odf.reset(); rawOdf.reset(); lowOdf.reset(); midOdf.reset(); refOdf.reset()
        refCount = 0
        for i in 0..<refCap { refTime[i] = -1e9 }
        state.tracking = false
        state.lost = true
        state.confidence = 0
        tempoQ = 0
        phaseQ = 0
    }

    // MARK: - LoopGrid output

    private func refFrame(_ t: Double) {
        let slot = refCount % refCap
        var flux = 0.0
        for b in 0..<Self.nb {
            let m = ref.band[b]
            refMag[slot * Self.nb + b] = m
            refSlow[b] += (m - refSlow[b]) * 0.005
            let c = log1p(m / max(1e-7, 0.2 * refSlow[b]))
            let d = c - refPrev[0][b]
            if d > 0 { flux += Self.bandWeights[b] * d }
            refPrev[0][b] = refPrev[1][b]
            refPrev[1][b] = c
        }
        refTime[slot] = t
        refCount += 1
        refMean += (flux - refMean) * 0.02
        refOdf.append(max(0, flux - refMean))
    }

    private var refHop: Double { ref.hopSeconds }

    /// Index of the output frame closest to time `t`, if it's stored.
    private func refIndex(at t: Double) -> Int? {
        guard refCount > 0 else { return nil }
        let last = refCount - 1
        let lastT = refTime[last % refCap]
        let i = last - Int(((lastT - t) / refHop).rounded())
        guard i >= max(0, refCount - refCap), i <= last else { return nil }
        return i
    }

    // MARK: - Micro

    private func micFrame(_ t: Double) {
        lastFrameTime = t
        state.time = t
        levelEma += (mic.energy - levelEma) * 0.01
        state.levelDb = 10 * log10(max(levelEma, 1e-12))

        // What LoopGrid outputs, where it reaches the mic: that time's (to estimate how much arrives)
        // and the maximum of ±2 steps (to subtract with margin: reverb, timing error).
        var refMax = refMaxBuf, refAt = refAtBuf
        for b in 0..<Self.nb { refMax[b] = 0; refAt[b] = 0 }
        var refActive = false
        if let c = refIndex(at: t - state.roundTrip) {
            for i in (c - 2)...(c + 2) where i >= max(0, refCount - refCap) && i < refCount {
                let s = (i % refCap) * Self.nb
                for b in 0..<Self.nb {
                    refMax[b] = max(refMax[b], refMag[s + b])
                    if i == c { refAt[b] = refMag[s + b] }
                }
            }
            refActive = refSlow.reduce(0, +) > 1e-6
        }

        var fluxRes = 0.0, fluxRaw = 0.0, low = 0.0, mid = 0.0
        var sumRes = 0.0, sumRaw = 0.0
        for b in 0..<Self.nb {
            let m = mic.band[b]
            micSlow[b] += (m - micSlow[b]) * 0.002
            // How much of the output reaches the mic: the 30th percentile of the mic/output ratio (multiplicative
            // step: down if the ratio is below, up if above). Outside
            // music only raises the ratio, so the low percentile comes from our own.
            if refActive, refAt[b] > 0.5 * refSlow[b], refAt[b] > 1e-7 {
                let r = m / refAt[b]
                if gain[b] <= 0 { gain[b] = r }
                gain[b] *= r < gain[b] ? 1 - 0.7 * 0.03 : 1 + 0.3 * 0.03
            }
            let res = max(0, m - 1.5 * gain[b] * refMax[b])
            sumRes += res
            sumRaw += m
            let eps = max(1e-7, 0.2 * micSlow[b])
            let cRes = log1p(res / eps), cRaw = log1p(m / eps)
            let dRes = max(0, cRes - prevRes[0][b]), dRaw = max(0, cRaw - prevRaw[0][b])
            fluxRes += Self.bandWeights[b] * dRes
            fluxRaw += Self.bandWeights[b] * dRaw
            if b == 0 { low += dRes } else if b == 2 || b == 3 { mid += dRes }
            prevRes[0][b] = prevRes[1][b]; prevRes[1][b] = cRes
            prevRaw[0][b] = prevRaw[1][b]; prevRaw[1][b] = cRaw
        }
        resEma += (sumRes - resEma) * 0.005
        rawEma += (sumRaw - rawEma) * 0.005
        state.externalShare = rawEma > 1e-9 ? min(1, resEma / rawEma) : 1
        meanRes += (fluxRes - meanRes) * 0.02
        meanRaw += (fluxRaw - meanRaw) * 0.02
        odf.append(max(0, fluxRes - meanRes))
        rawOdf.append(max(0, fluxRaw - meanRaw))
        lowOdf.append(low)
        midOdf.append(mid)

        framesSinceEcho += 1
        if framesSinceEcho >= Int(2 / hopDur) {
            framesSinceEcho = 0
            measureEcho()
        }
        framesSinceTempo += 1
        if framesSinceTempo >= Int(0.25 / hopDur) {
            framesSinceTempo = 0
            tempoStep()
        }
        if state.tracking { phaseStep() }
        updateConfidence()
    }

    // MARK: - Round-trip delay

    /// Crosses mic onsets with the output's between −15 and +25 ms of what the system says
    /// (iOS latencies are good; what's measured is the I/O block, the air and the rest). No
    /// further: with LoopGrid already in time with the outside music, outside onsets also
    /// cross with ours and the maximum went elsewhere.
    /// Keeps the maximum, if it stands out.
    private func measureEcho() {
        guard refSlow.reduce(0, +) > 1e-6, refCount > Int(4 / refHop) else { state.selfCorrelation = 0; return }
        let n = min(rawOdf.count, Int(4 / hopDur))
        guard n > 100 else { return }
        let first = rawOdf.count - n
        var micMean = 0.0
        for i in first..<rawOdf.count { micMean += rawOdf[i] }
        micMean /= Double(n)
        var best = -1.0, bestD = roundTripPrior, scores: [Double] = []
        var d = max(0, roundTripPrior - 0.015)
        while d <= roundTripPrior + 0.025 {
            var sxy = 0.0, sxx = 0.0, syy = 0.0, sy = 0.0, cnt = 0.0
            var ys = [Double](); ys.reserveCapacity(n)
            for i in first..<rawOdf.count {
                let t = lastFrameTime - Double(rawOdf.count - 1 - i) * hopDur
                let y = refIndex(at: t - d).map { refOdf[$0] } ?? 0
                ys.append(y)
                sy += y
                cnt += 1
            }
            let my = sy / max(cnt, 1)
            for (k, i) in (first..<rawOdf.count).enumerated() {
                let x = rawOdf[i] - micMean, y = ys[k] - my
                sxy += x * y; sxx += x * x; syy += y * y
            }
            let r = sxx > 0 && syy > 0 ? sxy / (sxx * syy).squareRoot() : 0
            scores.append(r)
            if r > best { best = r; bestD = d }
            d += hopDur
        }
        state.selfCorrelation = max(0, best)
        let sorted = scores.sorted()
        let median = sorted[sorted.count / 2]
        // Between steps (5.3 ms), with a parabola.
        if let bi = scores.firstIndex(of: best), bi > 0, bi < scores.count - 1 {
            bestD += DSP.parabolicOffset(scores[bi - 1], scores[bi], scores[bi + 1]) * hopDur
        }
        if best > 0.25, best - median > 0.15 {
            state.roundTrip = state.echoMeasured ? state.roundTrip + (bestD - state.roundTrip) * 0.3 : bestD
            state.echoMeasured = true
        }
    }

    // MARK: - Tempo

    private func odfAt(_ t: Double) -> Double {
        let x = Double(odf.count - 1) - (lastFrameTime - t) / hopDur
        let i = Int(x.rounded(.down))
        guard i >= odf.oldest + 1, i + 2 < odf.count else { return 0 }
        let f = x - Double(i)
        // Slightly smoothed (±1 step) so the measure doesn't depend on a single frame.
        let a = 0.25 * odf[i - 1] + 0.5 * odf[i] + 0.25 * odf[i + 1]
        let b = 0.25 * odf[i] + 0.5 * odf[i + 1] + 0.25 * odf[i + 2]
        return a + (b - a) * f
    }

    /// Autocorrelation and comb. Returns the best tempo and its strength (0…1).
    func estimateTempo() -> (bpm: Double, strength: Double)? {
        let fps = 1 / hopDur
        let n = min(odf.count, Int(params.acfSeconds * fps), odf.cap)
        guard n > Int(2.5 * fps) else { return nil }
        if acfBuf.count != n { acfBuf = [Float](repeating: 0, count: n) }
        let first = odf.count - n
        var mean = 0.0
        for i in 0..<n { mean += odf[first + i] }
        mean /= Double(n)
        for i in 0..<n { acfBuf[i] = Float(odf[first + i] - mean) }
        let maxLag = min(n * 3 / 4, Int(4 * fps * 60 / params.minBpm) + 2)
        if acf.count != maxLag + 1 { acf = [Double](repeating: 0, count: maxLag + 1) }
        acfBuf.withUnsafeBufferPointer { x in
            let p = x.baseAddress!
            for lag in 0...maxLag {
                var s: Float = 0
                vDSP_dotpr(p, 1, p + lag, 1, &s, vDSP_Length(n - lag))
                acf[lag] = Double(s) / Double(n - lag)
            }
        }
        let r0 = acf[0]
        guard r0 > 1e-12 else { return nil }
        for i in 0...maxLag { acf[i] /= r0 }

        func interp(_ lag: Double) -> Double {
            let i = Int(lag)
            guard i + 1 < acf.count, i >= 0 else { return 0 }
            let f = lag - Double(i)
            return acf[i] * (1 - f) + acf[i + 1] * f
        }
        func raw(_ bpm: Double) -> Double {
            let lag = fps * 60 / bpm
            var s = 0.0, w = 0.0
            for (k, wk) in [(1.0, 1.0), (2.0, 0.5), (3.0, 0.35), (4.0, 0.25)] where k * lag < Double(maxLag) {
                s += wk * interp(k * lag)
                w += wk
            }
            return w > 0 ? s / w : 0
        }
        // Prior around session tempo (0.4 octaves): decides between the tempo, its
        // double, its half and the 3/4 or 3/2 of triplet rhythms, which in the autocorrelation
        // come out almost equally strong.
        // Two steps. First the best tempo with a soft prior (a bit over half an octave) around
        // the session's. Then, among it, its double and its half, the closest to the session tempo
        // if it's worth at least half.
        func prior(_ bpm: Double, _ center: Double, _ width: Double) -> Double {
            let z = log2(bpm / center) / width
            return exp(-0.5 * z * z)
        }
        func refine(_ c: Double, span: Double) -> Double {
            var g = (bpm: c, s: raw(c))
            var h = c - span
            while h <= c + span { let s = raw(h); if s > g.s { g = (h, s) }; h += 0.02 }
            return g.bpm
        }
        var grid: [(bpm: Double, s: Double)] = []
        var sum = 0.0, cnt = 0.0
        var b = params.minBpm
        while b <= params.maxBpm {
            let r = raw(b)
            grid.append((b, r * prior(b, min(160, max(80, preferredBpm)), 0.55)))
            sum += r; cnt += 1
            b += 0.5
        }
        // The autocorrelation's best peaks are checked against the onsets: at that tempo,
        // is there a phase where all hits of the last 6 s land on onsets? A 3/4 or a
        // 4/3 of the true tempo often scores good autocorrelation (due to the bar) but not this.
        var peaks: [(bpm: Double, s: Double)] = []
        for i in 1..<(grid.count - 1) where grid[i].s > grid[i - 1].s && grid[i].s >= grid[i + 1].s && grid[i].s > 0 {
            peaks.append(grid[i])
        }
        peaks.sort { $0.s > $1.s }
        var best = peaks.first ?? (120, 0)
        var bestScore = -1.0
        var taken: [Double] = []
        for p in peaks where taken.count < 4 && !taken.contains(where: { abs(log($0 / p.bpm)) < 0.03 }) {
            taken.append(p.bpm)
            let score = p.s * phaseSalience(bpm: p.bpm, seconds: params.acfSeconds)
            if score > bestScore { bestScore = score; best = p }
        }
        let fine = (bpm: refine(best.bpm, span: 0.5), s: 0.0)
        let center = min(160, max(80, preferredBpm))
        var pick = fine.bpm
        let base = raw(fine.bpm)
        for alt in [fine.bpm / 2, fine.bpm * 2] where alt >= params.minBpm && alt <= params.maxBpm {
            let a = refine(alt, span: 0.6)
            if raw(a) >= 0.5 * base, prior(a, center, 0.5) > prior(pick, center, 0.5) { pick = a }
        }
        let rawBest = raw(fine.bpm)
        let mean2 = sum / max(cnt, 1)
        let strength = max(0, min(1, (rawBest - max(0, mean2)) / 0.25))
        return (pick, strength)
    }

    /// Mean (unweighted) of the onsets at hits `t`, `t − p`, `t − 2p`… of the last `seconds`.
    private func combScore(at t: Double, period p: Double, seconds: Double) -> Double {
        let from = max(lastFrameTime - seconds, lastFrameTime - Double(odf.count - odf.oldest - 3) * hopDur)
        var s = 0.0, k = 0.0
        var tb = t
        while tb > lastFrameTime { tb -= p }
        while tb > from {
            var pk = 0.0
            for j in -1...1 { pk = max(pk, odfAt(tb + Double(j) * hopDur)) }
            s += pk; k += 1
            tb -= p
        }
        return k > 0 ? s / k : 0
    }

    /// The most recent (already measurable) hit of the phase with the best comb.
    private func bestPhase(period p: Double, seconds: Double) -> Double {
        let last = lastFrameTime - 0.35 * p
        var best = (t: last, s: -1.0)
        var phi = 0.0
        while phi < p {
            let s = combScore(at: last - phi, period: p, seconds: seconds)
            if s > best.s { best = (last - phi, s) }
            phi += hopDur
        }
        return best.t
    }

    /// With tempo `bpm`: the best phase of a comb over the last `seconds`, against the mean.
    private func phaseSalience(bpm: Double, seconds: Double) -> Double {
        let p = 60 / bpm
        let from = max(lastFrameTime - seconds, lastFrameTime - Double(odf.count - odf.oldest - 3) * hopDur)
        var mean = 0.0, n = 0.0
        var t = lastFrameTime
        while t > from { mean += odfAt(t); n += 1; t -= hopDur }
        mean /= max(n, 1)
        guard mean > 1e-12 else { return 0 }
        var best = 0.0
        var phi = 0.0
        while phi < p {
            var s = 0.0, k = 0.0
            var tb = lastFrameTime - 0.05 - phi
            while tb > from { s += odfAt(tb); k += 1; tb -= p }
            if k > 0 { best = max(best, s / k) }
            phi += hopDur
        }
        return best / mean
    }

    private func tempoStep() {
        guard let est = estimateTempo() else { return }
        tempoQ += (est.strength - tempoQ) * 0.3
        state.tempoConfidence = tempoQ
        let present = state.levelDb > -70 && state.externalShare > 0.12
        if !state.tracking {
            if est.strength > 0.3, present { startTracking(bpm: est.bpm) }
            return
        }
        // With a hypothesis: at the same tempo (or its double or half), refines the period; if it says otherwise
        // for 1.5 s, other music.
        let cur = 60 / kP
        var b = est.bpm
        for alt in [est.bpm * 2, est.bpm / 2] where abs(log(alt / cur)) < abs(log(b / cur)) { b = alt }
        if abs(log(b / cur)) < 0.04 {
            disagree = 0
            if est.strength > 0.2 { updatePeriod(60 / b, sigma: 0.02 * kP) }
        } else if est.strength > 0.3 {
            if disagree > 0, abs(log(est.bpm / disagreeBpm)) > 0.03 { disagree = 0 }
            disagree += 1
            disagreeBpm = est.bpm
            if disagree >= 6 {
                disagree = 0
                startTracking(bpm: est.bpm)
            }
        }
    }

    // MARK: - Phase

    /// Where the hit falls near `tp`: 4-hit comb looking back with decreasing weights.
    private func measureBeat(near tp: Double, period p: Double, halfRange: Double, prior: Bool) -> (time: Double, contrast: Double) {
        let steps = max(1, Int(halfRange / hopDur))
        var scores = [Double](repeating: 0, count: 2 * steps + 1)
        let oldest = lastFrameTime - Double(odf.count - odf.oldest - 2) * hopDur
        for k in -steps...steps {
            let d = Double(k) * hopDur
            var s = 0.0, w = 1.0
            for i in 0..<4 {
                let t = tp + d - Double(i) * p
                if t < oldest { break }
                s += w * odfAt(t)
                w *= 0.5
            }
            if prior { s *= exp(-0.5 * pow(d / (0.3 * p), 2)) }
            scores[k + steps] = s
        }
        var bi = 0
        for i in 1..<scores.count where scores[i] > scores[bi] { bi = i }
        var off = 0.0
        if bi > 0, bi < scores.count - 1 { off = DSP.parabolicOffset(scores[bi - 1], scores[bi], scores[bi + 1]) }
        let mean = scores.reduce(0, +) / Double(scores.count)
        let contrast = scores[bi] > 1e-9 ? max(0, (scores[bi] - mean) / scores[bi]) : 0
        return (tp + (Double(bi - steps) + off) * hopDur, contrast)
    }

    private func startTracking(bpm: Double) {
        kP = 60 / bpm
        // The initial phase, with all hits of the last 6 s equally (a stray hit
        // doesn't decide): the most recent hit of the best one.
        kTau = bestPhase(period: kP, seconds: params.acfSeconds)
        kN = 0
        c00 = 0.02 * 0.02
        c01 = 0
        c11 = pow(0.01 * kP, 2)
        outliers = 0
        phaseQ = 0.3
        downAcc = [0, 0, 0, 0]
        disagree = 0
        state.tracking = true
        state.lost = false
        lowSince = lastFrameTime
        absentSince = lastFrameTime
        trackLevel = state.levelDb
        publish()
    }

    private func updatePeriod(_ z: Double, sigma: Double) {
        let s = c11 + sigma * sigma
        let k0 = c01 / s, k1 = c11 / s
        let innov = z - kP
        kTau += k0 * innov
        kP += k1 * innov
        let n00 = c00 - k0 * c01, n01 = c01 - k0 * c11, n11 = c11 - k1 * c11
        c00 = n00; c01 = n01; c11 = n11
    }

    /// A long half beat after each predicted hit, it's measured and corrected.
    private func phaseStep() {
        while lastFrameTime >= kTau + kP + 0.35 * kP {
            // Prediction to the next hit (more process noise: rubato and drift).
            kTau += kP
            kN += 1
            c00 = c00 + 2 * c01 + c11 + pow(0.004, 2)
            c01 = c01 + c11
            c11 = c11 + pow(0.008 * kP, 2)
            let m = measureBeat(near: kTau, period: kP, halfRange: 0.3 * kP, prior: true)
            let innov = m.time - kTau
            // How much the hits stand out: the median of the last 4 (maximum at ±2 steps of each)
            // against the mean of that whole stretch. With rhythmic music, several times; with bar
            // noise or voices, below 1 even if a clinking glass lands in the spot.
            var ons: [Double] = []
            for i in 0..<4 {
                var pk = 0.0
                for k in -2...2 { pk = max(pk, odfAt(m.time - Double(i) * kP + Double(k) * hopDur)) }
                ons.append(pk)
            }
            ons.sort()
            let onMed = 0.5 * (ons[1] + ons[2])
            var mean = 0.0
            let span = max(1, Int(4 * kP / hopDur))
            for k in 0..<span { mean += odfAt(m.time - Double(k) * hopDur) }
            mean /= Double(span)
            let sal = onMed / (mean + 1e-9)
            state.salience += (sal - state.salience) * 0.3
            var hit = 0.0
            if abs(innov) < 0.2 * kP, m.contrast > 0.1 {
                let r = pow(0.010 / max(m.contrast, 0.15), 2)
                let s = c00 + r
                let k0 = c00 / s, k1 = c01 / s
                kTau += k0 * innov
                kP += k1 * innov
                let n00 = c00 - k0 * c00, n01 = c01 - k0 * c01, n11 = c11 - k1 * c01
                c00 = n00; c01 = n01; c11 = n11
                outliers = 0
                hit = max(0, min(1, (sal - 2.5) / 2))
            } else {
                outliers += 1
                if outliers >= 4, m.contrast > 0.3 {
                    kTau = m.time
                    c00 = 0.02 * 0.02
                    outliers = 0
                }
            }
            kP = min(60 / params.minBpm * 1.05, max(60 / params.maxBpm / 1.05, kP))
            phaseQ += (hit - phaseQ) * 0.3
            // The "one": kick minus half snare on this hit.
            let center = Double(lowOdf.count - 1) - (lastFrameTime - kTau) / hopDur
            let ci = Int(center.rounded())
            var lo = 0.0, mi = 0.0
            for i in (ci - 3)...(ci + 3) { lo = max(lo, lowOdf[i]); mi = max(mi, midOdf[i]) }
            let pos = ((kN % 4) + 4) % 4
            for k in 0..<4 { downAcc[k] *= 0.97 }
            downAcc[pos] += lo - 0.5 * mi
            // Every 8 hits: do the ones half a beat later fit better? (off-beat). If they win twice
            // in a row by 30 %, it jumps half a beat. Avoids staying on the off-beat
            // after a bad start. Only with LoopGrid silent: if it plays, what leaks past our
            // subtraction (out of phase while pushing) could drag the hit to the off-beat.
            if kN % 8 == 0, state.externalShare > 0.8 {
                let here = combScore(at: kTau, period: kP, seconds: params.acfSeconds)
                let off = combScore(at: kTau - kP / 2, period: kP, seconds: params.acfSeconds)
                offbeatVotes = off > 1.3 * here ? offbeatVotes + 1 : 0
                if offbeatVotes >= 2 {
                    kTau += kP / 2
                    offbeatVotes = 0
                    downAcc = [0, 0, 0, 0]
                }
            }
            publish()
        }
    }

    private func publish() {
        state.bpm = 60 / kP
        state.period = kP
        state.beatTime = kTau
        state.beatIndex = kN
        state.phaseConfidence = phaseQ
        var order = Array(0..<4)
        order.sort { downAcc[$0] > downAcc[$1] }
        state.downbeat = order[0]
        let top = downAcc[order[0]], second = downAcc[order[1]]
        state.downbeatConfidence = top > 1e-9 ? max(0, min(1, (top - second) / top)) : 0
    }

    private func updateConfidence() {
        guard state.tracking else {
            state.confidence += (0 - state.confidence) * 0.05
            return
        }
        let present = state.levelDb > -70
        let share = max(0, min(1, (state.externalShare - 0.08) / 0.15))
        let c = (max(0, tempoQ) * max(0, phaseQ)).squareRoot() * share * (present ? 1 : 0)
        state.confidence += (c - state.confidence) * 0.03
        let t = lastFrameTime
        if state.confidence > 0.3 { lowSince = t }
        // Level at which it locked: if it drops over 9 dB (music stopped), counts as absent.
        if state.confidence > 0.6, state.levelDb > trackLevel - 4 {
            // Rises fast and falls very slowly: it doesn't swallow a sharp drop.
            trackLevel += (state.levelDb - trackLevel) * (state.levelDb > trackLevel ? 0.01 : 0.0005)
        }
        let dropped = state.levelDb < trackLevel - 9
        if present && share > 0.1 && !dropped { absentSince = t }
        // Lost: low confidence for 2 s, or nothing outside for 1.5 s (silence, or only LoopGrid heard).
        if t - lowSince > 2 || t - absentSince > 1.5 {
            state.tracking = false
            state.lost = true
        }
    }
}
