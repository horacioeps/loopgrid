import Foundation
import LoopGridRemote

// Searching the library with normal phrases, offline: «bajo oscuro a 90», «algo que complemente
// a estas guitarras», «lo contrario de esto». The interpreter turns the phrase into a `SearchQuery`
// (type, tempo, key, traits, references and negations) using word tables that can
// be extended; `LibrarySearcher` (LibrarySearch.swift) ranks it with `Similarity`.

/// What was understood from the phrase.
public struct SearchQuery: Sendable, Equatable {
    public enum Mode: String, Sendable {
        /// What the phrase says and nothing more.
        case describe
        /// Similar to what is playing or to “this”.
        case similar
        /// The opposite of “this”: the same type, with the traits reversed.
        case opposite
        /// Something to complement what is playing: same tempo and key, the missing type and a timbre that fits.
        case complement
    }

    /// Traits measured in the audio.
    public enum Trait: String, CaseIterable, Sendable {
        case brightness, density, bass, level, tonalness

        public var high: String {
            switch self {
            case .brightness: return "bright"
            case .density: return "dense"
            case .bass: return "bassy"
            case .level: return "loud"
            case .tonalness: return "melodic"
            }
        }

        public var low: String {
            switch self {
            case .brightness: return "dark"
            case .density: return "sparse"
            case .bass: return "thin (little bass)"
            case .level: return "soft"
            case .tonalness: return "noisy"
            }
        }
    }

    public struct TraitWant: Sendable, Equatable {
        public var trait: Trait
        /// +1 more (bright, dense…), -1 less.
        public var direction: Int
        /// «más densa que la que suena»: against the reference, not against the whole library.
        public var relative: Bool
        /// 1 normal; «muy» raises it; hints from the name («femenina» → brightness) lower it.
        public var weight: Double

        public init(_ trait: Trait, _ direction: Int, relative: Bool = false, weight: Double = 1) {
            self.trait = trait
            self.direction = direction
            self.relative = relative
            self.weight = weight
        }
    }

    public var text: String = ""
    public var mode: Mode = .describe
    /// Types searched for (empty: any, or the missing ones for a complement).
    public var roles: [SampleRole] = []
    public var excludedRoles: [SampleRole] = []
    /// Types named as reference: «estas guitarras», «la batería».
    public var referenceRoles: [SampleRole] = []
    /// «esto», «este»: the chosen clip (`SearchContext.focus`).
    public var referenceFocus = false
    /// «lo que suena»: everything that is playing.
    public var referencePlaying = false
    public var bpm: Double?
    /// «a mitad de tempo», «al doble»: without counting half or double as the same.
    public var strictTempo = false
    public var key: MusicalKey?
    public var traits: [TraitWant] = []
    /// Words to look for in the name or song («female», «night-drive»).
    public var words: [String] = []
    public var excludedWords: [String] = []
    public var kind: SampleKind?
    /// What was understood, in plain words: “type bass · 90 BPM · dark”.
    public var understood: [String] = []

    public init(text: String = "") { self.text = text }

    public var isEmpty: Bool {
        mode == .describe && roles.isEmpty && excludedRoles.isEmpty && bpm == nil && key == nil && traits.isEmpty
            && words.isEmpty && kind == nil && referenceRoles.isEmpty && !referenceFocus && !referencePlaying
    }
}

/// What is playing when searching.
public struct SearchContext: Sendable {
    public var bpm: Double?
    public var key: MusicalKey?
    /// What is playing now (one per track).
    public var playing: [SampleFeatures]
    /// “this”: the chosen clip (that of the target track, or the last one touched).
    public var focus: SampleFeatures?
    /// Paths already in the session: they are not suggested.
    public var exclude: Set<String>

    public init(bpm: Double? = nil, key: MusicalKey? = nil, playing: [SampleFeatures] = [], focus: SampleFeatures? = nil,
                exclude: Set<String> = []) {
        self.bpm = bpm
        self.key = key
        self.playing = playing
        self.focus = focus
        self.exclude = exclude
    }
}

