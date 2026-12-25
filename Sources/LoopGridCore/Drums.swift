import AVFoundation
import Foundation
import LoopGridRemote

/// Bancos de la página PADS. Cada banco es una carpeta con `kit.json` y sus samples, sacada
/// de un Drum Rack de Ableton por `scripts/kits_from_ableton.py`:
///
///     ~/Music/LoopGrid/Kits/808 Core Kit/kit.json
///     ~/Music/LoopGrid/Kits/808 Core Kit/00 Kick 808 Tone1.wav …
///
/// En el iPad/iPhone (modo Autónomo) la carpeta es Autónomo/Kits, copiada del Mac.
/// «Sintético» no tiene ficheros: se calcula al cargarlo (sirve sin nada copiado y en las pruebas).
public struct DrumKitFile: Codable, Equatable, Sendable {
    public var name: String
    public var source: String?
    public var pads: [Pad?]

    public struct Pad: Codable, Equatable, Sendable {
        public var name: String
        /// Relativo a la carpeta del banco (o ruta absoluta).
        public var file: String
        public var choke: Int?
        /// Recorte del Simpler, en fotogramas del fichero (0 = sin recorte).
        public var start: Int?
        public var end: Int?
        /// Recorte del Drum Sampler, en fracción del fichero.
        public var startFrac: Double?
        public var lenFrac: Double?
        public var semis: Int?
        /// Ganancia lineal.
        public var gain: Double?

        public init(name: String, file: String, choke: Int? = nil) {
            self.name = name
            self.file = file
            self.choke = choke
        }
    }
}

public enum DrumKits {
    public static let synthName = "Sintético"
    public static let slicePrefix = "Trozos: "

    /// Carpeta de los bancos. El iPad la cambia a la suya al arrancar el modo Autónomo.
    nonisolated(unsafe) public static var directory: URL = {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Kits", isDirectory: true)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Autónomo/Kits", isDirectory: true)
        #endif
    }()

    /// «Sintético» y los bancos de la carpeta, por orden alfabético.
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

    /// Lee un banco y lo deja listo para el hilo de audio (fuera del hilo principal: lee ficheros).
    public static func load(_ name: String, sampleRate sr: Double) throws -> DrumKitBuffer {
        if name == synthName { return synth(sampleRate: sr) }
        guard let kit = file(name) else { throw AudioIOError.conversionFailed("no hay banco «\(name)»") }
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
                // Un break troceado en 16 pads es un solo fichero: se lee una vez.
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
                trace("warn", "pad del banco sin audio", ["kit": name, "pad": i, "file": pad.file, "error": "\(error)"])
            }
        }
        return DrumKitBuffer(name: name, buffers: buffers, names: names, chokes: chokes, semis: semis, gains: gains)
    }

    /// Los 16 trozos iguales de un loop ya ajustado al tempo: el pad 0 es el principio. Todos en
    /// el mismo grupo de choke, así tocados en orden suenan como el loop.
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
        let names = (0..<n).map { "Trozo \($0 + 1)" }
        return DrumKitBuffer(name: slicePrefix + name, buffers: buffers, names: names,
                             chokes: Array(repeating: 1, count: n), semis: Array(repeating: 0, count: n),
                             gains: Array(repeating: 1, count: n), pitched: false)
    }

    /// Quita el silencio del principio (algunos samples traen unos ms antes del golpe): con
    /// los dedos, cualquier retraso se nota.
    static func trimSilence(_ b: inout StereoBuffer) {
        let peak = max(b.left.map(abs).max() ?? 0, b.right.map(abs).max() ?? 0)
        guard peak > 0 else { return }
        let threshold = peak * 0.003 // -50 dB del pico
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

    // MARK: - Sintético

    /// 16 sonidos calculados, con la misma colocación que un Drum Rack de Ableton (GM):
    /// bombo abajo a la izquierda, caja, palmas, charles…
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
        // Ruido "brillante": diferencia de dos muestras (paso alto tosco).
        var prev = 0.0
        func bright(_ r: inout Synth.RNG) -> Double { let n = noise(&r); let o = n - prev; prev = n; return o * 0.5 }
        func sweep(_ t: Double, from f0: Double, to f1: Double, rate: Double) -> Double {
            // Fase integrada de una frecuencia que cae exponencialmente de f0 a f1.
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
        let names = ["Bombo", "Aro", "Caja", "Palmas", "Conga", "Tom grave", "Charles cerrado", "Tom bajo",
                     "Tom medio", "Shaker", "Charles abierto", "Tom agudo", "Cencerro", "Crash", "Clave", "Ride"]
        var chokes = [Int](repeating: 0, count: 16)
        chokes[6] = 1
        chokes[10] = 1
        return DrumKitBuffer(name: synthName, buffers: buffers, names: names, chokes: chokes,
                             semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16))
    }
}

extension AudioIO {
    /// Frecuencia de muestreo de un fichero (para pasar a la nuestra el recorte del Simpler).
    static func fileSampleRate(_ url: URL) throws -> Double {
        try AVAudioFile(forReading: url).fileFormat.sampleRate
    }
}

/// Un banco listo para el hilo de audio: 16 pads de solo lectura. Inmutable.
public final class DrumKitBuffer: @unchecked Sendable {
    public let name: String
    public let pads: [ClipBuffer?]
    public let names: [String]
    public let chokes: [Int]
    /// Transposición propia de cada pad (la del Drum Rack), en semitonos.
    public let semis: [Int]
    public let gains: [Float]
    /// Altura de cada pad (MIDI), o nil: para que el modo NOTAS toque en la tonalidad.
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
            // Solo los primeros 0,5 s: lo que da la nota en un golpe.
            let head = b.slice(0..<min(b.frames, Int(0.5 * b.sampleRate)))
            guard let p = PitchDetector.detect(head.mono, sampleRate: b.sampleRate), p.confidence >= 0.6 else { return nil }
            return p.midi + Double(semis[i])
        }
    }
}

/// Una nota del patrón grabado: dónde cae dentro del patrón (en tiempos, sin swing), qué pad,
/// con qué fuerza y cuántos semitonos (modo NOTAS).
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

/// El patrón tal como lo lee el hilo de audio: posiciones ya con swing, ordenadas. Inmutable.
public final class DrumPatternBuffer: @unchecked Sendable {
    public struct Note: Sendable {
        public var pos: Double
        public var pad: Int
        public var vel: Float
        public var semis: Int
        /// No suena antes de este tiempo (absoluto): la nota recién grabada ya sonó al tocarla.
        public var armedFrom: Double
    }

    public let length: Double
    public let notes: [Note]

    public init(length: Double, notes: [Note]) {
        self.length = length
        self.notes = notes.sorted { $0.pos < $1.pos }
    }
}
