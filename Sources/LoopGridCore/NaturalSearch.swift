import Foundation

// Buscar en la librería con frases normales, sin red: «bajo oscuro a 90», «algo que complemente
// a estas guitarras», «lo contrario de esto». El intérprete pasa la frase a una `SearchQuery`
// (tipo, tempo, tonalidad, rasgos, referencias y negaciones) con tablas de palabras que se
// pueden ampliar; `LibrarySearcher` (LibrarySearch.swift) la ordena con `Similarity`.

/// Lo que se ha entendido de la frase.
public struct SearchQuery: Sendable, Equatable {
    public enum Mode: String, Sendable {
        /// Lo que dice la frase y ya está.
        case describe
        /// Parecido a lo que suena o a «esto».
        case similar
        /// Lo contrario de «esto»: el mismo tipo, con los rasgos al revés.
        case opposite
        /// Que complemente a lo que suena: mismo tempo y tonalidad, el tipo que falta y timbre que no choque.
        case complement
    }

    /// Rasgos medidos en el audio.
    public enum Trait: String, CaseIterable, Sendable {
        case brightness, density, bass, level, tonalness

        public var high: String {
            switch self {
            case .brightness: return "brillante"
            case .density: return "densa"
            case .bass: return "con graves"
            case .level: return "fuerte"
            case .tonalness: return "melódica"
            }
        }

        public var low: String {
            switch self {
            case .brightness: return "oscura"
            case .density: return "suelta"
            case .bass: return "fina (pocos graves)"
            case .level: return "suave"
            case .tonalness: return "ruidosa"
            }
        }
    }

    public struct TraitWant: Sendable, Equatable {
        public var trait: Trait
        /// +1 más (brillante, densa…), -1 menos.
        public var direction: Int
        /// «más densa que la que suena»: frente a la referencia, no frente a toda la librería.
        public var relative: Bool
        /// 1 normal; «muy» lo sube; las pistas de nombre («femenina» → brillo) lo bajan.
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
    /// Tipos que se buscan (vacío: cualquiera, o los que falten si es complemento).
    public var roles: [SampleRole] = []
    public var excludedRoles: [SampleRole] = []
    /// Tipos nombrados como referencia: «estas guitarras», «la batería».
    public var referenceRoles: [SampleRole] = []
    /// «esto», «este»: el clip elegido (`SearchContext.focus`).
    public var referenceFocus = false
    /// «lo que suena»: todo lo que suena.
    public var referencePlaying = false
    public var bpm: Double?
    /// «a mitad de tempo», «al doble»: sin contar la mitad o el doble como igual.
    public var strictTempo = false
    public var key: MusicalKey?
    public var traits: [TraitWant] = []
    /// Palabras a buscar en el nombre o la canción («female», «night-drive»).
    public var words: [String] = []
    public var excludedWords: [String] = []
    public var kind: SampleKind?
    /// Lo entendido, en llano: «tipo bajo · 90 BPM · oscura».
    public var understood: [String] = []

    public init(text: String = "") { self.text = text }

    public var isEmpty: Bool {
        mode == .describe && roles.isEmpty && excludedRoles.isEmpty && bpm == nil && key == nil && traits.isEmpty
            && words.isEmpty && kind == nil && referenceRoles.isEmpty && !referenceFocus && !referencePlaying
    }
}

/// Lo que suena cuando se busca.
public struct SearchContext: Sendable {
    public var bpm: Double?
    public var key: MusicalKey?
    /// Lo que suena ahora (uno por pista).
    public var playing: [SampleFeatures]
    /// «esto»: el clip elegido (el de la pista de destino, o el último tocado).
    public var focus: SampleFeatures?
    /// Rutas que ya están en la sesión: no se proponen.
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

/// Enganche para un modelo de lenguaje (en el iPad o en el hub) que entienda frases más
/// raras. No hay ninguno puesto: si se pone y devuelve una consulta, se usa esa; si devuelve
/// nil, el intérprete de palabras de siempre.
public protocol SearchInterpreter: AnyObject {
    func interpret(_ text: String, context: SearchContext) -> SearchQuery?
}

public enum NaturalSearch {
    public static weak var languageModel: SearchInterpreter?

