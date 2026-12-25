import Foundation

/// Evaluación contra loops reales: el BPM y la tonalidad del nombre del fichero
/// son la respuesta esperada ("Suitcase Piano Loop Gmin 91bpm.aif",
/// "DW_BASS_130_E_11.wav", "ah2_bass_loop_sense_90_Cm.wav").
public enum Corpus {
    public struct Truth: Codable, Sendable {
        public var bpm: Double?
        public var tonic: Int?
        /// nil si el nombre no dice si es mayor o menor.
        public var mode: Mode?
    }

    public static func truth(fromName name: String) -> Truth {
        var t = Truth()
        // Solo se quita una extensión de audio de verdad: "Loop 92.5 bpm" no tiene extensión ".5 bpm".
        let ext = (name as NSString).pathExtension.lowercased()
        let base = AudioIO.supportedExtensions.contains(ext) ? (name as NSString).deletingPathExtension : name
        if let m = base.range(of: #"(\d{2,3}(?:\.\d+)?)\s*[Bb][Pp][Mm]"#, options: .regularExpression) {
            t.bpm = Double(base[m].filter { $0.isNumber || $0 == "." })
        }
        let tokens = base.split(whereSeparator: { " _-()[].,".contains($0) }).map(String.init)
        if t.bpm == nil {
            // Número suelto solo entre guiones bajos o espacios ("DW_BASS_130_E_11"), no dentro
            // de cadenas con guiones, que suelen ser parámetros ("WT_01-91-127-0").
            let loose = base.split(whereSeparator: { " _()[]".contains($0) }).map(String.init)
            t.bpm = loose.compactMap { tok -> Double? in
                guard tok.count >= 2, tok.count <= 3, let v = Double(tok), v >= 60, v <= 200 else { return nil }
                return v
            }.first
        }
        let keyPattern = #"^([A-G])(#|b|s)?(m|min|minor|maj|major|M)?$"#
        for tok in tokens.reversed() {
            guard tok.range(of: keyPattern, options: .regularExpression) != nil else { continue }
            var pc = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][String(tok.prefix(1)), default: 0]
            var rest = tok.dropFirst()
            if rest.first == "#" || rest.first == "s" { pc += 1; rest = rest.dropFirst() }
            else if rest.first == "b" { pc -= 1; rest = rest.dropFirst() }
            t.tonic = (pc + 12) % 12
            switch String(rest) {
            case "m", "min", "minor": t.mode = .minor
            case "maj", "major", "M": t.mode = .major
            default: t.mode = nil
            }
            break
        }
        return t
    }

    public struct Row: Codable, Sendable {
        public var file: String
        public var truth: Truth
        public var duration: Double
        public var bpm: Double?
        public var freeBpm: Double?
        public var beats: Int?
        public var method: String?
        public var key: String?
        public var keyConfidence: String?
        /// exact | octave | wrong | n/a
        /// ¿El desplazamiento elegido para llevarlo a Do mayor/La menor es el que pide la etiqueta?
        /// nil si no aplica (sin tonalidad en el nombre o sin transponer por poco fiable).
        public var shiftOk: Bool?
        public var tempoResult: String
        /// exact | relative | tonic | fifth | wrong | n/a
        public var keyResult: String
        public var ms: Double
    }

    public static func tempoVerdict(_ truth: Double?, _ got: Double?) -> String {
        guard let t = truth, let g = got else { return "n/a" }
        if abs(g - t) <= max(0.6, t * 0.004) { return "exact" }
        for f in [0.5, 2, 2.0 / 3, 1.5, 0.75, 4.0 / 3] where abs(g - t * f) <= max(0.6, t * f * 0.004) { return "octave" }
        return "wrong"
    }

    public static func keyVerdict(_ truth: Truth, _ got: MusicalKey?) -> String {
        guard let tonic = truth.tonic, let g = got else { return "n/a" }
        if let mode = truth.mode {
            if g.tonic == tonic && g.mode == mode { return "exact" }
            let relTonic = mode == .major ? (tonic + 9) % 12 : (tonic + 3) % 12
            if g.tonic == relTonic && g.mode != mode { return "relative" }
            if g.tonic == tonic { return "parallel" }
            if g.mode == mode && (g.tonic == (tonic + 7) % 12 || g.tonic == (tonic + 5) % 12) { return "fifth" }
            return "wrong"
        }
        // Sin modo en el nombre: vale la tónica, o la relativa de cualquiera de los dos modos.
        if g.tonic == tonic { return "tonic" }
        if (g.mode == .major && g.tonic == (tonic + 3) % 12) || (g.mode == .minor && g.tonic == (tonic + 9) % 12) {
            return "relative"
        }
        return "wrong"
    }

    public static func files(in dirs: [URL]) -> [URL] {
        var out: [URL] = []
        for dir in dirs {
            guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in en where AudioIO.supportedExtensions.contains(url.pathExtension.lowercased()) {
                out.append(url)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    public static func evaluate(_ url: URL, sampleRate: Double = 48000) -> Row? {
        let name = url.lastPathComponent
        let truth = truth(fromName: name)
        guard truth.bpm != nil || truth.tonic != nil else { return nil }
        guard let buffer = try? AudioIO.load(url: url, targetRate: sampleRate) else { return nil }
        // Los one-shots no tienen tempo: fuera de la evaluación.
        guard buffer.duration >= Analyzer.oneShotMaxDuration else { return nil }
        let analysis = Analyzer.analyze(buffer, name: name, forcedKind: .loop, useNameHints: false)
        var shiftOk: Bool?
        if let tonic = truth.tonic, let key = analysis.key, key.isReliable {
            let got = KeyDetector.bestShift(chroma: key.chroma, target: MusicalKey(tonic: 0, mode: .major)).best.semitones
            let wanted = [Mode.major, .minor].filter { truth.mode == nil || truth.mode == $0 }.map { m in
                shortestShift(-(m == .minor ? tonic + 3 : tonic))
            }
            shiftOk = wanted.contains(got)
        }
        return Row(
            file: url.path, truth: truth, duration: buffer.duration,
            bpm: analysis.tempo?.bpm, freeBpm: analysis.tempo?.freeBpm, beats: analysis.tempo?.beats,
            method: analysis.tempo?.method, key: analysis.key?.key.short, keyConfidence: analysis.key?.confidence, shiftOk: shiftOk,
            tempoResult: tempoVerdict(truth.bpm, analysis.tempo?.bpm),
            keyResult: keyVerdict(truth, analysis.key?.key), ms: analysis.ms
        )
    }

    public static func summary(_ rows: [Row]) -> [String: Any] {
        func pct(_ n: Int, _ d: Int) -> Double { d == 0 ? 0 : (Double(n) / Double(d) * 1000).rounded() / 10 }
        let tempoRows = rows.filter { $0.tempoResult != "n/a" }
        let keyRows = rows.filter { $0.keyResult != "n/a" }
        var tempo: [String: Int] = [:]
        for r in tempoRows { tempo[r.tempoResult, default: 0] += 1 }
        var key: [String: Int] = [:]
        for r in keyRows { key[r.keyResult, default: 0] += 1 }
        let reliable = keyRows.filter { $0.keyConfidence != "baja" }
        let reliableOk = reliable.filter { ["exact", "relative", "tonic"].contains($0.keyResult) }.count
        let shiftRows = rows.compactMap(\.shiftOk)
        return [
            "files": rows.count,
            "shift": ["n": shiftRows.count, "okPct": pct(shiftRows.filter { $0 }.count, shiftRows.count)],
            "tempo": ["n": tempoRows.count, "counts": tempo, "exactPct": pct(tempo["exact"] ?? 0, tempoRows.count)],
            "key": [
                "n": keyRows.count, "counts": key,
                // Para transponer, acertar la escala basta: exacta, relativa o tónica sin modo.
                "scaleOkPct": pct((key["exact"] ?? 0) + (key["relative"] ?? 0) + (key["tonic"] ?? 0), keyRows.count),
                "reliableN": reliable.count, "reliableScaleOkPct": pct(reliableOk, reliable.count),
            ],
            "avgMs": rows.isEmpty ? 0 : rows.map(\.ms).reduce(0, +) / Double(rows.count),
        ]
    }
}