/// Hook for a language model (on the iPad or on the hub) that understands odder
/// phrases. None is plugged in: if one is set and returns a query, that one is used; if it returns
/// nil, the usual word interpreter.
public protocol SearchInterpreter: AnyObject {
    func interpret(_ text: String, context: SearchContext) -> SearchQuery?
}

public enum NaturalSearch {
    public static weak var languageModel: SearchInterpreter?

    // MARK: - Word tables (extend them here)

    /// Track types: those of the index (`SampleRole.words`) and the spoken ones.
    public static var roleWords: [(SampleRole, [String])] = {
        let extra: [SampleRole: [String]] = [
            .voz: ["cantante", "canto", "cantada", "coros", "rap", "rapeo", "vocalista", "letra", "frase", "frases"],
            .bateria: ["ritmo", "ritmos", "bombo", "caja", "redoble", "beatbox", "breakbeats"],
            .percusion: ["charles", "platos", "percusiones", "palmas", "pandereta", "cencerro", "shakers"],
            .bajo: ["subgrave", "subgraves", "contrabajo"],
            .teclas: ["pianos", "organos", "teclado", "teclados", "rhodes"],
            .guitarra: ["guitarrita", "guitarreo", "riff", "riffs", "acorde", "acordes", "rasgueo"],
            .sinte: ["sintetizador", "sintetizadores", "leads", "arpegio", "arpegios", "synthes"],
            .pad: ["colchon", "colchones", "cuerdas", "atmosfera", "atmosferas", "ambiente", "textura", "texturas", "fondo"],
            .instrumento: ["flauta", "saxo", "trompeta", "violin", "violines", "metales", "vientos"],
        ]
        return SampleRole.words.map { ($0.0, $0.1 + (extra[$0.0] ?? [])) }
    }()

    /// Adjectives → trait and direction.
    public static var traitWords: [String: (SearchQuery.Trait, Int)] = {
        var t: [String: (SearchQuery.Trait, Int)] = [:]
        func add(_ trait: SearchQuery.Trait, _ dir: Int, _ words: [String]) { for w in words { t[w] = (trait, dir) } }
        add(.brightness, 1, ["brillante", "brillantes", "brillo", "agudo", "aguda", "agudos", "agudas", "claro", "clara",
                             "claros", "claras", "aireado", "aireada", "abierto", "abierta", "cristalino", "cristalina",
                             "metalico", "metalica", "chispeante", "bright", "luminoso", "luminosa"])
        add(.brightness, -1, ["oscuro", "oscura", "oscuros", "oscuras", "oscuridad", "sombrio", "sombria", "apagado",
                              "apagada", "sordo", "sorda", "opaco", "opaca", "tenebroso", "tenebrosa", "calido", "calida",
                              "dark", "lofi", "turbio", "turbia"])
        add(.density, 1, ["denso", "densa", "densos", "densas", "densidad", "cargado", "cargada", "lleno", "llena",
                          "rapido", "rapida", "rapidos", "rapidas", "frenetico", "frenetica", "movido", "movida",
                          "nervioso", "nerviosa", "ocupado", "ocupada", "picado", "picada", "busy", "complejo", "compleja",
                          "redoblado", "trepidante"])
        add(.density, -1, ["suelto", "suelta", "sueltos", "sueltas", "sencillo", "sencilla", "simple", "espaciado",
                           "espaciada", "lento", "lenta", "lentos", "lentas", "pausado", "pausada", "minimal", "minimalista",
                           "escaso", "escasa", "sparse", "calmado", "calmada", "tranquilo", "tranquila", "relajado",
                           "relajada", "vacio", "vacia", "largo", "larga", "sostenido", "sostenida"])
        add(.bass, 1, ["grave", "graves", "gordo", "gorda", "gordos", "pesado", "pesada", "profundo", "profunda",
                       "contundente", "retumbante", "subby", "potente"])
        add(.bass, -1, ["fino", "fina", "finos", "finas", "delgado", "delgada", "ligero", "ligera", "finito", "finita"])
        add(.level, 1, ["fuerte", "fuertes", "intenso", "intensa", "energico", "energica", "agresivo", "agresiva",
                        "duro", "dura", "canero", "canera", "salvaje", "explosivo", "explosiva", "alto", "alta"])
        add(.level, -1, ["suave", "suaves", "flojo", "floja", "bajito", "bajita", "delicado", "delicada", "tenue",
                         "dulce", "intimo", "intima", "susurrado", "susurrada", "susurro"])
        add(.tonalness, 1, ["melodico", "melodica", "melodicos", "melodicas", "armonico", "armonica", "tonal", "cantabile"])
        add(.tonalness, -1, ["ruidoso", "ruidosa", "ruido", "atonal", "sucio", "sucia", "distorsionado", "distorsionada"])
        // «tranquilo» and «potente» say two things: they are added in `secondTraits`.
        return t
    }()

