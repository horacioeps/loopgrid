import AVFoundation
import Foundation
import LoopGridRemote

/// Kits of the PADS page. Each kit is a folder with `kit.json` and its samples, taken
/// from an Ableton Drum Rack by `scripts/kits_from_ableton.py`:
///
///     ~/Music/LoopGrid/Kits/808 Core Kit/kit.json
///     ~/Music/LoopGrid/Kits/808 Core Kit/00 Kick 808 Tone1.wav …
///
/// On the iPad/iPhone (Standalone mode) the folder is Autónomo/Kits, copied from the Mac.
/// «Sintético» has no files: it is computed on loading (works with nothing copied and in tests).
public struct DrumKitFile: Codable, Equatable, Sendable {
    public var name: String
    public var source: String?
    public var pads: [Pad?]

    public struct Pad: Codable, Equatable, Sendable {
        public var name: String
        /// Relative to the kit folder (or absolute path).
        public var file: String
        public var choke: Int?
        /// Simpler trim, in file frames (0 = no trim).
        public var start: Int?
        public var end: Int?
        /// Drum Sampler trim, as a fraction of the file.
        public var startFrac: Double?
        public var lenFrac: Double?
        public var semis: Int?
        /// Linear gain.
        public var gain: Double?

        public init(name: String, file: String, choke: Int? = nil) {
            self.name = name
            self.file = file
            self.choke = choke
        }
    }
}

public enum DrumKits {
    public static let synthName = "Synthetic"
    /// Older sessions and settings have it in Spanish.
    static func current(_ name: String) -> String { name == "Sintético" ? synthName : name }
    public static let slicePrefix = "Slices: "

