import AVFoundation
import Foundation

/// `impro SESION.json --minutos 20`: the auto impro played without a sound card, at full
/// speed, to an .m4a to listen to in the car, with what it decided and a rough score
/// for each phrase (key, level, saturation, low end).
public enum ImproRender {
    public struct Phrase: Codable, Sendable {
        public var bar: Int
        public var section: String
        public var intensity: Double
        public var tracks: Int
        public var rmsDb: Double
        public var peakDb: Double
        /// Sounding key versus the session's (same or relative).
        public var key: String
        public var keyMatch: Bool
        /// Share of the energy below 200 Hz.
        public var lowShare: Double
        public var clipped: Int
        public var score: Int
        public var notes: [String]
    }

    public struct Report: Codable, Sendable {
        public var session: String
        public var seed: UInt64
        public var bpm: Double
        public var key: String
        public var minutes: Double
        public var audio: String
        public var renderSeconds: Double
        public var score: Int
        public var phrases: [Phrase]
        public var events: [Improviser.Event]
    }

    public static func run(file: SessionController.File, name: String, minutes: Double, seed: UInt64, out: URL,
                           sampleRate sr: Double = 48000, memory: ImproMemory = ImproMemory(),
                           configure: (Improviser) -> Void = { _ in }) throws -> Report {
        let t0 = Date()
        let mixer = Mixer(sampleRate: sr, bpm: file.bpm)
        let session = SessionController(mixer: mixer, synchronous: true)
        session.useCache = true
        session.restore(file)
        var clipped = 0
        session.onEvent = { if case .stats(let s) = $0 { clipped += s.clippedSamples } }
        let impro = Improviser(session: session, seed: seed, memory: memory)
        configure(impro)

        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sr,
                                       AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000]
        try? FileManager.default.removeItem(at: out)
        let audio = try AVAudioFile(forWriting: out, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let block = 480
        guard let pcm = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(block)) else {
            throw AudioIOError.cannotAllocate
        }

        let total = Int(minutes * 60 * sr)
        let framesPerBeat = sr * 60 / file.bpm
        let phraseFrames = Int(framesPerBeat * 4 * Double(impro.barsPerPhrase))
        let target = MusicalKey.parse(file.key)
        var beat = 0
        var phrases: [Phrase] = []
        var mono = [Float](), sum = 0.0, peak: Float = 0, low = 0.0, lp: Float = 0
        let a = Float(1 - exp(-2 * Double.pi * 200 / sr))
        var phraseStart = 0, clippedAtStart = 0, sectionAtStart = impro.section.rawValue, intensityAtStart = impro.intensity
        var tracksAtStart = 0

        func closePhrase(bar: Int) {
            guard !mono.isEmpty else { return }
            let n = Double(mono.count)
            let rms = (sum / n).squareRoot()
            let rmsDb = 20 * log10(rms + 1e-9)
            let est = KeyDetector.detect(mono, sampleRate: sr)
            var match = true, neighbour = false
            if let k = target, est.key != k {
                // The relative (C major / A minor) counts as the same key; the fourth and the
                // fifth (or those of its relative) are neighbors: with few tracks, the detector mixes them up.
                let relativeTonic = k.mode == .major ? (k.tonic + 9) % 12 : (k.tonic + 3) % 12
                match = est.key.mode != k.mode && est.key.tonic == relativeTonic
                let d1 = (est.key.tonic - k.tonic + 12) % 12, d2 = (est.key.tonic - relativeTonic + 12) % 12
                neighbour = !match && [5, 7].contains(d1) || [5, 7].contains(d2)
            }
            let lowShare = low / max(sum, 1e-12)
            let clip = clipped - clippedAtStart
            var score = 100
            var notes: [String] = []
            if !match && est.tonalness > 0.3 {
                score -= neighbour ? 10 : 30
                notes.append("sounds in \(est.key.short)\(neighbour ? " (neighbor of" : ", not in") \(file.key)\(neighbour ? ")" : "")")
            }
            if rmsDb < -32 { score -= 20; notes.append("very quiet") }
            if clip > 0 { score -= min(30, clip / 200); notes.append("\(clip) samples clipping") }
            if lowShare > 0.65 { score -= 10; notes.append("too much low end") }
            if lowShare < 0.04 && tracksAtStart > 1 { score -= 10; notes.append("no low end") }
            phrases.append(Phrase(bar: bar, section: sectionAtStart, intensity: intensityAtStart, tracks: tracksAtStart,
                                  rmsDb: (rmsDb * 10).rounded() / 10, peakDb: (20 * log10(Double(peak) + 1e-9) * 10).rounded() / 10,
                                  key: est.key.short, keyMatch: match, lowShare: (lowShare * 100).rounded() / 100,
                                  clipped: clip, score: max(0, score), notes: notes))
            mono.removeAll(keepingCapacity: true)
            sum = 0; peak = 0; low = 0
        }

