import Foundation
import LoopGridRemote

/// The effects of each track. One per slot, three slots per track, in series.
///
/// Each effect has a single knob, "amount" (0...1): 0 is as if it weren't there. So each
/// Launch Control knob drives a whole effect without menus.
public enum EffectKind: Int, Codable, CaseIterable, Sendable {
    case none = 0, filter, delay, reverb, distortion, chorus
    case highpass, phaser, flanger, tremolo, autopan, gate, bitcrusher, compressor, ringmod, width

    /// Name and color come from the catalog shared with the iPad (`EffectCatalog`).
    public var title: String { EffectCatalog.title(rawValue) }
    public var short: String { EffectCatalog.entry(rawValue)?.short ?? "-" }
    public var hue: Double { EffectCatalog.hue(rawValue) }

    /// The ones that can be chosen (without "none"), in catalog order.
    public static var selectable: [EffectKind] { EffectCatalog.all.compactMap { EffectKind(rawValue: $0.id) } }
}

public struct EffectSetting: Codable, Equatable, Sendable {
    public var kind: EffectKind
    public var amount: Double
    /// Off: the mixer treats it as a knob at zero, but the knob value is kept.
    public var on = true

    public init(kind: EffectKind, amount: Double = 0, on: Bool = true) {
        self.kind = kind
        self.amount = amount
        self.on = on
    }

    /// The knob value that reaches the audio.
    public var effectiveAmount: Double { on ? amount : 0 }

    enum CodingKeys: String, CodingKey { case kind, amount, on }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(EffectKind.self, forKey: .kind)
        amount = try c.decode(Double.self, forKey: .amount)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? true // older sessions: on
    }

    /// The three slots each track starts with: filter, delay and reverb, at zero.
    public static let defaults: [EffectSetting] = [.init(kind: .filter), .init(kind: .delay), .init(kind: .reverb)]
}

/// An effect on the audio thread: all memory is allocated on creation, none while processing.
final class EffectUnit {
    private let sr: Float
    private(set) var kind: EffectKind = .none
    private var target: Float = 0
    private var amount: Float = 0

    // Delay: 2 s line per channel (ping-pong) with a low-pass in the feedback.
    private let delayMax: Int
    private let dl: UnsafeMutablePointer<Float>
    private let dr: UnsafeMutablePointer<Float>
    private var dPos = 0
    private var dLP: (Float, Float) = (0, 0)

    // Filter: trapezoidal topology SVF (stable even if the cutoff moves fast).
    private var ic1: (Float, Float) = (0, 0)
    private var ic2: (Float, Float) = (0, 0)

    // Reverb: reduced Freeverb (4 combs + 2 all-passes per channel).
    private var combs: [Comb] = []
    private var allpasses: [Allpass] = []

    // Chorus: 50 ms line and an LFO.
    private let chMax: Int
    private let cl: UnsafeMutablePointer<Float>
    private let cr: UnsafeMutablePointer<Float>
    private var cPos = 0
    private var lfo: Float = 0

    // Phaser: 4 first-order all-passes per channel and feedback.
    private var apX = [Float](repeating: 0, count: 8)
    private var apY = [Float](repeating: 0, count: 8)
    private var phFb: (Float, Float) = (0, 0)
    // Bitcrusher: held sample.
    private var hold: (Float, Float) = (0, 0)
    private var holdCount: Float = 0
    // Compressor: envelope in dB of reduction.
    private var env: Float = 0
    // Ring mod: carrier phase.
    private var carrier: Float = 0
    // Gate: smoothed gain (no clicks on the cuts).
    private var gateGain: Float = 1