    /// Kits folder. The iPad changes it to its own on starting Standalone mode.
    nonisolated(unsafe) public static var directory: URL = {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Kits", isDirectory: true)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Autónomo/Kits", isDirectory: true)
        #endif
    }()

    /// «Sintético» and the kits in the folder, in alphabetical order.
    public static func names() -> [String] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let found = dirs.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("kit.json").path) }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [synthName] + found
    }

    public static func kitURL(_ name: String) -> URL { directory.appendingPathComponent(name, isDirectory: true) }

    public static func file(_ name: String) -> DrumKitFile? {
        guard let data = try? Data(contentsOf: kitURL(name).appendingPathComponent("kit.json")) else { return nil }
        return try? JSONDecoder().decode(DrumKitFile.self, from: data)
    }

    /// Reads a kit and gets it ready for the audio thread (off the main thread: reads files).
    public static func load(_ name: String, sampleRate sr: Double) throws -> DrumKitBuffer {
        if name == synthName { return synth(sampleRate: sr) }
        guard let kit = file(name) else { throw AudioIOError.conversionFailed("there is no kit “\(name)”") }
        let folder = kitURL(name)
        var buffers = [StereoBuffer?](repeating: nil, count: DrumCatalog.padCount)
        var names = [String](repeating: "", count: DrumCatalog.padCount)
        var chokes = [Int](repeating: 0, count: DrumCatalog.padCount)
        var semis = [Int](repeating: 0, count: DrumCatalog.padCount)
        var gains = [Float](repeating: 1, count: DrumCatalog.padCount)
        var cache: [String: StereoBuffer] = [:]
        for (i, pad) in kit.pads.prefix(DrumCatalog.padCount).enumerated() {
            guard let pad else { continue }
            let url = pad.file.hasPrefix("/") ? URL(fileURLWithPath: pad.file) : folder.appendingPathComponent(pad.file)
            do {
                // A break sliced into 16 pads is a single file: read once.
                let whole: StereoBuffer
                if let c = cache[url.path] { whole = c } else {
                    let file = try AudioIO.load(url: url, targetRate: sr)
                    cache[url.path] = file
                    whole = file
                }
                let fileRate = (try? AudioIO.fileSampleRate(url)) ?? sr
                var from = 0, to = whole.frames
                if let s = pad.start, s > 0 { from = Int(Double(s) * sr / fileRate) }
                if let e = pad.end, e > 0 { to = min(to, Int(Double(e) * sr / fileRate)) }
                if let f = pad.startFrac, f > 0 { from = Int(f * Double(whole.frames)) }
                if let l = pad.lenFrac, l < 1 { to = min(to, from + Int(l * Double(whole.frames))) }
                from = max(0, min(from, whole.frames - 1))
                to = max(from + 1, min(to, whole.frames))
                var b = whole.slice(from..<to)
                trimSilence(&b)
                fadeEdges(&b, fadeIn: from > 0 ? 0.001 : 0, fadeOut: to < whole.frames ? 0.004 : 0.001)
                buffers[i] = b
                names[i] = pad.name
                chokes[i] = pad.choke ?? 0
                semis[i] = max(-48, min(48, pad.semis ?? 0))
                gains[i] = Float(pad.gain ?? 1)
            } catch {
                trace("warn", "kit pad without audio", ["kit": name, "pad": i, "file": pad.file, "error": "\(error)"])
            }
        }
        return DrumKitBuffer(name: name, buffers: buffers, names: names, chokes: chokes, semis: semis, gains: gains)
    }

    /// The 16 equal slices of a loop already fitted to tempo: pad 0 is the start. All in
    /// the same choke group, so played in order they sound like the loop.
    public static func slices(of clip: ClipBuffer, name: String, sampleRate sr: Double) -> DrumKitBuffer {
        let n = DrumCatalog.padCount
        var buffers = [StereoBuffer?](repeating: nil, count: n)
        let per = clip.frames / n
        for i in 0..<n {
            let a = i * per, b = i == n - 1 ? clip.frames : (i + 1) * per
            var buf = StereoBuffer(frames: b - a, sampleRate: sr)
            for k in 0..<(b - a) {
                buf.left[k] = clip.left[a + k]
                buf.right[k] = clip.right[a + k]
            }
            fadeEdges(&buf, fadeIn: 0.0015, fadeOut: 0.004)
            buffers[i] = buf
        }
        let names = (0..<n).map { "Slice \($0 + 1)" }
        return DrumKitBuffer(name: slicePrefix + name, buffers: buffers, names: names,
                             chokes: Array(repeating: 1, count: n), semis: Array(repeating: 0, count: n),
                             gains: Array(repeating: 1, count: n), pitched: false)
    }

    /// Removes the leading silence (some samples carry a few ms before the hit): with
    /// fingers, any delay is noticeable.
    static func trimSilence(_ b: inout StereoBuffer) {
        let peak = max(b.left.map(abs).max() ?? 0, b.right.map(abs).max() ?? 0)
        guard peak > 0 else { return }
        let threshold = peak * 0.003 // -50 dB from the peak
        var first = 0
        while first < b.frames - 1, abs(b.left[first]) < threshold, abs(b.right[first]) < threshold { first += 1 }
        let back = Int(0.0005 * b.sampleRate)
        first = max(0, first - back)
        if first > 0 { b = b.slice(first..<b.frames) }
    }

    static func fadeEdges(_ b: inout StereoBuffer, fadeIn: Double, fadeOut: Double) {
        let fi = min(b.frames / 2, Int(fadeIn * b.sampleRate)), fo = min(b.frames / 2, Int(fadeOut * b.sampleRate))
        for i in 0..<fi {
            let g = Float(i) / Float(fi)
            b.left[i] *= g
            b.right[i] *= g
        }
        for i in 0..<fo {
            let g = Float(i) / Float(fo)
            b.left[b.frames - 1 - i] *= g
            b.right[b.frames - 1 - i] *= g
        }
    }

    // MARK: - Synthetic

    /// 16 computed sounds, with the same layout as an Ableton Drum Rack (GM):
    /// kick at bottom left, snare, claps, hi-hats…
    public static func synth(sampleRate sr: Double) -> DrumKitBuffer {
        var rng = Synth.RNG(state: 7)
        func make(_ seconds: Double, _ f: (Double, inout Synth.RNG) -> Double) -> StereoBuffer {
            let n = Int(seconds * sr)
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n { out[i] = Float(f(Double(i) / sr, &rng)) }
            var b = StereoBuffer(left: out, right: out, sampleRate: sr)
            fadeEdges(&b, fadeIn: 0.0005, fadeOut: 0.003)
            return b
        }
        func noise(_ r: inout Synth.RNG) -> Double { Double(r.next()) }
        // "Bright" noise: difference of two samples (crude high-pass).
        var prev = 0.0
        func bright(_ r: inout Synth.RNG) -> Double { let n = noise(&r); let o = n - prev; prev = n; return o * 0.5 }
        func sweep(_ t: Double, from f0: Double, to f1: Double, rate: Double) -> Double {
            // Integrated phase of a frequency falling exponentially from f0 to f1.
            2 * .pi * (f1 * t + (f0 - f1) * (1 - exp(-t * rate)) / rate)
        }
        let kick = make(0.45) { t, _ in sin(sweep(t, from: 160, to: 48, rate: 28)) * exp(-t * 7) * 0.95 }
        let rim = make(0.06) { t, r in (sin(2 * .pi * 1700 * t) * 0.6 + noise(&r) * 0.3) * exp(-t * 90) }
        let snare = make(0.25) { t, r in (sin(sweep(t, from: 260, to: 180, rate: 40)) * 0.45 * exp(-t * 30) + noise(&r) * 0.55 * exp(-t * 16)) }
        let clap = make(0.3) { t, r in
            let bursts = [0.0, 0.011, 0.022, 0.034]
            var e = 0.0
            for b in bursts where t >= b { e += exp(-(t - b) * (b == 0.034 ? 14 : 180)) }
            return bright(&r) * min(1, e) * 1.1
        }
        func tom(_ f: Double) -> StereoBuffer { make(0.4) { t, _ in sin(sweep(t, from: f * 1.6, to: f, rate: 18)) * exp(-t * 8) * 0.8 } }
        let hatClosed = make(0.07) { t, r in bright(&r) * exp(-t * 70) * 0.9 }
        let hatOpen = make(0.45) { t, r in bright(&r) * exp(-t * 7) * 0.7 }
        let shaker = make(0.12) { t, r in bright(&r) * sin(.pi * min(1, t / 0.12)) * 0.6 }
        let cowbell = make(0.3) { t, _ in
            let sq = { (f: Double) in sin(2 * .pi * f * t) > 0 ? 1.0 : -1.0 }
            return (sq(587) + sq(845)) * 0.18 * exp(-t * 12)
        }
        let clave = make(0.08) { t, _ in sin(2 * .pi * 2500 * t) * exp(-t * 60) * 0.7 }
        let crash = make(1.4) { t, r in bright(&r) * exp(-t * 2.6) * 0.6 }
        let ride = make(1.0) { t, r in (bright(&r) * 0.35 + sin(2 * .pi * 3150 * t) * 0.12) * exp(-t * 3.2) }
        let conga = make(0.3) { t, _ in sin(sweep(t, from: 420, to: 330, rate: 30)) * exp(-t * 14) * 0.7 }
        let buffers: [StereoBuffer?] = [kick, rim, snare, clap, conga, tom(90), hatClosed, tom(120),
                                        tom(150), shaker, hatOpen, tom(190), cowbell, crash, clave, ride]
        let names = ["Kick", "Rim", "Snare", "Clap", "Conga", "Floor tom", "Closed hi-hat", "Low tom",
                     "Mid tom", "Shaker", "Open hi-hat", "High tom", "Cowbell", "Crash", "Claves", "Ride"]
        var chokes = [Int](repeating: 0, count: 16)
        chokes[6] = 1
        chokes[10] = 1
        return DrumKitBuffer(name: synthName, buffers: buffers, names: names, chokes: chokes,
                             semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16))
    }
}