    /// Adjectives that also ask for a second, weaker trait.
    public static var secondTraits: [String: (SearchQuery.Trait, Int)] = [
        "tranquilo": (.level, -1), "tranquila": (.level, -1), "potente": (.level, 1), "agresivo": (.brightness, 1),
        "agresiva": (.brightness, 1), "calido": (.bass, 1), "calida": (.bass, 1),
    ]

    /// Words that do not show in the measures but do in names: looked up in the name and,
    /// if nothing has them, a similar trait is used instead (weaker).
    public static var nameWords: [String: (words: [String], fallback: (SearchQuery.Trait, Int)?)] = [
        "femenina": (["female", "fem", "girl", "woman", "mujer", "chica", "diva", "femenina", "she"], (.brightness, 1)),
        "femenino": (["female", "fem", "girl", "woman", "mujer", "chica", "diva", "femenina"], (.brightness, 1)),
        "masculina": (["male", "man", "guy", "hombre", "chico", "masculina"], (.brightness, -1)),
        "masculino": (["male", "man", "guy", "hombre", "chico", "masculina"], (.brightness, -1)),
        "coro": (["choir", "coro", "coros", "chant", "group"], nil),
        "acustica": (["acoustic", "acustica", "acustico", "nylon", "folk"], (.brightness, 1)),
        "acustico": (["acoustic", "acustica", "acustico", "nylon", "folk"], (.brightness, 1)),
        "electrica": (["electric", "elec", "dist", "distorted", "crunch", "rock", "overdrive"], (.tonalness, -1)),
        "distorsion": (["dist", "distorted", "fuzz", "crunch", "overdrive"], (.tonalness, -1)),
        "funky": (["funk", "funky", "wah"], (.density, 1)),
        "acid": (["acid", "303"], nil),
        "808": (["808"], (.bass, 1)),
        "house": (["house"], nil), "techno": (["techno"], nil), "rock": (["rock"], nil), "dub": (["dub"], nil),
        "hiphop": (["hiphop", "boombap", "hip"], nil), "trap": (["trap"], nil), "breaks": (["break", "breaks"], nil),
    ]