    init(sampleRate: Double) {
        sr = Float(sampleRate)
        delayMax = Int(2 * sampleRate)
        dl = .allocate(capacity: delayMax)
        dr = .allocate(capacity: delayMax)
        dl.initialize(repeating: 0, count: delayMax)
        dr.initialize(repeating: 0, count: delayMax)
        chMax = Int(0.05 * sampleRate)
        cl = .allocate(capacity: chMax)
        cr = .allocate(capacity: chMax)
        cl.initialize(repeating: 0, count: chMax)
        cr.initialize(repeating: 0, count: chMax)
        let scale = sampleRate / 44100
        for (i, len) in [1116, 1188, 1277, 1356].enumerated() {
            combs.append(Comb(Int(Double(len) * scale)))
            combs.append(Comb(Int(Double(len + 23) * scale)))
            _ = i
        }
        for len in [556, 441] {
            allpasses.append(Allpass(Int(Double(len) * scale)))
            allpasses.append(Allpass(Int(Double(len + 23) * scale)))
        }
    }

    deinit {
        dl.deallocate(); dr.deallocate(); cl.deallocate(); cr.deallocate()
    }

    func set(kind newKind: EffectKind) {
        guard newKind != kind else { return }
        kind = newKind
        reset()
    }

    func set(amount a: Float) { target = min(1, max(0, a)) }

    func reset() {
        dl.update(repeating: 0, count: delayMax)
        dr.update(repeating: 0, count: delayMax)
        cl.update(repeating: 0, count: chMax)
        cr.update(repeating: 0, count: chMax)
        dLP = (0, 0); ic1 = (0, 0); ic2 = (0, 0); lfo = 0
        for i in 0..<8 { apX[i] = 0; apY[i] = 0 }
        phFb = (0, 0); hold = (0, 0); holdCount = 0; env = 0; carrier = 0; gateGain = 1
        combs.forEach { $0.clear() }
        allpasses.forEach { $0.clear() }
        amount = 0
    }

    /// Processes in place. `bpm` and `beat` (position at block start) for the synced stuff.
    func process(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, bpm: Double, beat: Double = 0) {
        guard kind != .none, amount > 0 || target > 0 else { return }
        // Coming back in after being at zero (unprocessed): the filters kept the state from the
        // last time, which has nothing to do with what now plays and clicked on re-engaging.
        if amount == 0 { ic1 = (0, 0); ic2 = (0, 0); phFb = (0, 0); for i in 0..<8 { apX[i] = 0; apY[i] = 0 } }
        // Linear ramp of the knob across the block: no audible steps.
        let start = amount, step = (target - amount) / Float(n)
        amount = target
        switch kind {
        case .none: return
        case .filter: filter(L, R, n, start, step)
        case .delay: delay(L, R, n, start, step, bpm: bpm)
        case .reverb: reverb(L, R, n, start, step)
        case .distortion: distortion(L, R, n, start, step)
        case .chorus: chorus(L, R, n, start, step)
        case .highpass: highpass(L, R, n, start, step)
        case .phaser: phaser(L, R, n, start, step)
        case .flanger: flanger(L, R, n, start, step)
        case .tremolo: rhythmic(L, R, n, start, step, bpm: bpm, beat: beat, mode: 0)
        case .autopan: rhythmic(L, R, n, start, step, bpm: bpm, beat: beat, mode: 1)
        case .gate: rhythmic(L, R, n, start, step, bpm: bpm, beat: beat, mode: 2)
        case .bitcrusher: bitcrusher(L, R, n, start, step)
        case .compressor: compressor(L, R, n, start, step)
        case .ringmod: ringmod(L, R, n, start, step)
        case .width: width(L, R, n, start, step)
        }
    }

    /// High-pass: from 20 Hz (a = 0) to 2 kHz (a = 1), same SVF as the filter.
    private func highpass(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        let k: Float = 1 / 0.8
        for i in 0..<n {
            let fc = 20 * powf(100, a)
            let g = tanf(.pi * fc / sr)
            let a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2
            for c in 0..<2 {
                let x = c == 0 ? L[i] : R[i]
                var s1 = c == 0 ? ic1.0 : ic1.1, s2 = c == 0 ? ic2.0 : ic2.1
                let v3 = x - s2
                let v1 = a1 * s1 + a2 * v3
                let v2 = s2 + a2 * s1 + a3 * v3
                s1 = 2 * v1 - s1
                s2 = 2 * v2 - s2
                let hp = x - k * v1 - v2
                if c == 0 { ic1.0 = s1; ic2.0 = s2; L[i] = hp } else { ic1.1 = s1; ic2.1 = s2; R[i] = hp }
            }
            a += da
        }
    }

