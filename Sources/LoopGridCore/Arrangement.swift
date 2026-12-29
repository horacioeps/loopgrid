import Combine
import Foundation

/// A song put together from landscapes: blocks in a row, each with its clips and how many bars it lasts.
public struct Arrangement: Codable, Sendable, Equatable {
    public struct Block: Codable, Sendable, Equatable, Identifiable {
        public var id: Int
        /// One per track; nil = silent.
        public var parts: [Landscape.Part?]
        public var bars: Int

        public init(id: Int, parts: [Landscape.Part?], bars: Int) {
            self.id = id
            self.parts = parts
            self.bars = bars
        }

        public var trackCount: Int { parts.compactMap { $0 }.count }
    }

    public var version = 1
    public var session: String
    public var blocks: [Block] = []

    public init(session: String, blocks: [Block] = []) {
        self.session = session
        self.blocks = blocks
    }

    public var bars: Int { blocks.reduce(0) { $0 + $1.bars } }
}

/// ARRANGE: the timeline of a session. You put a first landscape and it proposes how to go on, one
/// landscape at a time; it plays the whole thing and writes it to an audio file.
///
/// Saved per session in Application Support/LoopGrid/Arrangements/<session>.json, like the landscapes.
/// All on the main thread.
public final class Arranger: ObservableObject {
    /// What a suggestion does with the energy.
    public enum Move: String, Sendable, CaseIterable {
        case start, build, change, drop, back

        public var title: String {
            switch self {
            case .start: return "Start"
            case .build: return "Build"
            case .change: return "Same energy"
            case .drop: return "Breakdown"
            case .back: return "Go back"
            }
        }
    }

    public struct Next: Identifiable, Equatable, Sendable {
        public var id: Int
        public var move: Move
        public var parts: [Landscape.Part?]
        public var bars: Int
        /// 0-100: how good the step is and how well its clips go together.
        public var score: Int
        public var why: String
    }

    public static let barChoices = [1, 2, 4, 8, 16]
    public static let maxBlocks = 200

    @Published public private(set) var blocks: [Arrangement.Block] = []
    /// The suggestions to go on after the chosen block (or the last one).
    @Published public private(set) var nexts: [Next] = []
    /// The chosen block: suggestions and landscapes go in after it. nil: at the end.
    @Published public private(set) var selected: Int?
    @Published public private(set) var playing = false
    /// Index of the block that is playing.
    @Published public private(set) var playingBlock: Int?

    public var bars: Int { blocks.reduce(0) { $0 + $1.bars } }
    public var canUndo: Bool { !past.isEmpty }
    /// Tests write nothing.
    public var persist = true
    public private(set) var name: String?

    private unowned let session: SessionController
    private var past: [[Arrangement.Block]] = []
    private var nextID = 1
    /// Suggestions already seen at this point: “Others” does not repeat them.
    private var seen: Set<String> = []

    // Playback.
    private var starts: [Double] = []
    private var sent = -1
    private var waiting = false
    private var askedAt = Date.distantPast

    nonisolated(unsafe) public static var directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LoopGrid/Arrangements", isDirectory: true)

    init(session: SessionController) { self.session = session }

    // MARK: - Disk