    static let complementWords: Set<String> = [
        "complemente", "complementen", "complementar", "complemento", "complementa", "complementaria", "complementario",
        "acompane", "acompanar", "acompanamiento", "acompana", "encaje", "encajar", "encaja", "pegue", "pega",
        "combine", "combinar", "combina", "case", "casar", "falta", "falte", "rellenar", "rellene", "completar",
        "complete", "completa", "sume", "sumar", "anada", "anadir", "debajo", "encima",
    ]
    static let similarWords: Set<String> = ["parecido", "parecida", "parecidos", "parecidas", "similar", "similares",
                                            "igual", "iguales", "mismo", "misma", "estilo", "linea", "rollo", "tipo"]
    static let oppositeWords: Set<String> = ["contrario", "contraria", "opuesto", "opuesta", "reves", "contraste",
                                             "distinto", "distinta", "diferente", "inverso", "inversa"]
    static let deixis: Set<String> = ["esto", "este", "esta", "estos", "estas", "eso", "ese", "esa", "esos", "esas", "aqui"]
    static let referenceCues: Set<String> = ["a", "al", "con", "como", "que", "para", "sobre", "encima", "debajo",
                                             "esto", "este", "esta", "estos", "estas", "eso", "ese", "esa", "esos", "esas"]
    static let articles: Set<String> = ["el", "la", "los", "las", "lo", "un", "una", "unos", "unas", "mi", "mis", "tu", "tus"]
    static let negations: Set<String> = ["no", "sin", "nada", "ni", "evita", "evitar", "excepto", "salvo", "quitando", "nunca"]
    static let stopwords: Set<String> = [
        "algo", "que", "de", "del", "a", "al", "en", "con", "y", "o", "para", "por", "el", "la", "los", "las", "lo", "un",
        "una", "unos", "unas", "mas", "menos", "muy", "bastante", "poco", "pon", "ponme", "dame", "busca", "buscame",
        "quiero", "necesito", "me", "te", "se", "le", "les", "sea", "sean", "este", "esta", "esto", "estos", "estas",
        "suena", "suenan", "sonando", "esta", "estan", "loop", "loops", "sample", "samples", "clip", "clips", "pista",
        "pistas", "tempo", "bpm", "tonalidad", "tono", "mayor", "menor", "sostenido", "bemol", "mitad", "doble", "medio",
        "vaya", "vayan", "va", "otro", "otra", "otros", "otras", "cosa", "cosas", "tipo", "como", "hay", "ya", "su", "sus",
        "mi", "tu", "favor", "ahora", "alguna", "alguno", "algun", "poner", "meter", "mete", "anade", "sobre", "encima",
        "ese", "esa", "eso", "esos", "esas", "aqui", "si", "pero", "tambien", "solo", "sola", "nada", "ni", "sin", "no",
        "lado", "parte", "seccion", "estilo", "linea", "rollo", "parecido", "parecida", "contrario", "contraria", "reves",
    ]

