import Foundation

/// Voice commands: from what was said (“faster”, “remove the voice”, “play bass 3”) to protocol
/// commands. Only text and state, no microphone: the same on the Mac, iPad and iPhone, in Remote and
/// in Standalone (`VoiceListener` does the listening).
public enum VoiceCommands {
    public struct Result: Equatable {
        public var commands: [RemoteCommand]
        /// What has been done, to show it: “Bass: +3 dB”.
        public var said: String
    }

    /// What can be said, for the help.
    public static let examples: [(String, String)] = [
        ("Tempo", "“faster”, “a bit slower”, “at 110”"),
        ("Tracks", "“turn up the drums”, “turn the bass way down”, “mute the vocals”, “bring back the vocals”, “only the guitar”, “all tracks”"),
        ("Clips", "“play bass 3”, “scene 2”, “stop the guitar”, “chorus”"),
        ("Sequences", "“sequence 1 1 3 4 on the drums”"),
        ("Key", "“raise the key”, “in A minor”, “in C major”"),
        ("AUTO", "“turn on auto”, “turn off auto”, “more intensity”, “change now”, “drop”, “break”, “five stars”"),
        ("Everything", "“play”, “stop everything”, “turn up the volume”"),
    ]

    /// Words the recognizer has to expect, in the language it listens in.
    public static func hints(_ state: RemoteState?, english: Bool) -> [String] {
        let tracks = state?.tracks.map(\.name) ?? []
        if english {
            return ["faster", "slower", "turn up", "turn down", "mute", "bring back", "stop everything", "scene", "sequence", "chorus", "verse",
                    "drop", "break", "auto", "solo", "bars", "bass", "drums"] + tracks.map(EnglishNames.track)
        }
        return ["más rápido", "más lento", "sube", "baja", "quita", "pon", "para todo", "escena", "secuencia", "estribillo", "estrofa",
                "drop", "break", "auto", "solo", "compases", "bajo", "batería"] + tracks
    }

    /// English orders, as the Spanish that `parse` reads.
    static let english: [String: String] = [
        "faster": "mas rapido", "speed up": "mas rapido", "slower": "mas lento", "slow down": "mas lento", "a lot": "mucho", "much": "mucho", "way": "mucho",
        "a bit": "poco", "a little": "poco", "a little bit": "poco", "bit": "poco", "little": "poco", "at": "a", "set tempo to": "tempo",
        "turn up": "sube", "turn it up": "sube", "louder": "sube", "raise": "sube", "up": "sube", "turn down": "baja", "turn it down": "baja",
        "quieter": "baja", "softer": "baja", "lower": "baja", "down": "baja", "turn": "", "more": "mas", "less": "menos",
        "mute": "quita", "remove": "quita", "take out": "quita", "without": "sin", "bring back": "vuelve", "unmute": "vuelve", "bring in": "mete", "put on": "pon", "back": "vuelve",
        "only": "solo", "just": "solo", "all tracks": "todas", "all the tracks": "todas", "everyone": "todas", "everything": "todo", "no solo": "sin solo",
        "stop everything": "para todo", "stop all": "para todo", "stop it": "para", "scene": "escena", "track": "pista", "column": "columna",
        "drums": "bateria", "drum": "bateria", "percussion": "percusion", "bass": "bajo", "guitar": "guitarra", "guitars": "guitarras", "keys": "teclas", "piano": "piano",
        "vocals": "voz", "vocal": "voz", "voice": "voz", "voices": "voz", "singer": "voz", "phrases": "frases", "synth": "sinte", "synths": "sintes", "other": "resto", "instruments": "instrumentos",
        "chorus": "estribillo", "verse": "estrofa", "bridge": "puente", "ending": "final", "outro": "final",
        "sequence": "secuencia", "raise the key": "sube tono", "lower the key": "baja tono", "key up": "sube tono", "key down": "baja tono", "key": "tono", "pitch": "tono",
        "semitone": "semitono", "semitones": "semitonos", "turn on": "enciende", "turn off": "apaga", "start auto": "enciende auto", "auto on": "enciende auto", "auto off": "apaga auto",
        "intensity": "intensidad", "change now": "cambia ya", "hold still": "quieto", "stay": "quieto", "stars": "estrellas", "star": "estrella", "volume": "volumen",
        "speed": "velocidad", "start": "arranca", "the": "", "on": "en", "in": "en", "to": "a", "and": "y",
        "one": "uno", "two": "dos", "three": "tres", "four": "cuatro", "five": "cinco", "six": "seis", "seven": "siete", "eight": "ocho",
        "first": "primera", "second": "segunda", "third": "tercera", "fourth": "cuarta", "fifth": "quinta", "sixth": "sexta", "seventh": "septima", "eighth": "octava",
    ]