        var f = 0
        while f < total {
            while Double(f) >= Double(beat) * framesPerBeat {
                impro.tick(beat: beat)
                beat += 1
            }
            let n = min(block, total - f)
            pcm.frameLength = AVAudioFrameCount(n)
            let l = pcm.floatChannelData![0], r = pcm.floatChannelData![1]
            mixer.render(frames: n, left: l, right: r)
            session.pump()
            for i in 0..<n {
                let m = (l[i] + r[i]) / 2
                mono.append(m)
                sum += Double(m * m)
                peak = max(peak, abs(l[i]), abs(r[i]))
                lp += a * (m - lp)
                low += Double(lp * lp)
            }
            // 1.5 dB of headroom before AAC: the limiter leaves the mix just below 0 dBFS
            // and the encoder overshoots by a few tenths on the peaks.
            for i in 0..<n { l[i] *= 0.84; r[i] *= 0.84 }
            try audio.write(from: pcm)
            f += n
            if f - phraseStart >= phraseFrames {
                closePhrase(bar: phraseStart / Int(framesPerBeat * 4))
                phraseStart = f
                clippedAtStart = clipped
                sectionAtStart = impro.section.rawValue
                intensityAtStart = impro.intensity
                tracksAtStart = impro.active.compactMap { $0 }.count
            }
            if f == block { tracksAtStart = impro.active.compactMap { $0 }.count }
        }
        closePhrase(bar: phraseStart / Int(framesPerBeat * 4))
        let score = phrases.isEmpty ? 0 : phrases.map(\.score).reduce(0, +) / phrases.count
        return Report(session: name, seed: seed, bpm: file.bpm, key: file.key, minutes: minutes, audio: out.path,
                      renderSeconds: (Date().timeIntervalSince(t0) * 10).rounded() / 10, score: score,
                      phrases: phrases, events: impro.events)
    }

    /// Report to read: the score, and phrase by phrase what was playing and what failed.
    public static func markdown(_ r: Report) -> String {
        var lines = ["# Auto impro: \(r.session) (seed \(r.seed))", "",
                     "- Audio: `\(r.audio)` (\(r.minutes) min at \(r.bpm) BPM in \(r.key)); made in \(r.renderSeconds) s.",
                     "- Average score of the phrases (a rough guide): **\(r.score)/100**. It loses points if the mix sounds in another key, "
                         + "if it is very quiet, if it clips or if there is too much or too little low end.",
                     "", "| bar | section | intensity | tracks | level | key | lows | score | notes |",
                     "|---|---|---|---|---|---|---|---|---|"]
        for p in r.phrases {
            lines.append("| \(p.bar + 1) | \(p.section) | \(Int(p.intensity * 100))% | \(p.tracks) | \(p.rmsDb) dB | "
                         + "\(p.key)\(p.keyMatch ? "" : " ✗") | \(Int(p.lowShare * 100))% | \(p.score) | \(p.notes.joined(separator: "; ")) |")
        }
        lines += ["", "## Decisions", ""]
        for e in r.events where e.bar >= 0 {
            lines.append("- bar \(e.bar + 1) · \(e.section) \(Int(e.intensity * 100))% · \(e.kind): \(e.detail)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