    // MARK: - Tablas de palabras (se amplían aquí)

    /// Tipos de pista: las del índice (`SampleRole.words`) y las de hablar.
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

    /// Adjetivos → rasgo y dirección.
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
        // «tranquilo» y «potente» dicen dos cosas: se añaden en `secondTraits`.
        return t
    }()

    /// Adjetivos que además piden un segundo rasgo, más flojo.
    public static var secondTraits: [String: (SearchQuery.Trait, Int)] = [
        "tranquilo": (.level, -1), "tranquila": (.level, -1), "potente": (.level, 1), "agresivo": (.brightness, 1),
        "agresiva": (.brightness, 1), "calido": (.bass, 1), "calida": (.bass, 1),
    ]

    /// Palabras que no salen en las medidas pero sí en los nombres: se buscan en el nombre y,
    /// si nada las tiene, se tira de un rasgo que se le parezca (más flojo).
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

    // MARK: - Intérprete

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es")).lowercased()
    }

    /// Palabras de la frase: sin tildes, en minúscula; «#» se queda (F#m).
    static func tokenize(_ text: String) -> [String] {
        // «ñ» → «n» antes de doblar («caña» → «cana»), y «90bpm» → «90 bpm».
        let spaced = text.replacingOccurrences(of: #"(\d)([a-zA-Z])"#, with: "$1 $2", options: .regularExpression)
        return fold(spaced).split { !$0.isLetter && !$0.isNumber && $0 != "#" }.map(String.init)
    }

    public static func parse(_ text: String, context: SearchContext = SearchContext()) -> SearchQuery {
        if let lm = languageModel, let q = lm.interpret(text, context: context) { return q }
        var q = SearchQuery(text: text)
        let tok = tokenize(text)
        var used = Set<Int>()

        // Tipos de pista (también «guitarras» o «el bajo»), con su posición.
        var roleAt: [(Int, SampleRole)] = []
        for (i, w) in tok.enumerated() {
            if let r = roleWords.first(where: { $0.1.contains(w) })?.0 { roleAt.append((i, r)) }
        }

        func negated(_ i: Int) -> Bool {
            // «sin X», «no muy X», «nada de X», «que no sea X»: una negación como mucho tres palabras antes.
            let from = max(0, i - 3)
            for j in stride(from: i - 1, through: from, by: -1) {
                if negations.contains(tok[j]) { return true }
                // Otra palabra de contenido corta el alcance: «sin voz brillante» niega la voz, no el brillo.
                if roleWords.contains(where: { $0.1.contains(tok[j]) }) || traitWords[tok[j]] != nil { return false }
            }
            return false
        }

        func isReference(_ i: Int) -> Bool {
            // «a estas guitarras», «con la batería», «que el bajo»: cue + artículo/demostrativo opcional.
            var j = i - 1
            while j >= 0, articles.contains(tok[j]) { j -= 1 }
            guard j >= 0 else { return false }
            if referenceCues.contains(tok[j]) {
                // «que» justo detrás del tipo buscado («bajo que …») no cuenta: hace falta un tipo antes.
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

        // Referencias a lo que suena.
        if tok.contains(where: { deixis.contains($0) }) {
            // «estas guitarras» ya es referencia de tipo; «esto» solo, el clip elegido.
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

        // Tonalidad: «en re menor», «en Dm», «en fa sostenido», «tonalidad de la».
        for (i, w) in tok.enumerated() {
            let keyCue = i > 0 && ["en", "tono", "tonalidad", "de"].contains(tok[i - 1])
                && (tok[i - 1] != "de" || i > 1 && ["tono", "tonalidad"].contains(tok[i - 2]))
            if let pc = noteNames[w], keyCue || w.count == 2 && ["re", "do", "fa", "sol"].contains(w) && i + 1 < tok.count
                && ["menor", "mayor"].contains(tok[i + 1]) {
                // «la» y «si» solo con «mayor», «menor», «sostenido» o «bemol» detrás, o al final.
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
            // «Dm», «F#m», «Bb», «am»: notación inglesa pegada (dos o tres letras).
            if w.count >= 2, w.count <= 3, let first = w.first, "abcdefg".contains(first),
               w.dropFirst().allSatisfy({ "#bm".contains($0) }), w != "bb" || keyCue, let k = MusicalKey.parse(w.prefix(1).uppercased() + w.dropFirst()) {
                q.key = k
                used.insert(i)
                break
            }
        }

        // Rasgos: «oscuro», «más densa que…», «sin graves», «no muy brillante».
        for (i, w) in tok.enumerated() {
            var hit = traitWords[w]
            var weight = 1.0
            // «sin graves», «con graves», «con brillo»: también como rasgo.
            if hit == nil { continue }
            if i > 0, tok[i - 1] == "muy" || tok[i - 1] == "bien" || tok[i - 1] == "super" { weight = 1.5 }
            let prev = (max(0, i - 3)..<i).map { tok[$0] }
            var relative = false
            if prev.contains("mas") || prev.contains("menos") {
                relative = true
                if prev.contains("menos") { hit!.1 = -hit!.1 }
            }
            if negated(i) { hit!.1 = -hit!.1; weight *= 0.6 }
            // «sin graves» → pocos graves (la negación ya lo ha dado la vuelta).
            used.insert(i)
            let want = SearchQuery.TraitWant(hit!.0, hit!.1, relative: relative, weight: weight)
            if !q.traits.contains(where: { $0.trait == want.trait }) { q.traits.append(want) }
            if let second = secondTraits[w], !q.traits.contains(where: { $0.trait == second.0 }) {
                q.traits.append(.init(second.0, negated(i) ? -second.1 : second.1, relative: relative, weight: 0.5))
            }
        }
        // «más rápido que esto», «más lento»: es densidad; «más lento» sin otra cosa no toca el tempo.

        // Golpe suelto o loop.
        if tok.contains(where: { ["golpe", "golpes", "oneshot", "disparo", "hit", "hits"].contains($0) })
            || joined.contains(" one shot ") { q.kind = .oneShot }

        // Palabras de nombre: «femenina» → female…; lo demás que no sea relleno, al nombre tal cual.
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

        // Sin «esto» ni tipo de referencia: «lo contrario»/«parecido» van contra el clip elegido.
        if (q.mode == .opposite || q.mode == .similar), q.referenceRoles.isEmpty, !q.referencePlaying { q.referenceFocus = true }
        if q.mode == .complement, q.referenceRoles.isEmpty, !q.referenceFocus { q.referencePlaying = true }

        q.understood = describe(q)
        return q
    }

    static func describe(_ q: SearchQuery) -> [String] {
        var out: [String] = []
        switch q.mode {
        case .complement: out.append("complemento")
        case .similar: out.append("parecido")
        case .opposite: out.append("lo contrario")
        case .describe: break
        }
        if !q.roles.isEmpty { out.append(q.roles.map { $0.title.lowercased() }.joined(separator: " o ")) }
        if !q.excludedRoles.isEmpty { out.append("sin " + q.excludedRoles.map { $0.title.lowercased() }.joined(separator: " ni ")) }
        if !q.referenceRoles.isEmpty { out.append("frente a " + q.referenceRoles.map { $0.title.lowercased() }.joined(separator: " y ")) }
        else if q.referenceFocus { out.append("frente a «esto»") }
        else if q.referencePlaying { out.append("frente a lo que suena") }
        if let b = q.bpm { out.append("\(Int(b.rounded())) BPM" + (q.strictTempo ? " justos" : "")) }
        if let k = q.key { out.append("en \(k.short)") }
        for t in q.traits where t.weight >= 0.5 {
            let word = t.direction > 0 ? t.trait.high : t.trait.low
            out.append(t.relative ? "más \(word.replacingOccurrences(of: " (pocos graves)", with: ""))" : word)
        }
        if q.kind == .oneShot { out.append("golpe suelto") }
        if !q.words.isEmpty { out.append("nombre: " + q.words.prefix(3).joined(separator: "/")) }
        return out
    }
}
