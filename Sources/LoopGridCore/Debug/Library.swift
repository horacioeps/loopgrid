import Foundation

/// Elige de las librerías de loops los mejores y más "cuadrados" para cada columna.
///
/// Cuadrado = dura un número entero de compases (2 a 8) a su tempo, y ese tempo lo
/// confirma la autocorrelación del audio, no solo la duración. Entre los cuadrados
/// gana el que menos hay que estirar y transponer para el tempo y la tonalidad del
/// proyecto, el que cierra limpio y el que tiene tonalidad fiable (en los tonales).
public enum LibraryPicker {
    public enum Category: Int, CaseIterable, Codable, Sendable {
        case drums, percussion, bass, synth, keys, pad, instrument, vocal

        public var title: String {
            ["Drums", "Perc / Tops", "Bass", "Synth / Lead", "Keys", "Pad / Atmos", "Instrumentos", "Voz"][rawValue]
        }

        var tonal: Bool { self != .drums && self != .percussion }
    }

    /// Por palabras de la ruta y el nombre, en orden de prioridad (la voz antes que el pad, etc.).
    static let rules: [(Category, [String])] = [
        (.vocal, ["vox", "vocal", "vocals", "voice", "choir", "acapella", "adlib", "chant"]),
        (.percussion, ["perc", "percussion", "top", "tops", "hat", "hats", "hihat", "shaker", "conga", "congas", "bongo",
                       "bongos", "clap", "latin", "tom", "toms", "ride", "cymbal", "tambourine", "cowbell", "sticks"]),
        (.drums, ["drum", "drums", "beat", "beats", "break", "breaks", "kit", "groove", "brushes", "drumloop", "kick"]),
        (.bass, ["bass", "sub", "808", "bassline"]),
        (.keys, ["piano", "keys", "rhodes", "wurly", "wurlitzer", "organ", "epiano", "clav", "suitcase"]),
        (.pad, ["pad", "pads", "atmos", "atmosphere", "ambient", "drone", "texture", "strings", "swell"]),
        (.instrument, ["guitar", "gtr", "bouzouki", "mandoline", "mandolin", "flute", "sax", "saxophone", "trombone",
                       "horn", "flugelhorn", "violin", "steel", "banjo", "harp", "mallet", "glock", "marimba",
                       "trumpet", "cello", "kalimba", "sitar", "resonator", "upright"]),
        (.synth, ["synth", "lead", "arp", "pluck", "chord", "chords", "stab", "seq", "melodic", "acid", "bell"]),
    ]
    static let excluded = ["fx", "riser", "noise", "impact", "sweep", "downlifter", "uplifter", "reverse", "ir",
                           "hallraum", "recorded", "processed", "voice memos", "podcast", "grabaciones"]

