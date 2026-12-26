import Foundation

public enum SampleKind: String, Codable, Sendable {
    case loop
    case oneShot
}

public struct SampleAnalysis: Codable, Sendable {
    public var kind: SampleKind
    public var kindReason: String
    public var duration: Double
    public var tempo: TempoEstimate?
    public var key: KeyEstimate?
    public var pitch: PitchEstimate?
    /// Lo que dice el nombre del fichero, si dice algo.
    public var nameBpm: Double?
    public var nameKey: String?
    /// El nombre indica percusión (drum, perc, hat...): no se transpone.
    public var percussiveByName = false
    /// Ataques por tiempo: la "densidad de notas".
    public var onsetsPerBeat: Double?
    /// Lo fuerte que se oye, en LUFS (ITU-R BS.1770, sin puertas).
    public var loudness: Double?
    /// Golpes o notas por tiempo, contados por bandas (`Loudness.notes`). `onsetsPerBeat` es la medida de antes, con la que
    /// están ajustados AUTO, los paisajes y el índice: esos siguen con ella.
    public var notesPerBeat: Double?
    /// Con lo que se ordenan las columnas: lo fuerte que se oye más lo lleno que va de notas.
    public var intensity: Double? { loudness.map { Loudness.intensity(lufs: $0, notesPerBeat: notesPerBeat) } }
    public var ms: Double
}

public enum Analyzer {
    /// Por debajo de esto, sin pista del nombre, se trata como golpe o nota suelta.
    public static let oneShotMaxDuration = 1.6

    static let percussiveWords = ["drum", "beat", "perc", "kick", "snare", "hat", "hihat", "top", "break", "shaker",
                                  "clap", "groove", "tom", "cymbal", "ride", "rim", "conga", "bongo", "fill", "kit"]

    public static func isPercussive(name: String) -> Bool {
        let tokens = name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        return tokens.contains { t in percussiveWords.contains { t == $0 || t == $0 + "s" } }
    }

    /// Con `useNameHints` (lo normal en la app) manda el nombre del fichero cuando trae
    /// BPM o tonalidad: los packs de Splice, Loopcloud o Ableton los etiquetan bien, y
    /// acertar el doble o la mitad del tempo solo con el audio es una lotería. Los
    /// detectores se ejecutan igual, y su resultado queda en las trazas para comparar.
    public static func analyze(_ buffer: StereoBuffer, name: String, forcedKind: SampleKind? = nil,
                               useNameHints: Bool = true) -> SampleAnalysis {
        let (result, ms): (SampleAnalysis, Double) = measureMs {
            let mono = buffer.mono
            let kind: SampleKind
            let reason: String
            if let forced = forcedKind {
                kind = forced
                reason = "forzado"
            } else if buffer.duration < oneShotMaxDuration {
                kind = .oneShot
                reason = "dura \(String(format: "%.2f", buffer.duration)) s < \(oneShotMaxDuration) s"
            } else {
                kind = .loop
                reason = "dura \(String(format: "%.2f", buffer.duration)) s"
            }

            var analysis = SampleAnalysis(kind: kind, kindReason: reason, duration: buffer.duration,
                                          tempo: nil, key: nil, pitch: nil, ms: 0)
            let hints = Corpus.truth(fromName: name)
            analysis.percussiveByName = isPercussive(name: name)
            switch kind {
            case .loop:
                var tempo = TempoDetector.detect(mono, sampleRate: buffer.sampleRate, isLoop: true)
                var key = KeyDetector.detect(mono, sampleRate: buffer.sampleRate)
                if useNameHints, let bpm = hints.bpm, bpm >= 40, bpm <= 250 {
                    analysis.nameBpm = bpm
                    let beats = buffer.duration * bpm / 60
                    let n = beats.rounded()
                    if n >= 1, abs(beats - n) <= 0.02 * n + 0.05 {
                        // Cuadra: el tempo exacto sale de la duración (el nombre suele redondear).
                        tempo.bpm = 60 * n / buffer.duration
                        tempo.beats = Int(n)
                        tempo.method = "nombre+duración"
                    } else {
                        tempo.bpm = bpm
                        tempo.beats = max(1, Int((beats + 0.1).rounded(.down)))
                        tempo.method = "nombre"
                    }
                }
                if useNameHints, let tonic = hints.tonic {
                    let mode = hints.mode ?? (KeyDetector.rank(key.chroma, profile: KeyDetector.defaultProfile)
                        .first { $0.key.tonic == tonic }?.key.mode ?? .major)
                    let named = MusicalKey(tonic: tonic, mode: mode)
                    analysis.nameKey = named.short
                    key.top.insert(.init(key: "detectada \(key.key.short)", score: key.score), at: 0)
                    key.key = named
                    key.confidence = "nombre"
                }
                // Percusión por el nombre: nunca se transpone. Poco contenido armónico: solo cuenta
                // si la tonalidad no viene del nombre. Una voz gritada tiene poca armonía estable,
                // pero si es el stem de una canción en Mi menor tiene que moverse con el resto.
                if analysis.percussiveByName || (key.confidence != "nombre" && key.tonalness < KeyDetector.minTonalness) {
                    key.confidence = "baja"
                }
                analysis.tempo = tempo
                analysis.key = key
                let beats = tempo.beats.map(Double.init) ?? buffer.duration * tempo.bpm / 60
                analysis.onsetsPerBeat = Double(Checks.onsets(mono, sampleRate: buffer.sampleRate).count) / max(1, beats)
                analysis.loudness = Loudness.lufs(buffer)
                analysis.notesPerBeat = Double(Loudness.notes(mono, sampleRate: buffer.sampleRate)) / max(1, beats)
            case .oneShot:
                analysis.pitch = PitchDetector.detect(mono, sampleRate: buffer.sampleRate)
            }
            return analysis
        }
        var out = result
        out.ms = ms
        trace("analysis", "analizado", ["name": name, "analysis": out])
        return out
    }
}