    static let noteNames: [String: Int] = ["do": 0, "re": 2, "mi": 4, "fa": 5, "sol": 7, "la": 9, "si": 11,
                                           "c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11]
    static let numberWords: [String: Int] = [
        "cuarenta": 40, "cincuenta": 50, "sesenta": 60, "setenta": 70, "ochenta": 80, "noventa": 90, "cien": 100,
        "ciento": 100, "doscientos": 200, "veinte": 20, "treinta": 30, "diez": 10, "once": 11, "doce": 12, "trece": 13,
        "catorce": 14, "quince": 15, "dieciseis": 16, "diecisiete": 17, "dieciocho": 18, "diecinueve": 19,
        "uno": 1, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9,
        "veintiuno": 21, "veintidos": 22, "veinticinco": 25,
    ]

    /// English searches, as the Spanish that `parse` reads. Words that names use in English («female»,
    /// «acid») and the ones already in the tables stay as they are.
    static let english: [String: String] = [
        "something": "algo", "some": "", "the": "", "an": "", "for": "para", "with": "con", "without": "sin", "that": "que", "not": "no", "but": "pero", "of": "de",
        "and": "y", "or": "o", "in": "en", "at": "a", "on": "sobre", "is": "", "are": "", "to": "a", "give me": "", "find": "", "find me": "", "i want": "", "i need": "", "me": "",
        "complements": "complemente", "complement": "complemente", "goes with": "vaya con", "go with": "vaya con", "goes well with": "vaya con", "fits": "encaje", "fit": "encaje",
        "fits with": "encaje con", "missing": "falta", "what is missing": "lo que falta", "like": "como", "similar to": "parecido a", "sounds like": "parecido a",
        "same": "mismo", "the same": "mismo", "opposite": "contrario", "the opposite of": "lo contrario de", "different": "distinto", "different from": "distinto a",
        "this": "esto", "these": "estos", "that one": "eso", "what is playing": "lo que suena", "what s playing": "lo que suena", "whats playing": "lo que suena", "playing": "sonando", "now": "ahora",
        "more": "mas", "less": "menos", "very": "muy", "really": "muy", "than": "que", "than this": "que esto", "not too": "no muy", "a bit": "poco", "nothing": "nada",
        "faster": "mas rapido", "slower": "mas lento", "darker": "mas oscuro", "brighter": "mas brillante", "softer": "mas suave", "louder": "mas fuerte", "busier": "mas denso",
        "bright": "brillante", "dark": "oscuro", "warm": "calido", "muffled": "apagado", "metallic": "metalico", "airy": "aireado", "clear": "claro",
        "dense": "denso", "busy": "denso", "fast": "rapido", "slow": "lento", "complex": "complejo", "sparse": "suelto", "loose": "suelto", "calm": "tranquilo", "quiet": "suave",
        "relaxed": "relajado", "simple": "sencillo", "empty": "vacio", "long": "largo", "deep": "profundo", "heavy": "pesado", "fat": "gordo", "thin": "fino", "light": "ligero",
        "low end": "graves", "lows": "graves", "powerful": "potente", "loud": "fuerte", "strong": "fuerte", "intense": "intenso", "aggressive": "agresivo", "hard": "duro",
        "soft": "suave", "gentle": "suave", "delicate": "delicado", "sweet": "dulce", "whispered": "susurrado", "melodic": "melodico", "harmonic": "armonico", "noisy": "ruidoso",
        "dirty": "sucio", "distorted": "distorsion", "voices": "voces", "singer": "cantante", "singing": "canto", "rhythm": "ritmo", "snare": "caja", "claps": "palmas",
        "cymbals": "platos", "keyboard": "teclado", "keyboards": "teclados", "chords": "acordes", "synthesizer": "sintetizador", "arpeggio": "arpegio", "background": "fondo",
        "trumpets": "trompeta", "male": "masculina", "electric": "electrica", "acoustic": "acustica", "half": "mitad", "half time": "medio tiempo", "half the tempo": "mitad de tempo",
        "double": "doble", "key": "tonalidad", "key of": "tonalidad de", "same tempo": "mismo tempo", "same key": "misma tonalidad", "one shot": "one shot",
        "forty": "cuarenta", "fifty": "cincuenta", "sixty": "sesenta", "seventy": "setenta", "eighty": "ochenta", "ninety": "noventa", "hundred": "cien",
        "a hundred": "cien", "one hundred": "cien", "twenty": "veinte", "thirty": "treinta", "ten": "diez",
    ]
    /// English articles and links that would read as Spanish: «a bass» is not «al bajo».
    private static let englishNouns: Set<String> = ["bass", "guitar", "guitars", "drums", "drum", "voice", "vocal", "vocals", "synth", "synths", "keys", "loop", "sample", "clip", "beat", "pad", "piano"]

    static func fromEnglish(_ tok: [String]) -> [String] {
        // Spanish says it otherwise: only with an English word that is not also in Spanish use.
        let spoken = tok.contains { english[$0] != nil && !["me", "simple", "or", "an", "is"].contains($0) } || tok.contains(where: englishNouns.contains) && tok.first == "a"
        guard spoken else { return tok }
        var w = EnglishPhrases.keys(tok)
        // «in A», «key of D»: the note alone. «a» anywhere else is the article.
        for i in w.indices.dropFirst() where i == w.count - 1 && w[i].count == 1 && ["in", "of"].contains(w[i - 1]) {
            w[i] = ["c": "do", "d": "re", "e": "mi", "f": "fa", "g": "sol", "a": "la", "b": "si"][w[i]] ?? w[i]
        }
        w = w.enumerated().filter { i, x in x != "a" || i + 1 < w.count && ["hundred", "bit"].contains(w[i + 1]) }.map(\.element)
        // «ninety five» → «noventa y cinco».
        let units = ["one": "uno", "two": "dos", "three": "tres", "four": "cuatro", "five": "cinco", "six": "seis", "seven": "siete", "eight": "ocho", "nine": "nueve"]
        var out: [String] = []
        for x in w {
            if let u = units[x], let last = out.last, last.hasSuffix("ty") { out += ["y", u] } else { out.append(x) }
        }
        return EnglishPhrases.spanish(out, english)
    }

    // MARK: - Interpreter

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")).lowercased()
    }