    public static func category(for url: URL) -> Category? {
        let text = url.path.lowercased()
        let words = Set(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if excluded.contains(where: { words.contains($0) || text.contains("/\($0)/") }) { return nil }
        // Primero el nombre del fichero (más específico), luego la carpeta.
        let nameWords = Set(url.deletingPathExtension().lastPathComponent.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        for scope in [nameWords, words] {
            let hits = Set(rules.filter { $0.1.contains(where: { scope.contains($0) }) }.map(\.0))
            guard !hits.isEmpty else { continue }
            if hits.contains(.vocal) { return .vocal }
            // Batería frente a percusión: con bombo o "full"/"kit" es el loop de batería; un
            // "drum top" o unos "hats and snare" sin bombo van a percusión.
            if hits.contains(.drums) || hits.contains(.percussion) {
                if ["kick", "full", "kit"].contains(where: { scope.contains($0) }) { return .drums }
                if hits.contains(.percussion) { return .percussion }
                return .drums
            }
            for (cat, _) in rules where hits.contains(cat) { return cat }
        }
        return nil
    }

    public struct Candidate: Codable, Sendable {
        public var path: String
        public var category: Category
        public var bpm: Double
        public var freeBpm: Double
        public var beats: Int
        public var method: String
        public var key: String?
        public var keyConfidence: String?
        public var tonalness: Double
        public var chroma: [Double]?
        public var seam: Double
        public var rmsDb: Double
        public var pack: String
        public var score: Double = 0
        public var notes: [String] = []
    }

    static func pack(of url: URL) -> String {
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: "Factory Packs"), i + 1 < parts.count { return parts[i + 1] }
        if let i = parts.firstIndex(of: "Core Library"), i + 3 < parts.count { return "Core " + parts[i + 3] }
        if parts.contains("Splice") || parts.contains("Loopcloud Exports") || parts.contains("Imported") {
            // En las librerías de Splice el prefijo identifica la serie ("shs_haunt_tape").
            let name = url.lastPathComponent
            return String(name.split(separator: "_").prefix(2).joined(separator: "_"))
        }
        return url.deletingLastPathComponent().lastPathComponent
    }

    /// Analiza un fichero y decide si es candidato (nil si no es cuadrado o no sirve).
    public static func candidate(_ url: URL, sampleRate: Double = 48000) -> Candidate? {
        guard let cat = category(for: url),
              let buffer = try? AudioIO.load(url: url, targetRate: sampleRate),
              buffer.duration >= 2, buffer.duration <= 40 else { return nil }
        let a = Analyzer.analyze(buffer, name: url.lastPathComponent, forcedKind: .loop)
        guard let t = a.tempo, let beats = t.beats else { return nil }
        let squareMethod = t.method == "duration-snap" || t.method == "nombre+duración"
        let ratio = t.freeBpm / t.bpm
        let confirmed = [0.5, 1, 2].contains { abs(ratio / $0 - 1) < 0.02 }
        guard squareMethod, beats % 4 == 0, (8...32).contains(beats), t.bpm >= 70, t.bpm <= 180 else { return nil }
        // Sin confirmación de la autocorrelación solo vale si el nombre trae el BPM.
        guard confirmed || t.method == "nombre+duración" else { return nil }
        let seam = Checks.seamJump(buffer.slice(0..<min(buffer.frames, Int((Double(beats) * 60 / t.bpm * sampleRate).rounded()))))
        let rms = DSP.rms(buffer.mono[...])
        return Candidate(
            path: url.path, category: cat, bpm: t.bpm, freeBpm: t.freeBpm, beats: beats, method: t.method,
            key: a.key?.key.short, keyConfidence: a.key?.confidence, tonalness: a.key?.tonalness ?? 0,
            chroma: a.key?.chroma, seam: seam.ratio, rmsDb: 20 * log10(Double(max(rms, 1e-9))), pack: pack(of: url)
        )
    }

    /// Puntuación para un proyecto a `bpm` y `key`. Más es mejor.
    static func score(_ c: Candidate, bpm: Double, key: MusicalKey) -> (Double, [String]) {
        var s = 1.0
        var notes: [String] = []
        // Estirar poco: cada 10 % de cambio de tempo cuesta.
        let stretch = abs(log2(bpm / c.bpm))
        s -= stretch * 3
        notes.append(String(format: "estira ×%.2f", bpm / c.bpm))
        if c.method == "nombre+duración" { s += 0.1; notes.append("BPM del nombre cuadra") }
        if c.seam > 3 { s -= 0.3; notes.append(String(format: "empalme sucio (%.1f)", c.seam)) }
        if c.rmsDb < -32 { s -= 0.3; notes.append(String(format: "flojo (%.0f dB)", c.rmsDb)) }
        if c.beats > 16 { s -= 0.05 }
        if c.category.tonal {
            guard let conf = c.keyConfidence, conf != "baja", let chroma = c.chroma else {
                // Una textura o una frase de voz sin tonalidad clara vale igual: no se transpone.
                let textural = c.category == .pad || c.category == .vocal
                return (s - (textural ? 0.3 : 1), notes + ["sin tonalidad clara: no se transpone"])
            }
            if conf == "nombre" { s += 0.15 } else if conf == "alta" { s += 0.1 }
            let shift: Int
            if conf == "nombre", let k = c.key.flatMap(MusicalKey.parse) {
                let from = k.mode == .minor ? k.tonic + 3 : k.tonic
                let to = key.mode == .minor ? key.tonic + 3 : key.tonic
                shift = shortestShift(to - from)
            } else {
                shift = KeyDetector.bestShift(chroma: chroma, target: key).best.semitones
            }
            s -= Double(abs(shift)) * 0.08
            notes.append("\(c.key ?? "?") (\(conf)) \(shift >= 0 ? "+" : "")\(shift) st")
            if c.tonalness < 0.5 { s -= 0.2 }
        } else {
            // En la percusión importa que el tempo lo confirme el propio audio.
            if abs(c.freeBpm / c.bpm - 1) < 0.02 { s += 0.1 }
        }
        return (s, notes)
    }

    public struct Pick: Codable, Sendable {
        public var bpm: Double
        public var key: String
        public var columns: [[Candidate]]
        public var counts: [String: Int]
    }

    public static func pick(_ all: [Candidate], perColumn: Int = 8, bpm forcedBpm: Double? = nil,
                            key forcedKey: MusicalKey? = nil) -> Pick {
        // Tempo: el que deja más loops buenos sin estirar más de un 12 %.
        let bpm = forcedBpm ?? stride(from: 80.0, through: 140.0, by: 1).max { a, b in
            func fit(_ t: Double) -> Int { all.filter { abs(log2(t / $0.bpm)) < 0.163 }.count }
            return fit(a) < fit(b)
        }!
        // Tonalidad: la escala más repetida entre los tonales fiables cercanos a ese tempo.
        var votes = [Int](repeating: 0, count: 12)
        var minorVotes = 0, majorVotes = 0
        for c in all where c.category.tonal && c.keyConfidence != "baja" && abs(log2(bpm / c.bpm)) < 0.3 {
            guard let k = c.key.flatMap(MusicalKey.parse) else { continue }
            votes[k.mode == .minor ? (k.tonic + 3) % 12 : k.tonic] += 1
            if k.mode == .minor { minorVotes += 1 } else { majorVotes += 1 }
        }
        let majorTonic = votes.indices.max { votes[$0] < votes[$1] } ?? 0
        let key = forcedKey ?? (minorVotes >= majorVotes ? MusicalKey(tonic: majorTonic + 9, mode: .minor)
                                                         : MusicalKey(tonic: majorTonic, mode: .major))

        var columns: [[Candidate]] = []
        var counts: [String: Int] = [:]
        for cat in Category.allCases {
            var pool = all.filter { $0.category == cat }.map { c -> Candidate in
                var c = c
                (c.score, c.notes) = score(c, bpm: bpm, key: key)
                return c
            }
            counts[cat.title] = pool.count
            pool.sort { $0.score > $1.score }
            // Variedad: como mucho 3 del mismo pack y nada repetido por nombre casi igual.
            var chosen: [Candidate] = []
            var perPack: [String: Int] = [:]
            for c in pool where chosen.count < perColumn && c.score > -0.5 {
                if perPack[c.pack, default: 0] >= 3 { continue }
                let stem = (c.path as NSString).lastPathComponent.lowercased().filter(\.isLetter)
                if chosen.contains(where: { ($0.path as NSString).lastPathComponent.lowercased().filter(\.isLetter) == stem }) { continue }
                chosen.append(c)
                perPack[c.pack, default: 0] += 1
            }
            columns.append(chosen)
        }
        return Pick(bpm: bpm, key: key.short, columns: columns, counts: counts)
    }

    public static func sessionFile(_ p: Pick) -> SessionController.File {
        var slots: [SessionController.File.SlotEntry] = []
        for (t, col) in p.columns.enumerated() {
            for (s, c) in col.enumerated() {
                slots.append(.init(track: t, scene: s, path: c.path, kind: .loop, autoPitch: c.category.tonal))
            }
        }
        let tracks = Category.allCases.map { TrackMix(name: $0.title, volumeDb: $0.tonal ? -6 : -4) }
        return SessionController.File(bpm: p.bpm, key: p.key, quantum: 4, masterDb: -3, tracks: tracks, slots: slots)
    }
}