extension AudioIO {
    /// Sample rate of a file (to convert the Simpler trim to ours).
    static func fileSampleRate(_ url: URL) throws -> Double {
        try AVAudioFile(forReading: url).fileFormat.sampleRate
    }
}

/// A kit ready for the audio thread: 16 read-only pads. Immutable.
public final class DrumKitBuffer: @unchecked Sendable {
    public let name: String
    public let pads: [ClipBuffer?]
    public let names: [String]
    public let chokes: [Int]
    /// Each pad's own transposition (the Drum Rack's), in semitones.
    public let semis: [Int]
    public let gains: [Float]
    /// Pitch of each pad (MIDI), or nil: so that NOTES mode plays in the key.
    public let pitches: [Double?]

    public init(name: String, buffers: [StereoBuffer?], names: [String], chokes: [Int], semis: [Int], gains: [Float],
                pitched: Bool = true) {
        self.name = name
        pads = buffers.map { $0.map { ClipBuffer($0, isLoop: false, beats: 0, renderedBpm: 0, label: name) } }
        self.names = names
        self.chokes = chokes
        self.semis = semis
        self.gains = gains
        pitches = buffers.enumerated().map { i, b in
            guard pitched, let b, b.frames > 2048 else { return nil }
            // Only the first 0.5 s: what gives the note in a hit.
            let head = b.slice(0..<min(b.frames, Int(0.5 * b.sampleRate)))
            guard let p = PitchDetector.detect(head.mono, sampleRate: b.sampleRate), p.confidence >= 0.6 else { return nil }
            return p.midi + Double(semis[i])
        }
    }
}

/// A note of the recorded pattern: where it falls in the pattern (in beats, without swing), which pad,
/// how hard and how many semitones (NOTES mode).
public struct DrumNote: Codable, Equatable, Sendable {
    public var pos: Double
    public var pad: Int
    public var vel: Double
    public var semis: Int

    public init(pos: Double, pad: Int, vel: Double, semis: Int = 0) {
        self.pos = pos
        self.pad = pad
        self.vel = vel
        self.semis = semis
    }
}

/// The pattern as the audio thread reads it: positions already swung, sorted. Immutable.
public final class DrumPatternBuffer: @unchecked Sendable {
    public struct Note: Sendable {
        public var pos: Double
        public var pad: Int
        public var vel: Float
        public var semis: Int
        /// Doesn't sound before this time (absolute): the newly recorded note already sounded when played.
        public var armedFrom: Double
    }

    public let length: Double
    public let notes: [Note]

    public init(length: Double, notes: [Note]) {
        self.length = length
        self.notes = notes.sorted { $0.pos < $1.pos }
    }
}