    /// 4-stage phaser with a slow LFO (0.4 Hz); the knob is depth and feedback.
    private func phaser(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        let rate: Float = 0.4 / sr
        for i in 0..<n {
            for c in 0..<2 {
                let ph = lfo + (c == 0 ? 0 : 0.25)
                let fc = 300 + 2700 * (0.5 + 0.5 * sinf(2 * .pi * ph))
                let t = tanf(.pi * fc / sr)
                let g = (t - 1) / (t + 1)
                let x = c == 0 ? L[i] : R[i]
                var y = x + (c == 0 ? phFb.0 : phFb.1) * 0.6 * a
                for st in 0..<4 {
                    let j = c * 4 + st
                    let out = g * y + apX[j] - g * apY[j]
                    apX[j] = y
                    apY[j] = out
                    y = out
                }
                if c == 0 { phFb.0 = y } else { phFb.1 = y }
                let mix = 0.5 * a
                if c == 0 { L[i] = x * (1 - mix) + y * mix } else { R[i] = x * (1 - mix) + y * mix }
            }
            lfo += rate
            if lfo >= 1 { lfo -= 1 }
            a += da
        }
    }

    /// Flanger: 0.5 to 5 ms delay with a 0.25 Hz LFO and feedback.
    private func flanger(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        let rate: Float = 0.25 / sr
        for i in 0..<n {
            let dL = (0.0005 + 0.0045 * (0.5 + 0.5 * sinf(2 * .pi * lfo))) * sr
            let dR = (0.0005 + 0.0045 * (0.5 + 0.5 * sinf(2 * .pi * (lfo + 0.25)))) * sr
            let wl = read(cl, chMax, Float(cPos) - dL)
            let wr = read(cr, chMax, Float(cPos) - dR)
            let fb = 0.65 * a
            cl[cPos] = L[i] + wl * fb
            cr[cPos] = R[i] + wr * fb
            L[i] = L[i] * (1 - 0.35 * a) + wl * 0.6 * a
            R[i] = R[i] * (1 - 0.35 * a) + wr * 0.6 * a
            cPos = (cPos + 1) % chMax
            lfo += rate
            if lfo >= 1 { lfo -= 1 }
            a += da
        }
    }

    /// Tempo-synced: 0 = tremolo (eighths), 1 = autopan (every 2 beats), 2 = gate (sixteenths).
    private func rhythmic(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float,
                          bpm: Double, beat: Double, mode: Int) {
        var a = a0
        let bpf = bpm / 60 / Double(sr)
        let smooth: Float = 1 - expf(-1 / (0.002 * sr))
        for i in 0..<n {
            let b = beat + Double(i) * bpf
            switch mode {
            case 0:
                let ph = Float((b * 2).truncatingRemainder(dividingBy: 1))
                let g = 1 - a * (0.5 - 0.5 * cosf(2 * .pi * ph))
                L[i] *= g
                R[i] *= g
            case 1:
                let ph = Float((b / 2).truncatingRemainder(dividingBy: 1))
                let pan = a * sinf(2 * .pi * ph) // -1 left, 1 right
                L[i] *= min(1, 1 - pan)
                R[i] *= min(1, 1 + pan)
            default:
                let step = Int(b * 4) % 2 // sixteenths: plays, silent, plays...
                let target: Float = step == 0 ? 1 : 1 - a
                gateGain += (target - gateGain) * smooth
                L[i] *= gateGain
                R[i] *= gateGain
            }
            a += da
        }
    }

