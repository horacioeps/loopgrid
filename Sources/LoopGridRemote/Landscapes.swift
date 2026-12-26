import Foundation

/// PAISAJES: fotos de lo que ha sonado (qué clip en cada pista) y las transiciones entre ellas,
/// con su nota. Las calcula quien suena (el Mac en Mando, el iPad en Autónomo) y van en
/// `RemoteState.landscapes`. Compacto: cada paisaje dice solo la escena de cada pista; el nombre
/// y la forma de onda de esa casilla ya están en `RemoteState.slots`.
///
/// Órdenes: `param("scape/launch", id)` lo lanza (como una escena), `param("scape/star", id)`
/// pone o quita la estrella a mano y `param("scape/forget", id)` lo olvida. TRAVESÍA: `scape/travel/…`
/// (ver `RemoteTravel`).
public struct RemoteLandscapes: Codable, Sendable, Equatable {
    public struct Scape: Codable, Sendable, Equatable, Identifiable {
        public var id: Int
        /// Número de orden (1, 2, 3…): el que se ve en la miniatura.
        public var number: Int
        /// Escena que suena en cada pista: -1 callada, -2 el clip ya no está en la sesión.
        public var scenes: [Int]
        /// Estrellas de AUTO (0 = ninguna).
        public var stars: Int
        /// Estrella puesta a mano en el paisaje.
        public var favorite: Bool?
        public var bpm: Double
        public var key: String
        /// Pistas con algún efecto encendido (máscara de 8 bits).
        public var fx: Int?
        /// Nivel de energía ×10 (0-100), para la vista tiempo × energía. Opcional: un Mac de antes no lo manda.
        public var energy: Int?
        /// De dónde sale, si es de los preparados: «Estribillo», «Calma»… Opcional: un Mac de antes no lo manda.
        public var title: String?

        enum CodingKeys: String, CodingKey {
            case id, number = "n", scenes = "sc", stars = "st", favorite = "fav", bpm, key = "k", fx, energy = "e", title = "t"
        }

        public init(id: Int, number: Int, scenes: [Int], stars: Int, favorite: Bool?, bpm: Double, key: String, fx: Int?,
                    energy: Int? = nil, title: String? = nil) {
            self.title = title
            self.energy = energy
            self.id = id
            self.number = number
            self.scenes = scenes
            self.stars = stars
            self.favorite = favorite
            self.bpm = bpm
            self.key = key
            self.fx = fx
        }

        public var isFavorite: Bool { favorite ?? false }
        /// De las mejores: estrella a mano o 4★ o más en AUTO.
        public var isBest: Bool { isFavorite || stars >= 4 }
        public var trackCount: Int { scenes.filter { $0 != -1 }.count }
    }

    /// Una transición: vivida (se pasó de `a` a `b`) o posible entre dos paisajes cercanos.
    public struct Link: Codable, Sendable, Equatable, Identifiable {
        public var a: Int
        public var b: Int
        /// 0...100
        public var score: Int
        /// Veces que se pasó de `a` a `b` (0 = posible, sin vivir).
        public var lived: Int
        /// Nota de cada parte, 0-100 (ver `Part`); -1 si no se pudo medir.
        public var parts: [Int]
        /// Datos para la frase del porqué (ver `Fact`).
        public var facts: [Int]

        enum CodingKeys: String, CodingKey { case a, b, score = "s", lived = "n", parts = "p", facts = "f" }

        public init(a: Int, b: Int, score: Int, lived: Int, parts: [Int], facts: [Int]) {
            self.a = a
            self.b = b
            self.score = score
            self.lived = lived
            self.parts = parts
            self.facts = facts
        }

        public var id: String { "\(a)>\(b)" }

        public func part(_ p: Part) -> Int? {
            parts.indices.contains(p.rawValue) && parts[p.rawValue] >= 0 ? parts[p.rawValue] : nil
        }

        public func fact(_ f: Fact) -> Int? {
            facts.indices.contains(f.rawValue) && facts[f.rawValue] != Fact.none ? facts[f.rawValue] : nil
        }

        /// El porqué en una frase corta: «Misma tonalidad, la energía sube un poco (+20 %), cambian 2 pistas…».
        public var reason: String { RemoteLandscapes.reason(self) }
    }

    /// Las partes de la nota, en este orden en `Link.parts`.
    public enum Part: Int, CaseIterable, Sendable {
        case key, energy, tracks, timbre, history, splice

        public var title: String {
            switch self {
            case .key: return "Tonalidad"
            case .energy: return "Energía"
            case .tracks: return "Pistas que cambian"
            case .timbre: return "Timbre"
            case .history: return "Vivida y estrellas"
            case .splice: return "Empalme (audio)"
            }
        }
    }

