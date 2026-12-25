import Foundation

/// Lo que la auto impro aprende de las estrellas, y el registro de cada impro en directo.
///
/// Vive en Application Support/LoopGrid/Impro (en el Mac, ~/Library/Application Support; en el
/// iPad, la del propio iPad), no junto a la sesión: la carpeta de sesiones se vigila y todo
/// .json que aparezca allí sale en el menú como sesión, y además el iPad la copia y la pisa.
/// - aprendido.json: estrellas por clip y por pareja de clips (vale para todas las sesiones:
///   un loop que gusta, gusta en cualquier parrilla).
/// - Registros/<fecha> <sesión>.json: cada impro, frase a frase (sección, intensidad, qué sonaba,
///   qué tocó quien toca a mano y las estrellas), para probar transiciones más adelante.
public struct ImproMemory: Codable, Sendable, Equatable {
    public struct Stat: Codable, Sendable, Equatable {
        public var sum = 0.0
        public var count = 0
        public var mean: Double { count == 0 ? 3 : sum / Double(count) }
    }

    /// Clave del clip (ver `key(_:)`) → estrellas.
    public var clips: [String: Stat] = [:]
    /// "clipA|clipB" (ordenadas) → estrellas de las veces que sonaron juntas.
    public var pairs: [String: Stat] = [:]
    /// "clipA>clipB": estrellas del cambio de A a B en la misma pista. Opcional: lo aprendido antes no lo trae.
    public var moves: [String: Stat]?

    public init() {}

    /// Nombre del fichero sin la huella que le pone el iPad ("x [a1b2…]") ni guiones bajos:
    /// el mismo loop tiene la misma clave en el Mac y en el iPad.
    public static func key(_ name: String) -> String {
        name.replacingOccurrences(of: #" \[[0-9a-f]{8,}\]$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ").lowercased()
    }

    static func pairKey(_ a: String, _ b: String) -> String { a < b ? "\(a)|\(b)" : "\(b)|\(a)" }

    /// Peso para elegir: 1 = neutro; con 5★ sube (hasta ~2,5), con 1★ baja (hasta ~0,4).
    /// Cuantas más veces puntuado, más se fía (n/(n+1)).
    static func weight(_ s: Stat?, strength: Double) -> Double {
        guard let s, s.count > 0 else { return 1 }
        let trust = Double(s.count) / Double(s.count + 1)
        return exp(strength * (s.mean - 3) * trust)
    }

    public func clipWeight(_ key: String) -> Double { Self.weight(clips[key], strength: 0.6) }

    public func pairWeight(_ a: String, _ b: String) -> Double { Self.weight(pairs[Self.pairKey(a, b)], strength: 0.4) }

    public func moveWeight(_ from: String, _ to: String) -> Double { Self.weight(moves?["\(from)>\(to)"], strength: 0.5) }
    public func tried(_ from: String, _ to: String) -> Bool { (moves?["\(from)>\(to)"]?.count ?? 0) > 0 }
    /// De los mejor puntuados: 4 estrellas o más de media.
    public func isTop(_ key: String) -> Bool { clips[key].map { $0.count > 0 && $0.mean >= 4 } ?? false }

    /// Estrellas para los cambios que han llevado a lo que suena.
    public mutating func rate(_ stars: Int, moves list: [(from: String, to: String)]) {
        guard !list.isEmpty else { return }
        var m = moves ?? [:]
        for l in list {
            m["\(l.from)>\(l.to)", default: Stat()].sum += Double(max(1, min(5, stars)))
            m["\(l.from)>\(l.to)", default: Stat()].count += 1
        }
        moves = m
    }

    /// Estrellas (1-5) para lo que suena junto: cada clip y cada pareja.
    public mutating func rate(_ stars: Int, keys: [String]) {
        let v = Double(max(1, min(5, stars)))
        for k in keys {
            clips[k, default: Stat()].sum += v
            clips[k, default: Stat()].count += 1
        }
        for i in keys.indices {
            for j in keys.indices where j > i {
                let p = Self.pairKey(keys[i], keys[j])
                pairs[p, default: Stat()].sum += v
                pairs[p, default: Stat()].count += 1
            }
        }
    }

    // MARK: - Disco

    /// Carpeta de lo aprendido y los registros. Las pruebas la cambian a una temporal.
    nonisolated(unsafe) public static var directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LoopGrid/Impro", isDirectory: true)

    static var url: URL { directory.appendingPathComponent("aprendido.json") }
    public static var logsDirectory: URL { directory.appendingPathComponent("Registros", isDirectory: true) }

    public static func load() -> ImproMemory {
        (try? JSONDecoder().decode(ImproMemory.self, from: Data(contentsOf: url))) ?? ImproMemory()
    }

    private static let queue = DispatchQueue(label: "loopgrid.impro.memory", qos: .utility)

    /// Se escribe fuera del hilo principal; las escrituras van en orden.
    public func save() {
        let copy = self
        Self.queue.async { Self.write(copy, to: Self.url) }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Para las pruebas: espera a que acaben las escrituras pendientes.
    public static func flush() { queue.sync {} }

    static func saveLog(_ log: ImproLog, to url: URL) {
        queue.async { write(log, to: url) }
    }
}

/// Registro de una impro en directo, frase a frase.
public struct ImproLog: Codable, Sendable, Equatable {
    public struct Clip: Codable, Sendable, Equatable {
        public var track: Int
        public var scene: Int
        public var name: String
        /// Lanzado por quien toca, no por AUTO.
        public var manual: Bool?
    }

    public struct Phrase: Codable, Sendable, Equatable {
        /// Compás (desde el arranque de AUTO) en que empieza a sonar.
        public var bar: Int
        public var section: String
        public var intensity: Double
        public var clips: [Clip]
        /// Estrellas puestas mientras sonaba (pueden ser varias).
        public var stars: [Int] = []
        /// Órdenes de los meta-botones durante la frase ("+", "−", "quieto", "drop"…).
        public var commands: [String] = []
    }

    public var session: String
    public var started: Date
    public var seed: UInt64
    public var bpm: Double
    public var key: String
    public var phrases: [Phrase] = []
}