/// Qué hay que hacerle a un clip para que cuadre con el tempo y la tonalidad del proyecto.
public struct WarpPlan: Codable, Sendable, Equatable {
    public var kind: SampleKind
    public var targetBpm: Double
    public var targetKey: MusicalKey
    public var sourceBpm: Double?
    public var beats: Double
    /// Fotogramas del original que se usan (un loop con cola se recorta a tiempos enteros).
    public var sourceFrames: Int
    /// Fotogramas del resultado. En un loop, exactamente `beats` tiempos al tempo del proyecto.
    public var outFrames: Int
    /// Velocidad: >1 acelera.
    public var rate: Double
    public var semitones: Int
    /// Desplazamiento total de afinación en cents (semitonos·100 más la corrección fina).
    public var cents: Double
    public var pitchReason: String
    /// Semitonos del grado de escala puesto a mano al clip (van ya sumados en `semitones` y `cents`). nil: ninguno.
    public var shift: Int? = nil

    public var isIdentity: Bool { abs(rate - 1) < 1e-9 && abs(cents) < 0.5 && outFrames == sourceFrames }
}

public enum WarpPlanner {
    /// `shift`: semitonos de más por el grado de escala del clip. Es una orden a mano: se aplica
    /// aunque el ajuste automático esté apagado o el clip sea de percusión.
    public static func plan(analysis: SampleAnalysis, sourceFrames: Int, sampleRate: Double,
                            targetBpm: Double, targetKey: MusicalKey, autoPitch: Bool, shift: Int = 0) -> WarpPlan {
        var p = base(analysis: analysis, sourceFrames: sourceFrames, sampleRate: sampleRate, targetBpm: targetBpm,
                     targetKey: targetKey, autoPitch: autoPitch)
        guard shift != 0 else { return p }
        p.semitones += shift
        p.cents += Double(shift * 100)
        p.shift = shift
        p.pitchReason += "; grado de escala \(shift > 0 ? "+" : "")\(shift) st"
        return p
    }

    private static func base(analysis: SampleAnalysis, sourceFrames: Int, sampleRate: Double,
                             targetBpm: Double, targetKey: MusicalKey, autoPitch: Bool) -> WarpPlan {
        switch analysis.kind {
        case .loop:
            let tempo = analysis.tempo
            let srcBpm = tempo?.bpm ?? targetBpm
            let beats = Double(tempo?.beats ?? max(1, Int((analysis.duration * srcBpm / 60).rounded())))
            let used = min(sourceFrames, Int((beats * 60 / srcBpm * sampleRate).rounded()))
            let out = Int((beats * 60 / targetBpm * sampleRate).rounded())
            var semitones = 0
            var reason = "auto-pitch desactivado"
            if autoPitch {
                if let key = analysis.key, key.confidence == "nombre" {
                    // Misma escala: Am y C no se mueven. Se compara la tónica mayor equivalente.
                    let from = key.key.mode == .minor ? key.key.tonic + 3 : key.key.tonic
                    let to = targetKey.mode == .minor ? targetKey.tonic + 3 : targetKey.tonic
                    semitones = shortestShift(to - from)
                    reason = "\(key.key.short) (del nombre) → \(targetKey.short): \(semitones >= 0 ? "+" : "")\(semitones) st"
                } else if let key = analysis.key, key.isReliable {
                    let shift = KeyDetector.bestShift(chroma: key.chroma, target: targetKey)
                    semitones = shift.best.semitones
                    reason = "\(key.key.short) → \(targetKey.short): \(semitones >= 0 ? "+" : "")\(semitones) st, "
                        + "\(Int((shift.best.inScale * 100).rounded()))% en escala"
                } else if analysis.percussiveByName {
                    reason = "percusión (por el nombre): sin transponer"
                } else {
                    reason = "tonalidad poco fiable (\(analysis.key?.confidence ?? "sin análisis")): sin transponer"
                }
            }
            return WarpPlan(kind: .loop, targetBpm: targetBpm, targetKey: targetKey, sourceBpm: srcBpm,
                            beats: beats, sourceFrames: used, outFrames: out,
                            rate: Double(used) / Double(out), semitones: semitones,
                            cents: Double(semitones * 100), pitchReason: reason)

        case .oneShot:
            var semitones = 0
            var cents = 0.0
            var reason = "auto-pitch desactivado"
            if autoPitch {
                if let p = analysis.pitch, p.confidence >= 0.5 {
                    // A la tónica más cercana, y de paso se corrige la desafinación.
                    semitones = shortestShift(targetKey.tonic - p.nearestMidi % 12)
                    cents = Double(semitones * 100) - p.cents
                    reason = "\(p.note) \(p.cents >= 0 ? "+" : "")\(p.cents)c → \(NoteName.pitchClass(targetKey.tonic)): "
                        + "\(String(format: "%+.0f", cents)) cents"
                } else {
                    reason = "sin altura clara (confianza \(String(format: "%.2f", analysis.pitch?.confidence ?? 0))): sin transponer"
                }
            }
            return WarpPlan(kind: .oneShot, targetBpm: targetBpm, targetKey: targetKey, sourceBpm: nil,
                            beats: 0, sourceFrames: sourceFrames, outFrames: sourceFrames, rate: 1,
                            semitones: semitones, cents: cents, pitchReason: reason)
        }
    }
}