    /// Los datos de la frase, en este orden en `Link.facts`. `Fact.none` = sin dato.
    public enum Fact: Int, CaseIterable, Sendable {
        /// 0 misma, 1 relativa, 2 vecina (quinta o cuarta), 3 lejana, 4 sin tonalidad que choque.
        case keyRelation
        /// Semitonos entre las dos tonalidades (si es lejana).
        case semitones
        /// Nivel de energía de A (0-10) ×10. El de B va en `energyTo`.
        case energy
        /// Pistas que cambian (entran, salen o cambian de clip).
        case changed
        /// Continuidad de timbre 0-100 en las pistas que cambian de clip.
        case timbre
        /// Estrellas de los dos paisajes ×10 (media).
        case stars
        /// Empalme medido: salto de volumen en décimas de dB, con signo.
        case spliceDb
        /// Empalme medido: cambio de graves en %, con signo.
        case spliceBass
        /// Nivel de energía de B (0-10) ×10.
        case energyTo

        public static let none = -9999
    }

    public var scapes: [Scape]
    public var links: [Link]
    /// El paisaje actual: el último que sonó o el que se acaba de lanzar.
    public var current: Int?
    /// Lo que suena ahora es justo el paisaje actual.
    public var sounding: Bool
    /// TRAVESÍA (camino de A a B y si se está tocando). Opcional: un Mac de antes no la manda.
    public var travel: RemoteTravel?
    /// Quien suena sabe hacer MORPHING (`scape/morph`). nil: un Mac o iPad de antes.
    public var canMorph: Bool?

    enum CodingKeys: String, CodingKey { case scapes, links, current, sounding, travel, canMorph = "mx" }

    public init(scapes: [Scape], links: [Link], current: Int?, sounding: Bool, travel: RemoteTravel? = nil, canMorph: Bool? = nil) {
        self.travel = travel
        self.canMorph = canMorph
        self.scapes = scapes
        self.links = links
        self.current = current
        self.sounding = sounding
    }

    public static func launch(_ id: Int) -> RemoteCommand { .param(target: "scape/launch", value: Double(id)) }
    public static func star(_ id: Int) -> RemoteCommand { .param(target: "scape/star", value: Double(id)) }
    public static func forget(_ id: Int) -> RemoteCommand { .param(target: "scape/forget", value: Double(id)) }
    public static func morph(_ id: Int) -> RemoteCommand { .param(target: "scape/morph", value: Double(id)) }

    public func scape(_ id: Int) -> Scape? { scapes.first { $0.id == id } }

    /// La transición vivida de `a` a `b`, o la posible entre los dos (en cualquier sentido).
    public func link(_ a: Int, _ b: Int) -> Link? {
        links.first { $0.a == a && $0.b == b } ?? links.first { $0.lived == 0 && $0.a == b && $0.b == a }
    }

    // MARK: - El porqué

    static func reason(_ l: Link) -> String {
        var out: [String] = []
        switch l.fact(.keyRelation) {
        case 0: out.append("misma tonalidad")
        case 1: out.append("tonalidad relativa (misma escala)")
        case 2: out.append("tonalidad vecina (a una quinta)")
        case 3: out.append("tonalidad lejana" + (l.fact(.semitones).map { " (\($0 > 0 ? "+" : "")\($0) st)" } ?? ""))
        case 4: out.append("nada que choque de tonalidad")
        default: break
        }
        if let ea = l.fact(.energy), let eb = l.fact(.energyTo) {
            let d = eb - ea
            let levels = "de \(Int((Double(ea) / 10).rounded())) a \(Int((Double(eb) / 10).rounded())) sobre 10"
            switch abs(d) {
            case ..<4: out.append("la energía se queda plana")
            case ..<22: out.append("la energía \(d > 0 ? "sube" : "baja") un poco (\(levels))")
            case ..<35: out.append("la energía \(d > 0 ? "sube" : "baja") bastante (\(levels))")
            default: out.append("salto brusco de energía (\(levels))")
            }
        }
        if let c = l.fact(.changed) { out.append(c == 1 ? "cambia 1 pista" : "cambian \(c) pistas") }
        if let t = l.fact(.timbre) {
            out.append(t >= 70 ? "timbre continuo" : t >= 40 ? "timbre parecido" : "cambia el color del sonido")
        }
        if l.lived > 0 { out.append(l.lived == 1 ? "ya la tocaste una vez" : "ya la tocaste \(l.lived) veces") }
        if let s = l.fact(.stars), s > 0 { out.append(String(format: "%.1f★", Double(s) / 10).replacingOccurrences(of: ".", with: ",")) }
        if let db = l.fact(.spliceDb) {
            let v = Double(db) / 10
            let txt = String(format: "%+.1f dB", v).replacingOccurrences(of: ".", with: ",")
            out.append(abs(v) < 2 ? "empalme medido sin saltos (\(txt))" : "empalme medido: \(txt)")
        }
        if let b = l.fact(.spliceBass), abs(b) >= 30 { out.append("graves \(b > 0 ? "+" : "")\(b) %") }
        guard let first = out.first else { return "" }
        out[0] = first.prefix(1).uppercased() + first.dropFirst()
        return out.joined(separator: ", ") + "."
    }

    /// Color de una nota: tono del rojo (40 o menos) al verde (95 o más), pasando por el ámbar.
    public static func hue(_ score: Int) -> Double { 0.33 * max(0, min(1, Double(score - 40) / 55)) }
}
