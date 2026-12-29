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
    /// What the file name says, if it says anything.
    public var nameBpm: Double?
    public var nameKey: String?
    /// The name indicates percussion (drum, perc, hat...): not transposed.
    public var percussiveByName = false
    /// Onsets per beat: the "note density".
    public var onsetsPerBeat: Double?
    /// How loud it sounds, in LUFS (ITU-R BS.1770, ungated).
    public var loudness: Double?
    /// Hits or notes per beat, counted by bands (`Loudness.notes`). `onsetsPerBeat` is the old measure, with which
    /// AUTO, the landscapes and the index are tuned: those still use it.
    public var notesPerBeat: Double?
    /// What the columns are sorted by: how loud it sounds plus how full of notes it is.
    public var intensity: Double? { loudness.map { Loudness.intensity(lufs: $0, notesPerBeat: notesPerBeat) } }
    public var ms: Double
}

public enum Analyzer {
    /// Below this, with no hint from the name, it is treated as a hit or single note.
    public static let oneShotMaxDuration = 1.6

    static let percussiveWords = ["drum", "beat", "perc", "kick", "snare", "hat", "hihat", "top", "break", "shaker",
                                  "clap", "groove", "tom", "cymbal", "ride", "rim", "conga", "bongo", "fill", "kit"]

    public static func isPercussive(name: String) -> Bool {
        let tokens = name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        return tokens.contains { t in percussiveWords.contains { t == $0 || t == $0 + "s" } }
    }

    /// With `useNameHints` (the normal case in the app) the file name rules when it carries
    /// BPM or key: packs from Splice, Loopcloud or Ableton label them well, and
    /// getting double or half tempo right from audio alone is a lottery. The
    /// detectors run anyway, and their result stays in the traces for comparison.
    public static func analyze(_ buffer: StereoBuffer, name: String, forcedKind: SampleKind? = nil,
                               useNameHints: Bool = true) -> SampleAnalysis {
        let (result, ms): (SampleAnalysis, Double) = measureMs {
            let mono = buffer.mono
            let kind: SampleKind
            let reason: String
            if let forced = forcedKind {
                kind = forced
                reason = "forced"
            } else if buffer.duration < oneShotMaxDuration {
                kind = .oneShot
                reason = "lasts \(String(format: "%.2f", buffer.duration)) s < \(oneShotMaxDuration) s"
            } else {
                kind = .loop
                reason = "lasts \(String(format: "%.2f", buffer.duration)) s"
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
                        // Fits: the exact tempo comes from the duration (the name usually rounds).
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
                    key.top.insert(.init(key: "detected \(key.key.short)", score: key.score), at: 0)
                    key.key = named
                    key.confidence = "nombre"
                }
                // Percussion by name: never transposed. Little harmonic content: only counts
                // if the key does not come from the name. A shouted voice has little stable harmony,
                // but if it is the stem of a song in E minor it has to move with the rest.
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
        trace("analysis", "analyzed", ["name": name, "analysis": out])
        return out
    }
}

/// What must be done to a clip so that it fits the project's tempo and key.
public struct WarpPlan: Codable, Sendable, Equatable {
    public var kind: SampleKind
    public var targetBpm: Double
    public var targetKey: MusicalKey
    public var sourceBpm: Double?
    public var beats: Double
    /// Frames of the original that are used (a loop with a tail is trimmed to whole beats).
    public var sourceFrames: Int
    /// Frames of the result. In a loop, exactly `beats` beats at the project tempo.
    public var outFrames: Int
    /// Speed: >1 speeds up.
    public var rate: Double
    public var semitones: Int
    /// Total pitch shift in cents (semitones·100 plus the fine correction).
    public var cents: Double
    public var pitchReason: String
    /// Semitones of the scale degree set by hand on the clip (already added into `semitones` and `cents`). nil: none.
    public var shift: Int? = nil

    public var isIdentity: Bool { abs(rate - 1) < 1e-9 && abs(cents) < 0.5 && outFrames == sourceFrames }
}

public enum WarpPlanner {
    /// `shift`: extra semitones from the clip's scale degree. It is a manual command: applied
    /// even if automatic adjustment is off or the clip is percussion.
    public static func plan(analysis: SampleAnalysis, sourceFrames: Int, sampleRate: Double,
                            targetBpm: Double, targetKey: MusicalKey, autoPitch: Bool, shift: Int = 0) -> WarpPlan {
        var p = base(analysis: analysis, sourceFrames: sourceFrames, sampleRate: sampleRate, targetBpm: targetBpm,
                     targetKey: targetKey, autoPitch: autoPitch)
        guard shift != 0 else { return p }
        p.semitones += shift
        p.cents += Double(shift * 100)
        p.shift = shift
        p.pitchReason += "; scale degree \(shift > 0 ? "+" : "")\(shift) st"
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
            var reason = "auto-pitch off"
            if autoPitch {
                if let key = analysis.key, key.confidence == "nombre" {
                    // Same scale: Am and C don't move. The equivalent major tonic is compared.
                    let from = key.key.mode == .minor ? key.key.tonic + 3 : key.key.tonic
                    let to = targetKey.mode == .minor ? targetKey.tonic + 3 : targetKey.tonic
                    semitones = shortestShift(to - from)
                    reason = "\(key.key.short) (from the name) → \(targetKey.short): \(semitones >= 0 ? "+" : "")\(semitones) st"
                } else if let key = analysis.key, key.isReliable {
                    let shift = KeyDetector.bestShift(chroma: key.chroma, target: targetKey)
                    semitones = shift.best.semitones
                    reason = "\(key.key.short) → \(targetKey.short): \(semitones >= 0 ? "+" : "")\(semitones) st, "
                        + "\(Int((shift.best.inScale * 100).rounded()))% in the scale"
                } else if analysis.percussiveByName {
                    reason = "percussion (by its name): not transposed"
                } else {
                    reason = "unreliable key (\(analysis.key?.confidence ?? "no analysis")): not transposed"
                }
            }
            return WarpPlan(kind: .loop, targetBpm: targetBpm, targetKey: targetKey, sourceBpm: srcBpm,
                            beats: beats, sourceFrames: used, outFrames: out,
                            rate: Double(used) / Double(out), semitones: semitones,
                            cents: Double(semitones * 100), pitchReason: reason)

        case .oneShot:
            var semitones = 0
            var cents = 0.0
            var reason = "auto-pitch off"
            if autoPitch {
                if let p = analysis.pitch, p.confidence >= 0.5 {
                    // To the nearest tonic, correcting the detuning along the way.
                    semitones = shortestShift(targetKey.tonic - p.nearestMidi % 12)
                    cents = Double(semitones * 100) - p.cents
                    reason = "\(p.note) \(p.cents >= 0 ? "+" : "")\(p.cents)c → \(NoteName.pitchClass(targetKey.tonic)): "
                        + "\(String(format: "%+.0f", cents)) cents"
                } else {
                    reason = "no clear pitch (confidence \(String(format: "%.2f", analysis.pitch?.confidence ?? 0))): not transposed"
                }
            }
            return WarpPlan(kind: .oneShot, targetBpm: targetBpm, targetKey: targetKey, sourceBpm: nil,
                            beats: 0, sourceFrames: sourceFrames, outFrames: sourceFrames, rate: 1,
                            semitones: semitones, cents: cents, pitchReason: reason)
        }
    }
}
