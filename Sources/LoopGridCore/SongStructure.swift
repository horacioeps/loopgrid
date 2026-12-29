import Foundation

/// The structure of a song (intro, verse, chorus…) and which part each loop comes from. It is measured by
/// `mashup/song_structure.py`, which leaves it in `estructura.json`, in the song's loops folder.
public struct SongStructure: Codable, Equatable, Sendable {
    public struct Section: Codable, Equatable, Sendable {
        /// "intro", "estrofa", "estribillo", "puente", "final" or "parte".
        public var name: String
        public var start: Double
        public var end: Double
    }

    public var song: String
    public var duration: Double
    public var sections: [Section]
    /// Loop file name → part of the song it comes from.
    public var clips: [String: String]

    public static let fileName = "estructura.json"
    /// In the order they are shown.
    public static let order = ["intro", "estrofa", "estribillo", "puente", "parte", "final"]

    /// The parts present, without repeats.
    public var names: [String] { Self.order.filter { n in sections.contains { $0.name == n } } }

    private final class Box { let value: SongStructure?; init(_ v: SongStructure?) { value = v } }
    nonisolated(unsafe) private static let cache = NSCache<NSString, Box>()

    /// That of that file's folder. Read once per folder (`forget` forgets it).
    public static func of(path: String) -> SongStructure? {
        let dir = (path as NSString).deletingLastPathComponent
        if let b = cache.object(forKey: dir as NSString) { return b.value }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(fileName)
        let v = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SongStructure.self, from: $0) }.map { s in
            var s = s
            // Accents, always the same: the disk sometimes gives them decomposed.
            s.clips = Dictionary(s.clips.map { ($0.key.precomposedStringWithCanonicalMapping, $0.value) }) { a, _ in a }
            return s
        }
        cache.setObject(Box(v), forKey: dir as NSString)
        return v
    }

    public static func forget() { cache.removeAllObjects() }

    /// The part of the song that loop comes from.
    public static func section(path: String) -> String? {
        let name = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        guard let s = of(path: path) else { return nil }
        return s.clips[name]
    }
}

extension SessionController {
    /// Song parts present among the ready clips of the grid, in order.
    public var songSections: [String] {
        var found = Set<String>()
        for t in 0..<Self.tracks { for s in 0..<Self.scenes {
            let i = slots[t][s]
            if i.status == .ready, let p = i.homePath, let n = SongStructure.section(path: p) { found.insert(n) }
        } }
        return SongStructure.order.filter(found.contains)
    }

    /// Launches a clip of that part at once on every track that has one; those without go silent. If the
    /// track already plays one of that part, it moves to the next: another press, another combination.
    public func launchSection(_ name: String) {
        // The part filter does not apply here: the button already says which.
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
        trace("ui", "launch part of the song", ["section": name, "clips": entries.filter { $0.clip != nil }.count])
        if !entries.isEmpty { mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries))) }
    }
}
