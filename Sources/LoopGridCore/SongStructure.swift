import Foundation

/// La estructura de una canción (intro, estrofa, estribillo…) y de qué parte sale cada loop. La mide
/// `mashup/song_structure.py` y la deja en `estructura.json`, en la carpeta de los loops de la canción.
public struct SongStructure: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Sendable {
        /// "intro", "estrofa", "estribillo", "puente", "final" o "parte".
        public var name: String
        public var start: Double
        public var end: Double
    }

    public var song: String
    public var duration: Double
    public var sections: [Section]
    /// Nombre del fichero del loop → parte de la canción de la que sale.
    public var clips: [String: String]

    public static let fileName = "estructura.json"
    /// En el orden en que se enseñan.
    public static let order = ["intro", "estrofa", "estribillo", "puente", "parte", "final"]

    /// Las partes que hay, sin repetir.
    public var names: [String] { Self.order.filter { n in sections.contains { $0.name == n } } }

    private final class Box { let value: SongStructure?; init(_ v: SongStructure?) { value = v } }
    nonisolated(unsafe) private static let cache = NSCache<NSString, Box>()

    /// La de la carpeta de ese fichero. Se lee una vez por carpeta (`forget` la olvida).
    public static func of(path: String) -> SongStructure? {
        let dir = (path as NSString).deletingLastPathComponent
        if let b = cache.object(forKey: dir as NSString) { return b.value }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(fileName)
        let v = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SongStructure.self, from: $0) }.map { s in
            var s = s
            // Las tildes, siempre igual: el disco las da a veces descompuestas.
            s.clips = Dictionary(s.clips.map { ($0.key.precomposedStringWithCanonicalMapping, $0.value) }) { a, _ in a }
            return s
        }
        cache.setObject(Box(v), forKey: dir as NSString)
        return v
    }

    public static func forget() { cache.removeAllObjects() }

    /// La parte de la canción de la que sale ese loop.
    public static func section(path: String) -> String? {
        let name = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        guard let s = of(path: path) else { return nil }
        return s.clips[name]
    }
}

extension SessionController {
    /// Partes de canción que hay entre los clips listos de la parrilla, en orden.
    public var songSections: [String] {
        var found = Set<String>()
        for t in 0..<Self.tracks { for s in 0..<Self.scenes {
            let i = slots[t][s]
            if i.status == .ready, let p = i.homePath, let n = SongStructure.section(path: p) { found.insert(n) }
        } }
        return SongStructure.order.filter(found.contains)
    }

    /// Lanza a la vez un clip de esa parte en cada pista que tenga; las que no tienen, callan. Si la
    /// pista ya suena con uno de esa parte, pasa al siguiente: otra pulsación, otra combinación.
    public func launchSection(_ name: String) {
        // El filtro de parte no manda aquí: el botón ya dice cuál.
        var f = filter
        f.part = nil
        let pass = filterPass(f)
        var entries: [SceneBatch.Entry] = []
        for t in 0..<Self.tracks {
            let mine = (0..<Self.scenes).filter { s in
                slots[t][s].status == .ready && slots[t][s].homePath.flatMap { SongStructure.section(path: $0) } == name && pass?.contains(SlotID(track: t, scene: s)) ?? true
            }
            let now = queuedSlot[t].flatMap { $0 >= 0 ? $0 : nil } ?? playingSlot[t]
            if let first = mine.first {
                let next = now.flatMap { n in mine.firstIndex(of: n) }.map { mine[($0 + 1) % mine.count] } ?? first
                if next != playingSlot[t] || queuedSlot[t] != nil { entries.append(.init(track: t, slot: next, clip: clipBuffer(SlotID(track: t, scene: next)))) }
            } else if now != nil {
                entries.append(.init(track: t, slot: -1, clip: nil))
            }
        }
        trace("ui", "lanzar parte de la canción", ["section": name, "clips": entries.filter { $0.clip != nil }.count])
        if !entries.isEmpty { mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries))) }
    }
}
