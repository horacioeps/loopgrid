import Foundation

/// Órdenes por voz: de lo que se ha dicho («más rápido», «quita la voz», «pon el bajo 3») a órdenes del
/// protocolo. Solo texto y estado, sin micrófono: vale igual en el Mac, el iPad y el iPhone, en Mando y
/// en Autónomo (`VoiceListener` pone el oído).
public enum VoiceCommands {
    public struct Result: Equatable {
        public var commands: [RemoteCommand]
        /// Lo que se ha hecho, para enseñarlo: «Bajo: +3 dB».
        public var said: String
    }

    /// Lo que se puede decir, para la ayuda.
    public static let examples: [(String, String)] = [
        ("Tempo", "«más rápido», «un poco más lento», «a 110»"),
        ("Pistas", "«sube la batería», «baja mucho el bajo», «quita la voz», «vuelve la voz», «solo la guitarra», «todas»"),
        ("Clips", "«pon el bajo 3», «escena 2», «para la guitarra», «estribillo»"),
        ("Secuencias", "«secuencia 1 1 3 4 en la batería»"),
        ("Tono", "«sube el tono», «en la menor», «en do mayor»"),
        ("AUTO", "«enciende auto», «apaga auto», «más intensidad», «cambia ya», «drop», «break», «cinco estrellas»"),
        ("Todo", "«play», «para todo», «sube el volumen»"),
    ]

    /// Palabras que el reconocedor tiene que esperar.
    public static func hints(_ state: RemoteState?) -> [String] {
        ["más rápido", "más lento", "sube", "baja", "quita", "pon", "para todo", "escena", "secuencia", "estribillo", "estrofa",
         "drop", "break", "auto", "solo", "compases", "bajo", "batería"] + (state?.tracks.map(\.name) ?? [])
    }

    static let numbers = ["un": 1, "uno": 1, "una": 1, "primera": 1, "primero": 1, "dos": 2, "segunda": 2, "segundo": 2, "tres": 3, "tercera": 3, "tercero": 3,
                          "cuatro": 4, "cuarta": 4, "cuarto": 4, "cinco": 5, "quinta": 5, "quinto": 5, "seis": 6, "sexta": 6, "sexto": 6,
                          "siete": 7, "septima": 7, "septimo": 7, "ocho": 8, "octava": 8, "octavo": 8]
    static let notes = ["do": 0, "re": 2, "mi": 4, "fa": 5, "sol": 7, "la": 9, "si": 11]
    static let noteNames = ["Do", "Do♯", "Re", "Mi♭", "Mi", "Fa", "Fa♯", "Sol", "La♭", "La", "Si♭", "Si"]
    static let sections = ["intro": "intro", "introduccion": "intro", "estrofa": "estrofa", "verso": "estrofa", "estribillo": "estribillo", "puente": "puente", "final": "final"]
    /// Otras formas de llamar a una pista, por si no se dice su nombre.
    static let synonyms: [[String]] = [["bateria", "baterias", "drums", "percusion", "ritmo", "tambores"], ["bajo", "bass", "bajos"], ["guitarra", "guitarras", "guitar"],
                                       ["teclas", "teclado", "teclados", "piano", "keys"], ["voz", "voces", "vocal", "cantante"], ["resto", "pads", "pad", "sintes", "sinte", "other"],
                                       ["instrumental", "instrumentos"]]

