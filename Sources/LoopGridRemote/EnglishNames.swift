import Foundation

/// English for the Spanish names that songs already carry: tracks («Batería»), clips («angel Voz 4
/// (al revés)»), song parts («estribillo») and prepared landscapes. Only for showing them: files and
/// sessions keep the names they have, and roles are still guessed from those.
public enum EnglishNames {
    /// Whole words or phrases, the longest first.
    private static let table: [(String, String)] = [
        ("casi iguales", "near-identical"), ("casi igual", "near-identical"), ("octava arriba", "octave up"), ("octava abajo", "octave down"),
        ("medio tiempo", "half time"), ("al revés", "reversed"), ("sin graves", "no low end"), ("con cortes", "with cuts"), ("otro orden", "reordered"),
        ("solo platos", "cymbals only"), ("solo bombo", "kick only"), ("sin bombo", "no kick"), ("versión suave", "soft"),
        ("voz frases", "vocal phrases"), ("con voz", "with vocals"),
        ("batería", "drums"), ("baterías", "drums"), ("bajo", "bass"), ("bajos", "bass"), ("guitarra", "guitar"), ("guitarras", "guitars"),
        ("teclas", "keys"), ("teclado", "keys"), ("resto", "other"), ("voz", "vocals"), ("voces", "vocals"), ("percusión", "percussion"), ("sinte", "synth"),
        ("sintes", "synths"), ("instrumentos", "instruments"), ("librería", "library"), ("pista", "track"), ("frases", "phrases"),
        ("suelto", "sparse"), ("apagado", "muffled"), ("repetido", "repeated"), ("lento", "slow"), ("doble", "double"), ("parecido", "similar"),
        ("parecida", "similar"), ("libre", "free"), ("suave", "soft"), ("calma", "calm"), ("melódico", "melodic"), ("lleno", "full"),
        ("estrofa", "verse"), ("estribillo", "chorus"), ("puente", "bridge"), ("final", "ending"), ("parte", "section"),
        ("trozos", "slices"), ("trozo", "slice"), ("sintético", "synthetic"),
    ]
    private static let words = Dictionary(uniqueKeysWithValues: table)
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])("# + table.map { NSRegularExpression.escapedPattern(for: $0.0) }.sorted { $0.count > $1.count }.joined(separator: "|") + #")(?![\p{L}\p{N}])"#,
        options: .caseInsensitive)
    /// In a clip's name, only what LoopGrid's own tools write: the instrument and its number («Bajo 3»)
    /// and what is in brackets. The rest is the name of a song.
    private static let clip = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])(voz frases|batería|bajo|guitarra|teclas|resto|voz|percusión|sinte)(?= \d)|\([^()]*\)"#, options: .caseInsensitive)

    /// The label of a clone («Casi igual»); the session files keep the original.
    public static func clone(_ label: String) -> String {
        ["Casi igual": "Near clone", "Parecida": "Similar clone", "Libre": "Free clone"][label] ?? label
    }

    /// A track, a landscape or a kit: the whole name.
    public static func track(_ name: String) -> String { replace(name.precomposedStringWithCanonicalMapping, pattern) { english($0) } }

    public static func clip(_ name: String) -> String {
        replace(name.precomposedStringWithCanonicalMapping, clip) { $0.hasPrefix("(") ? track($0) : english($0) }
    }

    /// «intro», «estrofa»…: the raw names in `estructura.json`, which are also the ones in `param("section/…")`.
    public static func part(_ raw: String) -> String { words[raw] ?? raw }

    private static func english(_ s: String) -> String {
        guard let e = words[s.lowercased()] else { return s }
        if s.count > 1, s == s.uppercased() { return e.uppercased() }
        return s.first?.isUppercase == true ? e.prefix(1).uppercased() + e.dropFirst() : e
    }

    private static func replace(_ s: String, _ re: NSRegularExpression, _ f: (String) -> String) -> String {
        var out = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s), let o = Range(m.range, in: out) else { continue }
            out.replaceSubrange(o, with: f(String(s[r])))
        }
        return out
    }
}

/// English orders and searches, word by word into the Spanish that the parsers of `VoiceCommands` and
/// `NaturalSearch` read. Spanish goes through as it is, so both languages work.
public enum EnglishPhrases {
    /// `words`: lowercase, without accents. `table`: phrases (words joined with a space) to phrases; "" drops them.
    public static func spanish(_ words: [String], _ table: [String: String]) -> [String] {
        let w = words, longest = 4
        var out: [String] = []
        var i = 0
        while i < w.count {
            var done = false
            for n in stride(from: min(longest, w.count - i), through: 1, by: -1) {
                if let es = table[w[i..<(i + n)].joined(separator: " ")] {
                    out += es.split(separator: " ").map(String.init)
                    i += n
                    done = true
                    break
                }
            }
            if !done { out.append(w[i]); i += 1 }
        }
        return out
    }

    private static let notes = ["c": "do", "d": "re", "e": "mi", "f": "fa", "g": "sol", "a": "la", "b": "si"]

    /// «a minor», «f sharp minor», «b flat» → «la menor», «fa sostenido menor», «si bemol».
    public static func keys(_ words: [String]) -> [String] {
        var w = words
        for i in w.indices {
            guard let es = notes[w[i]], i + 1 < w.count, ["major", "minor", "sharp", "flat"].contains(w[i + 1]) else { continue }
            w[i] = es
        }
        return w.map { ["major": "mayor", "minor": "menor", "sharp": "sostenido", "flat": "bemol"][$0] ?? $0 }
    }
}