    /// «stop the guitar» → «para guitarra»; «play bass 3» → «pon bajo 3» (alone, «play» and «stop» are the same in both).
    static func fromEnglish(_ words: [String]) -> [String] {
        var w = words
        if w.count > 1, w[0] == "play" { w[0] = "pon" }
        if w.count > 1, w[0] == "stop", w[1] != "everything", w[1] != "all" { w[0] = "para" }
        return EnglishPhrases.spanish(EnglishPhrases.keys(w), english)
    }

    static let numbers = ["un": 1, "uno": 1, "una": 1, "primera": 1, "primero": 1, "dos": 2, "segunda": 2, "segundo": 2, "tres": 3, "tercera": 3, "tercero": 3,
                          "cuatro": 4, "cuarta": 4, "cuarto": 4, "cinco": 5, "quinta": 5, "quinto": 5, "seis": 6, "sexta": 6, "sexto": 6,
                          "siete": 7, "septima": 7, "septimo": 7, "ocho": 8, "octava": 8, "octavo": 8]
    static let notes = ["do": 0, "re": 2, "mi": 4, "fa": 5, "sol": 7, "la": 9, "si": 11]
    static let noteNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    static let sections = ["intro": "intro", "introduccion": "intro", "estrofa": "estrofa", "verso": "estrofa", "estribillo": "estribillo", "puente": "puente", "final": "final"]
    /// Other ways of calling a track, in case its name isn't said.
    static let synonyms: [[String]] = [["bateria", "baterias", "drums", "percusion", "ritmo", "tambores"], ["bajo", "bass", "bajos"], ["guitarra", "guitarras", "guitar"],
                                       ["teclas", "teclado", "teclados", "piano", "keys"], ["voz", "voces", "vocal", "cantante"], ["resto", "pads", "pad", "sintes", "sinte", "other"],
                                       ["instrumental", "instrumentos"]]