    /// Bitcrusher: from 16 bits to 4 and from every sample to one in 24.
    private func bitcrusher(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        for i in 0..<n {
            let factor = 1 + 23 * a * a
            holdCount += 1
            if holdCount >= factor {
                holdCount -= factor
                let levels = powf(2, 16 - 12 * a)
                hold = ((L[i] * levels).rounded() / levels, (R[i] * levels).rounded() / levels)
            }
            L[i] += a * (hold.0 - L[i])
            R[i] += a * (hold.1 - R[i])
            a += da
        }
    }

    /// One-knob compressor: threshold goes down to -30 dB, ratio 8:1, makeup gain.
    private func compressor(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        // Instant attack, smooth release. With an attack of a few ms the start of each hit
        // passed unreduced and with makeup gain on top: the peak rose (+7 dB of crest).
        let release = expf(-1 / (0.03 * sr))
        for i in 0..<n {
            let level = max(abs(L[i]), abs(R[i]))
            let db = 20 * log10f(max(level, 1e-6))
            let threshold = -30 * a
            let over = max(0, db - threshold)
            let reduce = over * 0.875 // 8:1
            env = reduce > env ? reduce : release * env + (1 - release) * reduce
            let makeup = 30 * a * 0.875 * 0.5
            let g = powf(10, (makeup - env) / 20)
            L[i] *= g
            R[i] *= g
            a += da
        }
    }

    /// Ring mod: carrier from 80 Hz to 1.6 kHz; mix up to 100 % in the first half of the knob.
    private func ringmod(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        for i in 0..<n {
            let f = 80 * powf(20, a)
            let m = sinf(2 * .pi * carrier)
            let mix = min(1, 2 * a)
            L[i] = L[i] * (1 - mix) + L[i] * m * mix
            R[i] = R[i] * (1 - mix) + R[i] * m * mix
            carrier += f / sr
            if carrier >= 1 { carrier -= 1 }
            a += da
        }
    }

    /// Stereo width: raises the side part (what isn't common to both channels).
    private func width(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        for i in 0..<n {
            let mid = 0.5 * (L[i] + R[i]), side = 0.5 * (L[i] - R[i]) * (1 + 1.5 * a)
            let norm = 1 / (1 + 0.3 * a)
            L[i] = (mid + side) * norm
            R[i] = (mid - side) * norm
            a += da
        }
    }

    // MARK: - Effects

    private func filter(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        // Cutoff from 20 kHz (a = 0) to 200 Hz (a = 1), on a logarithmic scale. Gentle Q.
        var a = a0
        let k: Float = 1 / 0.9
        for i in 0..<n {
            let fc = 20_000 * powf(0.01, a)
            let g = tanf(.pi * min(fc, sr * 0.45) / sr)
            let a1 = 1 / (1 + g * (g + k)), a2 = g * a1, a3 = g * a2
            for c in 0..<2 {
                let x = c == 0 ? L[i] : R[i]
                var s1 = c == 0 ? ic1.0 : ic1.1, s2 = c == 0 ? ic2.0 : ic2.1
                let v3 = x - s2
                let v1 = a1 * s1 + a2 * v3
                let v2 = s2 + a2 * s1 + a3 * v3
                s1 = 2 * v1 - s1
                s2 = 2 * v2 - s2
                if c == 0 { ic1.0 = s1; ic2.0 = s2; L[i] = v2 } else { ic1.1 = s1; ic2.1 = s2; R[i] = v2 }
            }
            a += da
        }
    }

    private func delay(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float,
                       bpm: Double) {
        // Dotted eighth (3/4 of a beat) at tempo; left-right bounce.
        let time = min(delayMax - 1, max(1, Int(0.75 * 60 / bpm * Double(sr))))
        var a = a0
        let lp: Float = 0.35
        for i in 0..<n {
            let readPos = (dPos - time + delayMax) % delayMax
            let el = dl[readPos], er = dr[readPos]
            let fb = 0.3 + 0.45 * a
            dLP.0 += lp * (el - dLP.0)
            dLP.1 += lp * (er - dLP.1)
            let inL = L[i], inR = R[i]
            dl[dPos] = 0.5 * (inL + inR) * a + dLP.1 * fb // enters on the left, bounces from the right
            dr[dPos] = dLP.0 * fb
            L[i] = inL + el * 0.8 * a
            R[i] = inR + er * 0.8 * a
            dPos = (dPos + 1) % delayMax
            a += da
        }
    }