    private static func url(_ name: String) -> URL {
        directory.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".json")
    }

    public static func read(_ name: String) -> Arrangement? {
        guard let d = try? Data(contentsOf: url(name)), var a = try? JSONDecoder().decode(Arrangement.self, from: d) else { return nil }
        for i in a.blocks.indices {
            a.blocks[i].bars = max(1, min(64, a.blocks[i].bars))
            var p = a.blocks[i].parts.map { x in x.map { Landscape.Part(path: $0.path.precomposedStringWithCanonicalMapping, name: $0.name, density: $0.density) } }
            while p.count < SessionController.tracks { p.append(nil) }
            a.blocks[i].parts = Array(p.prefix(SessionController.tracks))
        }
        return a
    }

    /// The arrangement of this session. `fresh`: a new session, empty.
    func open(_ name: String?, fresh: Bool = false) {
        stop()
        self.name = name
        blocks = fresh ? [] : name.flatMap(Self.read)?.blocks ?? []
        nextID = (blocks.map(\.id).max() ?? 0) + 1
        past = []
        selected = nil
        seen = []
        nexts = []
    }

    /// Save as: the same arrangement goes on under the new name.
    func rename(_ name: String) {
        guard name != self.name else { return }
        self.name = name
        save()
    }

    private func save() {
        guard persist, let name, name != "Untitled" else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try enc.encode(Arrangement(session: name, blocks: blocks)).write(to: Self.url(name), options: .atomic)
        } catch { trace("error", "the arrangement could not be saved", ["error": "\(error)"]) }
    }

    // MARK: - Editing

    private func edit(_ change: (inout [Arrangement.Block]) -> Void) {
        var now = blocks
        change(&now)
        guard now != blocks else { return }
        if playing { stop() }
        past.append(blocks)
        if past.count > 50 { past.removeFirst() }
        blocks = now
        if let s = selected, !now.contains(where: { $0.id == s }) { selected = nil }
        seen = []
        save()
        suggest()
    }

    public func undo() {
        guard let last = past.popLast() else { return }
        if playing { stop() }
        blocks = last
        if let s = selected, !last.contains(where: { $0.id == s }) { selected = nil }
        seen = []
        save()
        suggest()
    }

    public func select(_ id: Int?) {
        selected = id == selected ? nil : id
        seen = []
        suggest()
    }

    /// Puts these clips after the chosen block, or at the end. Returns its id.
    @discardableResult
    public func add(_ parts: [Landscape.Part?], bars: Int = 8) -> Int? {
        guard parts.contains(where: { $0 != nil }), blocks.count < Self.maxBlocks else { return nil }
        let id = nextID
        nextID += 1
        let at = selected.flatMap { s in blocks.firstIndex { $0.id == s } }.map { $0 + 1 } ?? blocks.count
        let wasSelected = selected != nil
        edit { $0.insert(.init(id: id, parts: parts, bars: bars), at: at) }
        // Working in the middle: what comes next goes after the new one.
        if wasSelected { selected = id; suggest() }
        return id
    }

    /// What is playing now.
    @discardableResult
    public func addPlaying(bars: Int = 8) -> Int? {
        add((0..<SessionController.tracks).map { t in
            session.playingSlot[t].flatMap { part(SlotID(track: t, scene: $0)) }
        }, bars: bars)
    }

    @discardableResult
    public func accept(_ n: Next) -> Int? { add(n.parts, bars: n.bars) }

    /// The best suggestion, `count` times in a row.
    public func go(_ count: Int) {
        for _ in 0..<count {
            if nexts.isEmpty { suggest() }
            guard let n = nexts.first else { return }
            accept(n)
        }
    }

    public func remove(_ id: Int) { edit { $0.removeAll { $0.id == id } } }
    public func clear() { edit { $0 = [] } }
    public func setBars(_ id: Int, _ bars: Int) {
        edit { b in if let i = b.firstIndex(where: { $0.id == id }) { b[i].bars = max(1, min(64, bars)) } }
    }

    public func move(_ id: Int, by d: Int) {
        edit { b in
            guard let i = b.firstIndex(where: { $0.id == id }), b.indices.contains(i + d) else { return }
            b.swapAt(i, i + d)
        }
    }

    public func duplicate(_ id: Int) {
        let new = nextID
        nextID += 1
        edit { b in
            guard let i = b.firstIndex(where: { $0.id == id }) else { return }
            var c = b[i]
            c.id = new
            b.insert(c, at: i + 1)
        }
    }

    /// For the offline render and the tests: these blocks, without saving.
    public func use(_ list: [Arrangement.Block]) {
        stop()
        persist = false
        blocks = list
        nextID = (list.map(\.id).max() ?? 0) + 1
        past = []
    }

    private func part(_ id: SlotID) -> Landscape.Part? {
        let i = session.slot(id)
        guard i.status == .ready, let p = i.homePath else { return nil }
        return .init(path: p.precomposedStringWithCanonicalMapping, name: SlotInfo.displayName(i.name), density: i.analysis?.onsetsPerBeat)
    }

    private func scape(_ parts: [Landscape.Part?], id: Int) -> Landscape {
        Landscape(id: id, parts: parts, bpm: session.bpm, key: session.key.short, fx: 0, stars: 0, favorite: false, first: Date(), seen: 0, source: "generado")
    }

    /// Clips of the block that are no longer in the session.
    public func missing(_ b: Arrangement.Block) -> Int { session.scapes.scenes(scape(b.parts, id: -1)).filter { $0 == -2 }.count }

    /// Energy from 0 to 10, like the landscapes.
    public func level(_ parts: [Landscape.Part?]) -> Double { LandscapeScore.level(scape(parts, id: -1)) }

    // MARK: - How to go on

    /// “Others”: what is on view is not proposed again at this point.
    public func more() {
        seen.formUnion(nexts.map { Self.signature($0.parts) })
        suggest()
        if nexts.isEmpty { seen = []; suggest() }
    }

    private static func signature(_ p: [Landscape.Part?]) -> String { p.map { $0.map { LandscapeRecorder.sampleKey($0.path) } ?? "-" }.joined(separator: "|") }

    /// Looks for ways to go on: the saved landscapes, what came before in the arrangement, and the chosen block
    /// with one clip more, one fewer or another one. Each is scored by the step (`LandscapeScore`), by how its
    /// clips go together (`LandscapeGenerator.rate`) and by where the song is going; the best of each kind is shown.
    public func suggest() {
        let all = session.generator.clips(), memory = session.auto.learning ? ImproMemory.load() : ImproMemory()
        var clip: [String: LandscapeGenerator.Clip] = [:]
        for c in all.joined() { clip[c.part.path] = c }
        guard !clip.isEmpty else { nexts = []; return }
        let end = selected.flatMap { s in blocks.firstIndex { $0.id == s } } ?? blocks.count - 1
        let before = end >= 0 ? Array(blocks[0...end]) : []

        var made: [String: (parts: [Landscape.Part?], back: Bool)] = [:]
        let here = before.last.map { Self.signature($0.parts) }
        func offer(_ p: [Landscape.Part?], back: Bool = false) {
            let s = Self.signature(p)
            guard s != here, !seen.contains(s), made[s] == nil, p.contains(where: { $0 != nil }),
                  p.allSatisfy({ $0 == nil || clip[$0!.path] != nil }) else { return }
            made[s] = (p, back)
        }
        // Before the rest: those that already played count as going back.
        for b in before.dropLast() { offer(b.parts, back: true) }
        for s in session.scapes.scapes { offer(s.parts) }
        for i in session.generator.items { offer(i.scape.parts) }
        if let last = before.last {
            for t in 0..<SessionController.tracks {
                for c in all[t] where c.part.path != last.parts[t]?.path {
                    var p = last.parts
                    p[t] = c.part
                    offer(p)
                }
                if last.parts[t] != nil {
                    var p = last.parts
                    p[t] = nil
                    offer(p)
                    // A breakdown: this track and one more.
                    for u in 0..<SessionController.tracks where u > t && last.parts[u] != nil && last.trackCount > 3 {
                        var two = [Landscape.Part?](repeating: nil, count: SessionController.tracks)
                        two[t] = last.parts[t]
                        two[u] = last.parts[u]
                        offer(two)
                    }
                }
            }
        } else {
            // The beginning: one or two clips.
            for (t, list) in all.enumerated() {
                for c in list {
                    var p = [Landscape.Part?](repeating: nil, count: SessionController.tracks)
                    p[t] = c.part
                    offer(p)
                    for u in 0..<SessionController.tracks where u > t {
                        guard let d = all[u].first else { continue }
                        var q = p
                        q[u] = d.part
                        offer(q)
                    }
                }
            }
        }

        let list = made.sorted { $0.key < $1.key }.map(\.value)
        let from = before.last.map { scape($0.parts, id: -900_001) }
        let candidates = list.enumerated().map { scape($1.parts, id: -910_000 - $0) }
        let step = session.scapes.scorer(also: candidates + (from.map { [$0] } ?? []))
        let level = from.map(LandscapeScore.level) ?? 0
        let wanted = Self.wanted(before.map { self.level($0.parts) })
        // How long each clip of the last block has been playing without a break.
        let held: [Int] = (0..<SessionController.tracks).map { t in
            guard let p = before.last?.parts[t]?.path else { return 0 }
            return before.reversed().prefix { $0.parts[t]?.path == p }.reduce(0) { $0 + $1.bars }
        }

        var found: [(next: Next, total: Double)] = []
        for (i, s) in candidates.enumerated() {
            let set = s.parts.compactMap { $0.flatMap { clip[$0.path] } }
            let fit = set.count < 2 ? (score: 75, why: "alone") : LandscapeGenerator.rate(set, kind: .all, memory: memory)
            let l = LandscapeScore.level(s), d = l - level
            let move: Move = from == nil ? .start : list[i].back ? .back : d >= 0.6 ? .build : d <= -0.6 ? .drop : .change
            let pass = from.map { step($0, s) } ?? 75
            var total = from == nil ? Double(fit.score) - 6 * abs(l - 2.2) : 0.6 * Double(pass) + 0.4 * Double(fit.score)
            if move == wanted { total += 8 }
            // The same clip for more than 16 bars tires; and what has just played is not repeated right away.
            for t in 0..<SessionController.tracks where held[t] >= 16 && s.parts[t]?.path == before.last?.parts[t]?.path { total -= 3 }
            if list[i].back {
                let sig = Self.signature(s.parts)
                let i = before.lastIndex { Self.signature($0.parts) == sig } ?? 0
                total -= before.count - i <= 3 ? 15 : 0
            }
            let bars = move == .drop || move == .start ? 4 : before.last.map { max(4, min(8, $0.bars)) } ?? 8
            found.append((Next(id: i, move: move, parts: s.parts, bars: bars, score: max(0, min(100, from == nil ? fit.score : Int((0.6 * Double(pass) + 0.4 * Double(fit.score)).rounded()))),
                               why: from.map { "\(Self.difference($0.parts, s.parts, names: session.mix.map(\.title))) · step \(pass) · \(fit.why)" } ?? fit.why), total))
        }
        found.sort { $0.total != $1.total ? $0.total > $1.total : $0.next.id < $1.next.id }
        // One of each kind, best first; at the beginning, four different ones.
        var out: [Next] = [], used: Set<Move> = [], tracks: Set<[Int]> = []
        for f in found {
            let on = f.next.parts.indices.filter { f.next.parts[$0] != nil }
            guard f.next.move == .start ? tracks.insert(on).inserted : used.insert(f.next.move).inserted else { continue }
            out.append(f.next)
            if out.count == 4 { break }
        }
        nexts = out
        trace("arrange", "suggestions", ["after": before.count, "candidates": candidates.count, "best": out.first?.score ?? -1])
    }

    /// Where the energy should go, from how it has been going: it rises, and after a high part or three rises, it rests.
    static func wanted(_ levels: [Double]) -> Move {
        guard let last = levels.last else { return .start }
        let steps = zip(levels, levels.dropFirst()).map { $1 - $0 }
        if let s = steps.last, s <= -0.6 { return .build }
        let rises = steps.reversed().prefix { $0 >= 0.3 }.count
        if last >= 6.5 || rises >= 4 { return levels.count >= 2 && steps.last.map { $0 < 0.3 } == true ? .drop : .change }
        return .build
    }

    /// “+ Bass, − Drums, other Vocals”.
    static func difference(_ a: [Landscape.Part?], _ b: [Landscape.Part?], names: [String]) -> String {
        var out: [String] = []
        for t in a.indices where a[t]?.path != b[t]?.path {
            out.append((a[t] == nil ? "+ " : b[t] == nil ? "− " : "other ") + names[t])
        }
        return out.count > 4 ? "\(out.count) tracks change" : out.joined(separator: ", ")
    }

    // MARK: - Playing

    /// Plays from that block (the chosen one, or the first) to the end and stops.
    @discardableResult
    public func play(from id: Int? = nil) -> Bool {
        if playing { stop() }
        let first = (id ?? selected).flatMap { s in blocks.firstIndex { $0.id == s } } ?? 0
        guard blocks.indices.contains(first), blocks[first...].contains(where: { b in session.scapes.scenes(scape(b.parts, id: -1)).contains { $0 >= 0 } }) else { return false }
        if session.scapes.travel.playing { session.scapes.travel.stop() }
        if session.auto.on { session.auto.stop(reason: "the arrangement is playing") }
        for t in 0..<SessionController.tracks where session.sequences.running[t] != nil { session.sequences.stop(t) }
        waiting = !session.transportPlaying
        let start = waiting ? 0 : ((session.live.beat + 0.5) / 4).rounded(.up) * 4
        starts = [Double](repeating: -1, count: blocks.count + 1)
        var at = start
        for i in first..<blocks.count { starts[i] = at; at += Double(blocks[i].bars * 4) }
        starts[blocks.count] = at
        sent = first - 1
        playing = true
        playingBlock = nil
        askedAt = Date()
        trace("arrange", "playing", ["from": first, "blocks": blocks.count, "beat": start])
        send(first)
        return true
    }

    /// Stops following the timeline. What is playing keeps playing.
    public func stop() {
        guard playing else { return }
        playing = false
        playingBlock = nil
    }

    private func send(_ i: Int) {
        sent = i
        let was = i > 0 && starts[i - 1] >= 0 ? session.scapes.scenes(scape(blocks[i - 1].parts, id: -1)) : nil
        let now = i < blocks.count ? session.scapes.scenes(scape(blocks[i].parts, id: -1)) : Array(repeating: -1, count: SessionController.tracks)
        var entries: [SceneBatch.Entry] = []
        for t in 0..<SessionController.tracks {
            // What goes on without a change is left alone.
            if let was, was[t] == now[t] { continue }
            let id = SlotID(track: t, scene: now[t])
            if now[t] >= 0, session.slot(id).status == .ready, let c = session.clipBuffer(id) {
                entries.append(.init(track: t, slot: now[t], clip: c))
            } else {
                entries.append(.init(track: t, slot: -1, clip: nil))
            }
        }
        if !entries.isEmpty { session.mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries, at: waiting ? nil : starts[i]))) }
    }

    /// Every `pump()` of the session.
    func tick(now: Double, playing transport: Bool) {
        guard playing else { return }
        if waiting {
            guard transport else {
                if !session.synchronous, Date().timeIntervalSince(askedAt) > 3 { stop() }
                return
            }
            waiting = false
        }
        guard transport else { stop(); return }
        if let i = starts.indices.last(where: { starts[$0] >= 0 && starts[$0] <= now + 1e-6 }), i != playingBlock {
            if i == blocks.count { stop(); return }
            playingBlock = i
        }
        // Two beats ahead: with a moving clock and a busy Mac, there is time to spare.
        if sent < blocks.count, now >= starts[sent + 1] - 2 { send(sent + 1) }
    }
}