    /// Lowercase, without accents or punctuation.
    static func words(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "es_ES"))
            .split { !$0.isLetter && !$0.isNumber && $0 != "#" }.map(String.init)
    }

    /// The track being talked about: «pista 3», its name or a synonym. With two candidates («Voz» and «Voz frases»), the one matching most words.
    static func track(_ w: [String], _ tracks: [String]) -> Int? {
        if let i = w.firstIndex(where: { $0 == "pista" || $0 == "columna" }), i + 1 < w.count, let n = number(w[i + 1]), (1...tracks.count).contains(n) { return n - 1 }
        var best: (Int, Int)?
        for (t, name) in tracks.enumerated() {
            let parts = words(name)
            var hit = parts.filter { $0.count > 2 && w.contains($0) }.count * 2
            for g in synonyms where !Set(g).isDisjoint(with: parts) && !Set(g).isDisjoint(with: w) { hit += 1 }
            // On a tie, the shortest name (saying «voz», «Voz» before «Voz frases»): the first one to come.
            if hit > 0, hit > (best?.1 ?? 0) { best = (t, hit) }
        }
        return best?.0
    }

    static func number(_ s: String) -> Int? { Int(s) ?? numbers[s] }

    /// nil: not understood (nothing is done).
    public static func parse(_ text: String, state: RemoteState) -> Result? {
        let w = fromEnglish(words(text))
        guard !w.isEmpty else { return nil }
        func has(_ any: String...) -> Bool { any.contains { w.contains($0) } }
        func phrase(_ p: String) -> Bool { (" " + w.joined(separator: " ") + " ").contains(" " + p + " ") }
        func one(_ c: RemoteCommand, _ said: String) -> Result { Result(commands: [c], said: said) }
        // «un» and «una» are almost always articles: only digits and the other words count as numbers.
        let nums = w.compactMap { $0 == "un" || $0 == "una" ? nil : number($0) }
        let t = track(w, state.tracks.map(\.name))
        func name(_ t: Int) -> String { EnglishNames.track(state.tracks[t].name) }
        let much = has("mucho", "bastante", "muchisimo"), little = has("poco", "poquito", "pelin", "pelo")

        // Sequence: before anything else, because it has numbers and a track.
        if has("secuencia") {
            let digits = w.flatMap { x -> [Int] in Int(x) != nil ? x.compactMap(\.wholeNumberValue) : (x == "un" || x == "una" ? [] : numbers[x].map { [$0] } ?? []) }
            // «pista 3»: that number is not a step.
            var steps = digits
            if let i = w.firstIndex(where: { $0 == "pista" || $0 == "columna" }), i + 1 < w.count, let n = number(w[i + 1]), let j = steps.lastIndex(of: n) { steps.remove(at: j) }
            guard let t else { return nil }
            if has("quita", "para", "fuera") { return one(.param(target: "seq/\(t)/stop", value: 0), "\(name(t)): no sequence") }
            steps = steps.filter { (1...8).contains($0) }
            guard steps.count >= 2 else { return nil }
            return one(.param(target: "seq/\(t)/toggle/\(steps.map(String.init).joined(separator: "-"))", value: 0), "\(name(t)): sequence \(steps.map(String.init).joined(separator: "-"))")
        }

        // AUTO.
        if has("estrellas", "estrella"), let n = nums.first ?? (has("una") ? 1 : nil), (1...5).contains(n) { return one(.param(target: "auto/rate", value: Double(n)), "\(n) ★") }
        if has("intensidad") {
            let up = has("mas", "sube"), down = has("menos", "baja")
            if up != down { return one(.param(target: "auto/nudge", value: up ? 1 : -1), up ? "More intensity" : "Less intensity") }
        }
        if has("auto", "automatico") {
            let off = has("apaga", "quita", "para", "fuera")
            return one(.param(target: "auto/on", value: off ? 0 : 1), off ? "AUTO off" : "AUTO on")
        }
        if has("drop") { return one(.param(target: "auto/drop", value: 1), "Drop") }
        if has("break", "breik") { return one(.param(target: "auto/break", value: 1), "Break") }
        if has("quieto") { return one(.param(target: "auto/hold", value: 1), "Hold still") }
        if t == nil, has("cambia") { return one(.param(target: "auto/change", value: 1), "Change now") }

        // Scene and song parts.
        if let i = w.firstIndex(of: "escena"), let n = nums.first, i <= w.count, (1...8).contains(n) { return one(.launchScene(scene: n - 1), "Scene \(n)") }
        if t == nil, let s = w.compactMap({ sections[$0] }).first { return one(.param(target: "section/\(s)", value: 1), EnglishNames.part(s).prefix(1).uppercased() + EnglishNames.part(s).dropFirst()) }

        // Key: «en la menor», «sube el tono».
        if let i = w.firstIndex(where: { $0 == "mayor" || $0 == "menor" }), i > 0 {
            var j = i - 1, shift = 0
            if w[j] == "sostenido" { shift = 1; j -= 1 } else if w[j] == "bemol" { shift = -1; j -= 1 }
            if j >= 0, let n = notes[w[j]] {
                let tonic = (n + shift + 12) % 12
                return one(.setKey(tonic: tonic, minor: w[i] == "menor"), "\(noteNames[tonic]) \(w[i] == "menor" ? "minor" : "major")")
            }
        }
        if has("tono", "semitono", "semitonos") {
            let up = has("sube", "arriba"), down = has("baja", "abajo")
            guard up != down else { return nil }
            let n = min(11, nums.first ?? 1), tonic = ((state.keyTonic + (up ? n : -n)) % 12 + 12) % 12
            return one(.setKey(tonic: tonic, minor: state.keyMinor), "Key: \(noteNames[tonic]) \(state.keyMinor ? "minor" : "major")")
        }

        // Tempo.
        let fast = has("rapido", "acelera", "deprisa"), slow = has("lento", "despacio", "frena")
        if fast != slow, t == nil {
            let step: Double = much ? 10 : little ? 2 : 5
            let v = min(220, max(40, (state.bpm + (fast ? step : -step)).rounded()))
            return one(.setBpm(v), "\(Int(v)) BPM")
        }
        if t == nil, let v = w.compactMap({ Int($0) }).first(where: { (40...220).contains($0) }),
           has("bpm", "tempo", "a", "pulsaciones", "velocidad") || w.count == 1 { return one(.setBpm(Double(v)), "\(v) BPM") }

        // With a track in front.
        if let t {
            var track = state.tracks[t]
            track.name = name(t)
            var scene = nums.filter { (1...8).contains($0) }
            if let i = w.firstIndex(where: { $0 == "pista" || $0 == "columna" }), i + 1 < w.count, let n = number(w[i + 1]), let j = scene.firstIndex(of: n) { scene.remove(at: j) }
            if has("solo", "solamente", "sola") { return one(.setSolo(track: t, on: true), "Solo \(track.name)") }
            if has("para", "parar") { return one(.stopTrack(track: t), "\(track.name): stop") }
            // «baja el volumen del bajo» has both words, and «bajo» is not «baja».
            let up = has("sube", "subir", "subele", "mas", "alta", "alto"), down = has("baja", "bajar", "bajale", "menos")
            if up != down {
                let d = (much ? 6.0 : little ? 1.5 : 3.0) * (up ? 1 : -1), v = min(6, max(-60, track.volumeDb + d))
                return one(.setVolume(track: t, db: v), "\(track.name): \(d > 0 ? "+" : "−")\(abs(d) == 1.5 ? "1.5" : "\(Int(abs(d)))") dB")
            }
            if has("quita", "quitar", "silencia", "calla", "fuera", "mutea", "sin") { return one(.setMute(track: t, on: true), "\(track.name): out") }
            if let n = scene.first {
                guard state.slots.indices.contains(t), state.slots[t].indices.contains(n - 1), state.slots[t][n - 1].status == "ready" else { return nil }
                var c: [RemoteCommand] = [.launch(track: t, scene: n - 1)]
                if track.mute { c.append(.setMute(track: t, on: false)) }
                return Result(commands: c, said: "\(track.name) \(n)")
            }
            if has("vuelve", "pon", "mete", "devuelve", "entra", "vuelva") {
                if track.mute { return one(.setMute(track: t, on: false), "\(track.name): in") }
                // Unmute and silent: its first clip.
                if track.playingSlot == nil, let s = state.slots[t].firstIndex(where: { $0.status == "ready" }) { return one(.launch(track: t, scene: s), "\(track.name) \(s + 1)") }
            }
            return nil
        }

        // Everything.
        if has("todas", "todos") || phrase("quita el solo") || phrase("sin solo") {
            if !has("para", "calla", "quita") || has("solo") {
                let c = state.tracks.enumerated().flatMap { i, x in (x.solo ? [RemoteCommand.setSolo(track: i, on: false)] : []) + (x.mute ? [.setMute(track: i, on: false)] : []) }
                return Result(commands: c, said: "All tracks")
            }
        }
        if has("volumen", "master", "todo") {
            let up = has("sube"), down = has("baja")
            if up != down {
                let d = (much ? 6.0 : little ? 1.5 : 3.0) * (up ? 1 : -1)
                return one(.setMaster(db: min(6, max(-60, state.masterDb + d))), "Volume \(d > 0 ? "+" : "−")\(abs(d) == 1.5 ? "1.5" : "\(Int(abs(d)))") dB")
            }
        }
        // «para» is also a preposition: only if it comes first.
        if ["para", "parar", "stop", "silencio", "calla"].contains(w[0]) && w.count <= 3 { return one(.stopAll, "Stop all") }
        if ["play", "arranca", "dale", "empieza", "toca"].contains(w[0]) && w.count <= 2 { return one(.play, "Play") }
        return nil
    }
}