    /// Words of the phrase: no accents, lowercase; «#» stays (F#m).
    static func tokenize(_ text: String) -> [String] {
        // «ñ» → «n» before folding («caña» → «cana»), and «90bpm» → «90 bpm».
        let spaced = text.replacingOccurrences(of: #"(\d)([a-zA-Z])"#, with: "$1 $2", options: .regularExpression)
        return fold(spaced).split { !$0.isLetter && !$0.isNumber && $0 != "#" }.map(String.init)
    }

    public static func parse(_ text: String, context: SearchContext = SearchContext()) -> SearchQuery {
        if let lm = languageModel, let q = lm.interpret(text, context: context) { return q }
        var q = SearchQuery(text: text)
        let tok = fromEnglish(tokenize(text))
        var used = Set<Int>()

        // Track types (also «guitarras» or «el bajo»), with their position.
        var roleAt: [(Int, SampleRole)] = []
        for (i, w) in tok.enumerated() {
            if let r = roleWords.first(where: { $0.1.contains(w) })?.0 { roleAt.append((i, r)) }
        }

        func negated(_ i: Int) -> Bool {
            // «sin X», «no muy X», «nada de X», «que no sea X»: a negation at most three words before.
            let from = max(0, i - 3)
            for j in stride(from: i - 1, through: from, by: -1) {
                if negations.contains(tok[j]) { return true }
                // Another content word cuts the scope: «sin voz brillante» negates the voice, not the brightness.
                if roleWords.contains(where: { $0.1.contains(tok[j]) }) || traitWords[tok[j]] != nil { return false }
            }
            return false
        }

        func isReference(_ i: Int) -> Bool {
            // «a estas guitarras», «con la batería», «que el bajo»: cue + optional article/demonstrative.
            var j = i - 1
            while j >= 0, articles.contains(tok[j]) { j -= 1 }
            guard j >= 0 else { return false }
            if referenceCues.contains(tok[j]) {
                // «que» right after the searched type («bajo que …») does not count: a type is needed before.
                if tok[j] == "que" || tok[j] == "como" { return roleAt.contains { $0.0 < j } || j > 0 && complementWords.contains(tok[j - 1]) }
                return true
            }
            return false
        }

        for (i, r) in roleAt {
            used.insert(i)
            if negated(i) {
                if !q.excludedRoles.contains(r) { q.excludedRoles.append(r) }
            } else if isReference(i) {
                if !q.referenceRoles.contains(r) { q.referenceRoles.append(r) }
            } else if !q.roles.contains(r) {
                q.roles.append(r)
            }
        }

        // Modo.
        let joined = " " + tok.joined(separator: " ") + " "
        if tok.contains(where: complementWords.contains) || joined.contains(" vaya con ") || joined.contains(" vaya bien ") {
            q.mode = .complement
        }
        if tok.contains(where: oppositeWords.contains) || joined.contains(" al reves ") { q.mode = .opposite }
        else if tok.contains(where: similarWords.contains) && !joined.contains(" mismo tempo ") && !joined.contains(" misma tonalidad ") {
            if q.mode != .complement { q.mode = .similar }
        }
        if joined.contains(" como esto ") || joined.contains(" como este ") || joined.contains(" como esta ")
            || joined.contains(" otro asi ") || joined.contains(" otra asi ") { q.mode = .similar }

        // References to what is playing.
        if tok.contains(where: { deixis.contains($0) }) {
            // «estas guitarras» is already a type reference; «esto» alone, the chosen clip.
            let bare = tok.enumerated().contains { i, w in
                deixis.contains(w) && !(i + 1 < tok.count && roleWords.contains { $0.1.contains(tok[i + 1]) })
            }
            if bare { q.referenceFocus = true }
        }
        if joined.contains(" lo que suena ") || joined.contains(" que suena ") || joined.contains(" que suenan ")
            || joined.contains(" esta sonando ") || joined.contains(" estan sonando ") || joined.contains(" lo de ahora ") {
            q.referencePlaying = true
        }

        // Tempo: «a 90», «90 bpm», «noventa», «a mitad de tempo», «al doble».
        var i = 0
        while i < tok.count {
            let w = tok[i]
            if let n = Double(w), n >= 40, n <= 240, !(i > 0 && ["en", "tono"].contains(tok[i - 1])) {
                q.bpm = n
                used.insert(i)
            } else if let n = numberWords[w], n >= 40 || (n == 100) {
                // «ciento veinte», «noventa y cinco»
                var total = n
                var j = i + 1
                while j < tok.count {
                    if tok[j] == "y", j + 1 < tok.count, let u = numberWords[tok[j + 1]], u < 10 { total += u; j += 2; continue }
                    if let u = numberWords[tok[j]], u < 100, total >= 100 { total += u; j += 1; continue }
                    break
                }
                if total >= 40, total <= 240 { q.bpm = Double(total); for k in i..<j { used.insert(k) } }
                i = j
                continue
            }
            i += 1
        }
        let half = joined.contains(" mitad ") || joined.contains(" medio tiempo ") || joined.contains(" half ")
        let double = joined.contains(" doble ") || joined.contains(" double ")
        if q.bpm == nil, let base = context.bpm, half || double {
            q.bpm = half ? base / 2 : base * 2
            q.strictTempo = true
        }
        if joined.contains(" mismo tempo ") || joined.contains(" a tempo ") { q.bpm = q.bpm ?? context.bpm }

        // Key: «en re menor», «en Dm», «en fa sostenido», «tonalidad de la».
        for (i, w) in tok.enumerated() {
            let keyCue = i > 0 && ["en", "tono", "tonalidad", "de"].contains(tok[i - 1])
                && (tok[i - 1] != "de" || i > 1 && ["tono", "tonalidad"].contains(tok[i - 2]))
            if let pc = noteNames[w], keyCue || w.count == 2 && ["re", "do", "fa", "sol"].contains(w) && i + 1 < tok.count
                && ["menor", "mayor"].contains(tok[i + 1]) {
                // «la» and «si» only with «mayor», «menor», «sostenido» or «bemol» after, or at the end.
                let next = i + 1 < tok.count ? tok[i + 1] : ""
                let mods = ["mayor", "menor", "sostenido", "bemol", "#", "m"]
                if ["la", "si", "mi", "a", "e"].contains(w), !(mods.contains(next) || next.isEmpty) { continue }
                if roleWords.contains(where: { $0.1.contains(next) }) { continue }
                var tonic = pc
                var k = i + 1
                if k < tok.count, tok[k] == "sostenido" || tok[k] == "#" { tonic += 1; k += 1 }
                else if k < tok.count, tok[k] == "bemol" { tonic -= 1; k += 1 }
                let minor = k < tok.count && (tok[k] == "menor" || tok[k] == "m")
                q.key = MusicalKey(tonic: (tonic + 12) % 12, mode: minor ? .minor : .major)
                for u in i..<min(tok.count, k + 1) { used.insert(u) }
                break
            }
            // «Dm», «F#m», «Bb», «am»: English notation written together (two or three letters).
            if w.count >= 2, w.count <= 3, let first = w.first, "abcdefg".contains(first),
               w.dropFirst().allSatisfy({ "#bm".contains($0) }), w != "bb" || keyCue, let k = MusicalKey.parse(w.prefix(1).uppercased() + w.dropFirst()) {
                q.key = k
                used.insert(i)
                break
            }
        }

        // Traits: «oscuro», «más densa que…», «sin graves», «no muy brillante».
        for (i, w) in tok.enumerated() {
            var hit = traitWords[w]
            var weight = 1.0
            // «sin graves», «con graves», «con brillo»: also as a trait.
            if hit == nil { continue }
            if i > 0, tok[i - 1] == "muy" || tok[i - 1] == "bien" || tok[i - 1] == "super" { weight = 1.5 }
            let prev = (max(0, i - 3)..<i).map { tok[$0] }
            var relative = false
            if prev.contains("mas") || prev.contains("menos") {
                relative = true
                if prev.contains("menos") { hit!.1 = -hit!.1 }
            }
            if negated(i) { hit!.1 = -hit!.1; weight *= 0.6 }
            // «sin graves» → little low end (the negation has already flipped it).
            used.insert(i)
            let want = SearchQuery.TraitWant(hit!.0, hit!.1, relative: relative, weight: weight)
            if !q.traits.contains(where: { $0.trait == want.trait }) { q.traits.append(want) }
            if let second = secondTraits[w], !q.traits.contains(where: { $0.trait == second.0 }) {
                q.traits.append(.init(second.0, negated(i) ? -second.1 : second.1, relative: relative, weight: 0.5))
            }
        }
        // «más rápido que esto», «más lento»: it is density; «más lento» alone does not touch the tempo.

        // One-shot hit or loop.
        if tok.contains(where: { ["golpe", "golpes", "oneshot", "disparo", "hit", "hits"].contains($0) })
            || joined.contains(" one shot ") { q.kind = .oneShot }

        // Name words: «femenina» → female…; anything else that is not filler, to the name as is.
        for (i, w) in tok.enumerated() where !used.contains(i) {
            if let nw = nameWords[w] {
                if negated(i) { q.excludedWords += nw.words; continue }
                q.words += nw.words
                if let fb = nw.fallback, !q.traits.contains(where: { $0.trait == fb.0 }) {
                    q.traits.append(.init(fb.0, fb.1, weight: 0.45))
                }
                used.insert(i)
                continue
            }
            if stopwords.contains(w) || complementWords.contains(w) || similarWords.contains(w) || oppositeWords.contains(w)
                || deixis.contains(w) || negations.contains(w) || w.count < 3 || Double(w) != nil || numberWords[w] != nil
                || ["golpe", "golpes", "oneshot", "shot", "one", "hit", "hits", "ritmo"].contains(w) || noteNames[w] != nil { continue }
            if negated(i) { q.excludedWords.append(w) } else { q.words.append(w) }
        }

        // Without “this” or a reference type: “the opposite”/“similar” go against the chosen clip.
        if (q.mode == .opposite || q.mode == .similar), q.referenceRoles.isEmpty, !q.referencePlaying { q.referenceFocus = true }
        if q.mode == .complement, q.referenceRoles.isEmpty, !q.referenceFocus { q.referencePlaying = true }

        q.understood = describe(q)
        return q
    }

    static func describe(_ q: SearchQuery) -> [String] {
        var out: [String] = []
        switch q.mode {
        case .complement: out.append("complement")
        case .similar: out.append("similar")
        case .opposite: out.append("the opposite")
        case .describe: break
        }
        if !q.roles.isEmpty { out.append(q.roles.map { $0.title.lowercased() }.joined(separator: " or ")) }
        if !q.excludedRoles.isEmpty { out.append("without " + q.excludedRoles.map { $0.title.lowercased() }.joined(separator: " or ")) }
        if !q.referenceRoles.isEmpty { out.append("compared to " + q.referenceRoles.map { $0.title.lowercased() }.joined(separator: " and ")) }
        else if q.referenceFocus { out.append("compared to “this”") }
        else if q.referencePlaying { out.append("compared to what's playing") }
        if let b = q.bpm { out.append("\(Int(b.rounded())) BPM" + (q.strictTempo ? " exactly" : "")) }
        if let k = q.key { out.append("in \(k.short)") }
        for t in q.traits where t.weight >= 0.5 {
            let word = t.direction > 0 ? t.trait.high : t.trait.low
            out.append(t.relative ? "more \(word.replacingOccurrences(of: " (little bass)", with: ""))" : word)
        }
        if q.kind == .oneShot { out.append("one-shot") }
        if !q.words.isEmpty { out.append("name: " + q.words.prefix(3).joined(separator: "/")) }
        return out
    }
}