    /// Minúsculas, sin tildes ni signos.
    static func words(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "es_ES"))
            .split { !$0.isLetter && !$0.isNumber && $0 != "#" }.map(String.init)
    }

    /// La pista de la que se habla: «pista 3», su nombre o un sinónimo. Con dos posibles («Voz» y «Voz frases»), la que más palabras acierta.
    static func track(_ w: [String], _ tracks: [String]) -> Int? {
        if let i = w.firstIndex(where: { $0 == "pista" || $0 == "columna" }), i + 1 < w.count, let n = number(w[i + 1]), (1...tracks.count).contains(n) { return n - 1 }
        var best: (Int, Int)?
        for (t, name) in tracks.enumerated() {
            let parts = words(name)
            var hit = parts.filter { $0.count > 2 && w.contains($0) }.count * 2
            for g in synonyms where !Set(g).isDisjoint(with: parts) && !Set(g).isDisjoint(with: w) { hit += 1 }
            // A igualdad, el nombre más corto (dicho «voz», «Voz» antes que «Voz frases»): el primero que llega.
            if hit > 0, hit > (best?.1 ?? 0) { best = (t, hit) }
        }
        return best?.0
    }

    static func number(_ s: String) -> Int? { Int(s) ?? numbers[s] }

    /// nil: no se ha entendido (no se hace nada).
    public static func parse(_ text: String, state: RemoteState) -> Result? {
        let w = words(text)
        guard !w.isEmpty else { return nil }
        func has(_ any: String...) -> Bool { any.contains { w.contains($0) } }
        func phrase(_ p: String) -> Bool { (" " + w.joined(separator: " ") + " ").contains(" " + p + " ") }
        func one(_ c: RemoteCommand, _ said: String) -> Result { Result(commands: [c], said: said) }
        // «un» y «una» son artículos casi siempre: solo cuentan como número las cifras y el resto de palabras.
        let nums = w.compactMap { $0 == "un" || $0 == "una" ? nil : number($0) }
        let t = track(w, state.tracks.map(\.name))
        func name(_ t: Int) -> String { state.tracks[t].name }
        let much = has("mucho", "bastante", "muchisimo"), little = has("poco", "poquito", "pelin", "pelo")

        // Secuencia: antes que nada, porque lleva números y pista.
        if has("secuencia") {
            let digits = w.flatMap { x -> [Int] in Int(x) != nil ? x.compactMap(\.wholeNumberValue) : (x == "un" || x == "una" ? [] : numbers[x].map { [$0] } ?? []) }
            // «pista 3»: ese número no es un paso.
            var steps = digits
            if let i = w.firstIndex(where: { $0 == "pista" || $0 == "columna" }), i + 1 < w.count, let n = number(w[i + 1]), let j = steps.lastIndex(of: n) { steps.remove(at: j) }
            guard let t else { return nil }
            if has("quita", "para", "fuera") { return one(.param(target: "seq/\(t)/stop", value: 0), "\(name(t)): sin secuencia") }
            steps = steps.filter { (1...8).contains($0) }
            guard steps.count >= 2 else { return nil }
            return one(.param(target: "seq/\(t)/toggle/\(steps.map(String.init).joined(separator: "-"))", value: 0), "\(name(t)): secuencia \(steps.map(String.init).joined(separator: "-"))")
        }

        // AUTO.
        if has("estrellas", "estrella"), let n = nums.first ?? (has("una") ? 1 : nil), (1...5).contains(n) { return one(.param(target: "auto/rate", value: Double(n)), "\(n) ★") }
        if has("intensidad") {
            let up = has("mas", "sube"), down = has("menos", "baja")
            if up != down { return one(.param(target: "auto/nudge", value: up ? 1 : -1), up ? "Más intensidad" : "Menos intensidad") }
        }
        if has("auto", "automatico") {
            let off = has("apaga", "quita", "para", "fuera")
            return one(.param(target: "auto/on", value: off ? 0 : 1), off ? "AUTO apagado" : "AUTO encendido")
        }
        if has("drop") { return one(.param(target: "auto/drop", value: 1), "Drop") }
        if has("break", "breik") { return one(.param(target: "auto/break", value: 1), "Break") }
        if has("quieto") { return one(.param(target: "auto/hold", value: 1), "Quieto") }
        if t == nil, has("cambia") { return one(.param(target: "auto/change", value: 1), "Cambia ya") }

        // Escena y partes de la canción.
        if let i = w.firstIndex(of: "escena"), let n = nums.first, i <= w.count, (1...8).contains(n) { return one(.launchScene(scene: n - 1), "Escena \(n)") }
        if t == nil, let s = w.compactMap({ sections[$0] }).first { return one(.param(target: "section/\(s)", value: 1), s.prefix(1).uppercased() + s.dropFirst()) }

        // Tono: «en la menor», «sube el tono».
        if let i = w.firstIndex(where: { $0 == "mayor" || $0 == "menor" }), i > 0 {
            var j = i - 1, shift = 0
            if w[j] == "sostenido" { shift = 1; j -= 1 } else if w[j] == "bemol" { shift = -1; j -= 1 }
            if j >= 0, let n = notes[w[j]] {
                let tonic = (n + shift + 12) % 12
                return one(.setKey(tonic: tonic, minor: w[i] == "menor"), "\(noteNames[tonic]) \(w[i])")
            }
        }
        if has("tono", "semitono", "semitonos") {
            let up = has("sube", "arriba"), down = has("baja", "abajo")
            guard up != down else { return nil }
            let n = min(11, nums.first ?? 1), tonic = ((state.keyTonic + (up ? n : -n)) % 12 + 12) % 12
            return one(.setKey(tonic: tonic, minor: state.keyMinor), "Tono: \(noteNames[tonic]) \(state.keyMinor ? "menor" : "mayor")")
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

        // Con una pista delante.
        if let t {
            let track = state.tracks[t]
            var scene = nums.filter { (1...8).contains($0) }
            if let i = w.firstIndex(where: { $0 == "pista" || $0 == "columna" }), i + 1 < w.count, let n = number(w[i + 1]), let j = scene.firstIndex(of: n) { scene.remove(at: j) }
            if has("solo", "solamente", "sola") { return one(.setSolo(track: t, on: true), "Solo \(track.name)") }
            if has("para", "parar") { return one(.stopTrack(track: t), "\(track.name): parar") }
            // «baja el volumen del bajo» trae las dos palabras, y «bajo» no es «baja».
            let up = has("sube", "subir", "subele", "mas", "alta", "alto"), down = has("baja", "bajar", "bajale", "menos")
            if up != down {
                let d = (much ? 6.0 : little ? 1.5 : 3.0) * (up ? 1 : -1), v = min(6, max(-60, track.volumeDb + d))
                return one(.setVolume(track: t, db: v), "\(track.name): \(d > 0 ? "+" : "−")\(abs(d) == 1.5 ? "1,5" : "\(Int(abs(d)))") dB")
            }
            if has("quita", "quitar", "silencia", "calla", "fuera", "mutea", "sin") { return one(.setMute(track: t, on: true), "\(track.name): fuera") }
            if let n = scene.first {
                guard state.slots.indices.contains(t), state.slots[t].indices.contains(n - 1), state.slots[t][n - 1].status == "ready" else { return nil }
                var c: [RemoteCommand] = [.launch(track: t, scene: n - 1)]
                if track.mute { c.append(.setMute(track: t, on: false)) }
                return Result(commands: c, said: "\(track.name) \(n)")
            }
            if has("vuelve", "pon", "mete", "devuelve", "entra", "vuelva") {
                if track.mute { return one(.setMute(track: t, on: false), "\(track.name): dentro") }
                // Sin silenciar y callada: su primer clip.
                if track.playingSlot == nil, let s = state.slots[t].firstIndex(where: { $0.status == "ready" }) { return one(.launch(track: t, scene: s), "\(track.name) \(s + 1)") }
            }
            return nil
        }

        // Todo.
        if has("todas", "todos") || phrase("quita el solo") || phrase("sin solo") {
            if !has("para", "calla", "quita") || has("solo") {
                let c = state.tracks.enumerated().flatMap { i, x in (x.solo ? [RemoteCommand.setSolo(track: i, on: false)] : []) + (x.mute ? [.setMute(track: i, on: false)] : []) }
                return Result(commands: c, said: "Todas las pistas")
            }
        }
        if has("volumen", "master", "todo") {
            let up = has("sube"), down = has("baja")
            if up != down {
                let d = (much ? 6.0 : little ? 1.5 : 3.0) * (up ? 1 : -1)
                return one(.setMaster(db: min(6, max(-60, state.masterDb + d))), "Volumen \(d > 0 ? "+" : "−")\(abs(d) == 1.5 ? "1,5" : "\(Int(abs(d)))") dB")
            }
        }
        // «para» también es preposición: solo si va delante.
        if ["para", "parar", "stop", "silencio", "calla"].contains(w[0]) && w.count <= 3 { return one(.stopAll, "Parar todo") }
        if ["play", "arranca", "dale", "empieza", "toca"].contains(w[0]) && w.count <= 2 { return one(.play, "Play") }
        return nil
    }
}