    private func reverb(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        for i in 0..<n {
            let input = (L[i] + R[i]) * 0.05
            var wl: Float = 0, wr: Float = 0
            for j in stride(from: 0, to: combs.count, by: 2) {
                wl += combs[j].process(input)
                wr += combs[j + 1].process(input)
            }
            for j in stride(from: 0, to: allpasses.count, by: 2) {
                wl = allpasses[j].process(wl)
                wr = allpasses[j + 1].process(wr)
            }
            L[i] += wl * a * 1.6
            R[i] += wr * a * 1.6
            a += da
        }
    }

    private func distortion(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        for i in 0..<n {
            let g = 1 + 24 * a
            let norm = 1 / tanhf(g)
            let yl = tanhf(g * L[i]) * norm * (1 - 0.35 * a)
            let yr = tanhf(g * R[i]) * norm * (1 - 0.35 * a)
            L[i] += a * (yl - L[i])
            R[i] += a * (yr - R[i])
            a += da
        }
    }

    private func chorus(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, _ a0: Float, _ da: Float) {
        var a = a0
        let rate: Float = 0.6 / sr
        let base: Float = 0.012 * sr, depth: Float = 0.004 * sr
        for i in 0..<n {
            cl[cPos] = L[i]
            cr[cPos] = R[i]
            let dLeft = base + depth * sinf(2 * .pi * lfo)
            let dRight = base + depth * sinf(2 * .pi * (lfo + 0.25))
            let wl = read(cl, chMax, Float(cPos) - dLeft)
            let wr = read(cr, chMax, Float(cPos) - dRight)
            L[i] = L[i] * (1 - 0.3 * a) + wl * 0.6 * a
            R[i] = R[i] * (1 - 0.3 * a) + wr * 0.6 * a
            cPos = (cPos + 1) % chMax
            lfo += rate
            if lfo >= 1 { lfo -= 1 }
            a += da
        }
    }

    @inline(__always) private func read(_ buf: UnsafeMutablePointer<Float>, _ len: Int, _ pos: Float) -> Float {
        var p = pos
        while p < 0 { p += Float(len) }
        let i0 = Int(p) % len, i1 = (i0 + 1) % len
        let f = p - Float(Int(p))
        return buf[i0] + (buf[i1] - buf[i0]) * f
    }

    final class Comb {
        let buf: UnsafeMutablePointer<Float>
        let len: Int
        var pos = 0
        var store: Float = 0
        init(_ len: Int) {
            self.len = max(1, len)
            buf = .allocate(capacity: self.len)
            buf.initialize(repeating: 0, count: self.len)
        }
        deinit { buf.deallocate() }
        func clear() { buf.update(repeating: 0, count: len); store = 0 }
        @inline(__always) func process(_ x: Float) -> Float {
            let y = buf[pos]
            store = y * 0.8 + store * 0.2 // high-frequency damping
            buf[pos] = x + store * 0.86
            pos += 1
            if pos == len { pos = 0 }
            return y
        }
    }

    final class Allpass {
        let buf: UnsafeMutablePointer<Float>
        let len: Int
        var pos = 0
        init(_ len: Int) {
            self.len = max(1, len)
            buf = .allocate(capacity: self.len)
            buf.initialize(repeating: 0, count: self.len)
        }
        deinit { buf.deallocate() }
        func clear() { buf.update(repeating: 0, count: len) }
        @inline(__always) func process(_ x: Float) -> Float {
            let b = buf[pos]
            let y = -x + b
            buf[pos] = x + b * 0.5
            pos += 1
            if pos == len { pos = 0 }
            return y
        }
    }
}
