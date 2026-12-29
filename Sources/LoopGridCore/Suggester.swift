import Combine
import Foundation
import LoopGridRemote

/// A way to carry on: what to do, on which track and why.
public struct Suggestion: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case start = "arranca", enter = "entra", swap = "cambia", bring = "trae", drop = "quita"
    }

    public enum Action: Sendable, Equatable {
        /// Launch a cell (quantized, like a click).
        case launch(SlotID)
        /// Load a library sample into an empty cell and launch it as soon as it is ready.
        case load(path: String, into: SlotID, autoPitch: Bool)
        case stop(track: Int)
    }

    public var id: Int
    public var kind: Kind
    public var track: Int
    public var title: String
    public var reason: String
    public var action: Action
    /// Stable identity (does not change between refreshes): to avoid repeating what was seen.
    public var key: String
    public var score: Double
    /// The rest of the why in short pieces (energy, density, key, tempo, similarity, stars).
    public var detail: [String] = []
}

/// “LoopGrid meets Jenni.ai”: from what is playing it proposes two or three concrete ways (bring in
/// a silent track, swap a clip for a similar one more or less dense, bring a similar
/// library sample into an empty cell, drop a track to breathe). Refreshes
/// when what plays changes and on each 8-bar phrase; “What next?” asks for others.
///
/// All on the main thread: scoring is cheap (a few thousand distances). The costly part (measuring the
/// clips not in the index, the index itself) goes in the background.
public final class Suggester: ObservableObject {
    public static let maxCards = 3
    /// A phrase: 8 bars of 4 beats.
    public static let phraseBeats = 32.0

    @Published public private(set) var cards: [Suggestion] = []
    /// Similarity index. Without it only what is already in the session is suggested.
    public var library: SampleLibrary? {
        didSet {
            if library !== oldValue { library?.observe { [weak self] in self?.schedule() } }
            schedule()
        }
    }

    private unowned let session: SessionController
    private var subscriptions: [AnyCancellable] = []
    private var seen: Set<String> = []
    private var nextID = 1
    /// Cards from the last rounds: a tap on one that has just changed still counts.
    private var recent: [Int: Suggestion] = [:]
    private var lastPlaying: [Int?]
    /// Time (in bar beats) when what plays on each track last changed.
    private var changedAt: [Double]
    private var pendingLaunch: [(track: Int, path: String, generation: Int)] = []
    private var scheduled = false
    private var lastPhrase = -1
    /// Measures of session clips when there is no library, and those being measured.
    private var local: [String: SampleFeatures] = [:]
    private var measuring: Set<String> = []
    /// What was learned from AUTO's stars (to say whether a clip was liked).
    private var memory: ImproMemory?
    private var memoryRead = Date.distantPast

    init(session: SessionController) {
        self.session = session
        lastPlaying = Array(repeating: nil, count: SessionController.tracks)
        changedAt = Array(repeating: 0, count: SessionController.tracks)
        subscriptions.append(session.$playingSlot.sink { [weak self] _ in self?.schedule() })
        subscriptions.append(session.$queuedSlot.sink { [weak self] _ in self?.schedule() })
        subscriptions.append(session.$slots.sink { [weak self] _ in
            DispatchQueue.main.async { self?.checkPendingLaunches() }
            self?.schedule()
        })
        subscriptions.append(session.live.$sixteenth.sink { [weak self] s in self?.tick(s) })
    }

    /// What travels to the iPad.
    public var remote: RemoteSuggestions {
        RemoteSuggestions(cards: cards.map { .init(id: $0.id, kind: $0.kind.rawValue, title: $0.title, reason: $0.reason, track: $0.track,
                                                  detail: $0.detail.isEmpty ? nil : $0.detail) },
                          note: note)
    }

    public var note: String {
        guard let library else { return "only with what is in the session" }
        return library.entries.isEmpty ? library.status : "library: \(library.status)"
    }

    // MARK: - When it refreshes

    private func schedule() {
        guard !session.synchronous, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.scheduled = false
            self?.refresh()
        }
    }

    private func tick(_ sixteenth: Int) {
        let phrase = sixteenth / Int(Self.phraseBeats * 4)
        guard phrase != lastPhrase else { return }
        lastPhrase = phrase
        if phrase > 0 { schedule() }
    }

    /// `param("suggest/…")` from the iPad.
    public func handle(_ path: [String], value: Double) {
        switch path.first ?? "" {
        case "apply": apply(id: Int(value))
        case "more": more()
        default: trace("remote", "suggestions parameter with no target", ["target": path.joined(separator: "/")])
        }
    }

    /// “What next?”: what is shown counts as seen and others come up.
    public func more() {
        seen.formUnion(cards.map(\.key))
        trace("suggest", "what next?", ["seen": seen.count])
        refresh()
    }

    // MARK: - Applying

    @discardableResult
    public func apply(id: Int) -> Bool {
        guard let s = recent[id] else {
            trace("warn", "suggestion that no longer exists", ["id": id])
            return false
        }
        trace("suggest", "apply", ["id": id, "title": s.title, "kind": s.kind.rawValue])
        session.scapes.suggestionApplied()
        switch s.action {
        case .launch(let slot):
            guard session.slot(slot).status == .ready else { return false }
            session.launch(slot)
        case .stop(let t):
            session.stopTrack(t)
        case .load(let path, let slot, let autoPitch):
            // Only in a cell that is still empty: nothing is ever overwritten.
            guard session.slot(slot).status == .empty else { return false }
            // Before loading: if the load ends quickly and the column is sorted, the cell is already another one.
            let url = URL(fileURLWithPath: path)
            pendingLaunch.append((slot.track, url.path, session.slot(slot).generation + 1))
            session.load(url, into: slot, autoPitch: autoPitch)
            checkPendingLaunches()
        }
        seen.insert(s.key)
        if session.synchronous { refresh() } else { schedule() }
        return true
    }

    /// What is brought from the library comes in as soon as it can play (quantized, like a click). It is
    /// looked up by path on its track: with «ordenar siempre por densidad» it changes cell on load.
    private func checkPendingLaunches() {
        pendingLaunch = pendingLaunch.filter { p in
            let scene = (0..<SessionController.scenes).first { sc in
                let i = session.slot(SlotID(track: p.track, scene: sc))
                return i.path == p.path && i.generation == p.generation
            }
            guard let scene else { return false }
            switch session.slot(SlotID(track: p.track, scene: scene)).status {
            case .ready:
                session.launch(SlotID(track: p.track, scene: scene))
                return false
            case .loading: return true
            default: return false
            }
        }
    }

    // MARK: - Computing

    public func refresh() {
        checkPendingLaunches()
        let now = session.live.beat
        let playing = effectivePlaying()
        if playing != lastPlaying {
            for t in 0..<playing.count where playing[t] != lastPlaying[t] { changedAt[t] = now }
            // Another situation: what was seen before is valid again.
            if Set(playing.indices.filter { playing[$0] != nil }) != Set(lastPlaying.indices.filter { lastPlaying[$0] != nil }) {
                seen.removeAll()
            }
            lastPlaying = playing
        }
        measureMissing()
        let chosen = choose(candidates(playing: playing, now: now))
        var out: [Suggestion] = []
        for var s in chosen {
            if let old = cards.first(where: { $0.key == s.key }) { s.id = old.id } else { s.id = nextID; nextID += 1 }
            out.append(s)
        }
        for s in out { recent[s.id] = s }
        recent = recent.filter { $0.key >= nextID - 40 }
        guard out.map(\.id) != cards.map(\.id) || out.map(\.reason) != cards.map(\.reason) || out.map(\.detail) != cards.map(\.detail) else { return }
        cards = out
        trace("suggest", "suggestions", ["cards": out.map { "\($0.kind.rawValue): \($0.title) — \($0.reason) [\($0.detail.joined(separator: " · "))]" }])
        // The iPad and the window watch the session: that is how they find out.
        session.objectWillChange.send()
    }

    /// What is about to play: what is queued takes precedence over what is playing.
    private func effectivePlaying() -> [Int?] {
        (0..<SessionController.tracks).map { t in
            if let q = session.queuedSlot[t] { return q >= 0 ? q : nil }
            return session.playingSlot[t]
        }
    }

    func features(_ path: String) -> SampleFeatures? {
        library?.entry(path) ?? local[path.precomposedStringWithCanonicalMapping]
    }

    /// Session clips not in the index are measured separately (in the background).
    public func measureMissing() {
        var todo: [SampleSource] = []
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes {
                let info = session.slot(SlotID(track: t, scene: s))
                guard info.status == .ready, let p = info.homePath, features(p) == nil else { continue }
                let src = SampleSource(path: p, track: session.mix[t].name)
                guard !measuring.contains(src.path) else { continue }
                measuring.insert(src.path)
                todo.append(src)
            }
        }
        guard !todo.isEmpty else { return }
        let store: ([SampleFeatures]) -> Void = { [weak self] list in
            guard let self else { return }
            for f in list {
                local[f.path] = f
                library?.remember(f)
            }
        }
        if session.synchronous {
            store(todo.compactMap { try? FeatureExtractor.extract($0) })
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = todo.compactMap { try? FeatureExtractor.extract($0) }
            DispatchQueue.main.async {
                store(list)
                self?.schedule()
                self?.session.objectWillChange.send()
            }
        }
    }

    // MARK: - Candidates

    struct Clip {
        var scene: Int
        var name: String
        /// The file's own name, the one AUTO's stars are kept under; `name` is only for showing.
        var rawName: String? = nil
        var path: String
        var density: Double?
        var features: SampleFeatures?
    }

    func trackName(_ t: Int) -> String {
        let n = session.mix[t].title.trimmingCharacters(in: .whitespaces)
        return n.isEmpty || Int(n) != nil ? "track \(t + 1)" : n
    }

    func role(_ t: Int, clips: [Clip]) -> SampleRole {
        if let r = SampleRole.from(text: session.mix[t].name) { return r }
        var count: [SampleRole: Int] = [:]
        for c in clips { count[c.features?.role ?? SampleRole.guess(track: nil, path: c.path), default: 0] += 1 }
        return count.filter { $0.key != .otro }.max { $0.value < $1.value }?.key ?? .otro
    }

    static func num(_ v: Double) -> String { String(format: "%.1f", v) }

    static func logRatio(_ a: Double, _ b: Double) -> Double { abs(log2((a + 0.25) / (b + 0.25))) }

    /// How much a track of this type is needed with what is playing, and why.
    static func need(_ r: SampleRole, playing: [SampleRole]) -> (Double, String) {
        let set = Set(playing)
        let rhythm = !set.isDisjoint(with: [.bateria, .percusion, .instrumental])
        let melodic = !set.isDisjoint(with: [.teclas, .guitarra, .sinte, .pad, .resto, .instrumento, .instrumental])
        if playing.isEmpty {
            switch r {
            case .bateria: return (1.0, "To start, the rhythm")
            case .instrumental: return (0.6, "To start, the whole instrumental")
            case .bajo: return (0.55, "To start, just the bass")
            default: return (0.4, "To start with something soft")
            }
        }
        var v: (Double, String)
        switch r {
        case .bateria:
            v = rhythm ? (0.3, "More drums to thicken the rhythm") : (0.95, "It needs rhythm: no drums are playing")
        case .percusion:
            v = rhythm ? (0.5, "Percussion on top of the rhythm") : (0.6, "It needs rhythm")
        case .bajo:
            v = set.contains(.bajo) ? (0.25, "Another bass") : rhythm ? (0.9, "The bass is missing and the rhythm is already there") : (0.6, "The bass is missing")
        case .voz:
            v = set.contains(.voz) ? (0.3, "Another vocal on top")
                : playing.count >= 2 ? (0.75, "The base is already in place: time for the vocals") : (0.4, "A vocal on top")
        case .teclas, .guitarra, .sinte, .pad, .resto, .instrumento:
            v = melodic ? (0.45, "Another melodic layer") : (0.65, "It needs harmony: nothing melodic is playing")
        case .instrumental:
            v = (0.3, "The whole instrumental of the song")
        case .otro:
            v = (0.35, "This track is silent")
        }
        if playing.count >= 5 { v.0 -= 0.3 }
        return v
    }

    // MARK: - The why, in plain words

    /// Mean stars of a clip in the impros (learned from AUTO). Re-read at most every 10 s.
    func clipStars(_ name: String) -> Double? {
        if memory == nil || Date().timeIntervalSince(memoryRead) > 10 {
            memory = ImproMemory.load()
            memoryRead = Date()
        }
        guard let s = memory?.clips[ImproMemory.key(name)], s.count > 0 else { return nil }
        return s.mean
    }

    static func starsText(_ v: Double) -> String {
        let n = num(v)
        return v >= 3.5 ? "it has \(n)★ in your improvs" : v <= 2.5 ? "only \(n)★ in your improvs: you didn't like it much" : "\(n)★ in your improvs"
    }

    /// “Energy: from 3 to 4 tracks, up a little”.
    static func energyText(_ from: Int, _ to: Int) -> String {
        if from == 0 { return "Energy: starts from zero" }
        let word = to > from ? (to - from == 1 ? "up a little" : "up") : to < from ? "down" : "the same"
        return "Energy: from \(from) to \(to) track\(to == 1 ? "" : "s"), \(word)"
    }

    /// Key of a session clip as it will sound: in the session's one or transposed.
    func keyText(_ t: Int, scene: Int) -> String? {
        let info = session.slot(SlotID(track: t, scene: scene))
        guard let plan = info.plan, plan.kind == .loop, info.autoPitch, let k = info.analysis?.key, k.confidence != "baja" else { return nil }
        if plan.semitones == 0 { return "in \(session.key.short), the key of the session" }
        return "from \(k.key.short), transposed \(plan.semitones > 0 ? "+" : "")\(plan.semitones) to \(session.key.short)"
    }

    /// Similarity to what is playing (not counting its own track).
    func likeness(_ f: SampleFeatures?, track: Int, playing: [(Int, Clip)]) -> String? {
        guard let f else { return nil }
        let near = playing.filter { $0.0 != track }.compactMap { p -> (Double, String)? in
            p.1.features.map { (Similarity.terms(f, $0).timbre, p.1.name) }
        }.min { $0.0 < $1.0 }
        guard let near else { return nil }
        if near.0 < 0.5 { return "timbre very close to “\(near.1)”: it blends in" }
        if near.0 > 1.2 { return "a different color: it contrasts with what's playing" }
        return nil
    }

    func candidates(playing: [Int?], now: Double) -> [Suggestion] {
        var out: [Suggestion] = []
        let tracks = SessionController.tracks
        var columns: [[Clip]] = []
        var empties: [[Int]] = []
        var inSession = Set<String>()
        for t in 0..<tracks {
            var col: [Clip] = []
            var empty: [Int] = []
            for s in 0..<SessionController.scenes {
                let info = session.slot(SlotID(track: t, scene: s))
                for p in [info.path, info.homePath] { if let p { inSession.insert(p.precomposedStringWithCanonicalMapping) } }
                if info.status == .empty { empty.append(s) }
                guard info.status == .ready, let p = info.homePath else { continue }
                let f = features(p)
                col.append(Clip(scene: s, name: SlotInfo.displayName(info.name), rawName: info.name, path: p,
                                density: f?.density ?? info.analysis?.onsetsPerBeat, features: f))
            }
            columns.append(col)
            empties.append(empty)
        }
        let roles = (0..<tracks).map { role($0, clips: columns[$0]) }
        let playingTracks = (0..<tracks).filter { playing[$0] != nil }
        let playingRoles = playingTracks.map { roles[$0] }
        let count = playingTracks.count
        func current(_ t: Int) -> Clip? { playing[t].flatMap { s in columns[t].first { $0.scene == s } } }
        let sounding = playingTracks.compactMap { t in current(t).map { (t, $0) } }
        let densities = playingTracks.compactMap { current($0)?.density }.sorted()
        let median = densities.isEmpty ? nil : densities[densities.count / 2]
        func phrases(_ t: Int) -> Double { max(0, now - changedAt[t]) / Self.phraseBeats }
        // How long what is playing has gone without any change, in bars.
        let stillBars = count == 0 ? 0 : Int(max(0, now - (playingTracks.map { changedAt[$0] }.max() ?? now)) / 4)
        let stillText: String? = stillBars >= 8 ? "what's playing hasn't changed for \(stillBars) bars" : nil
        func starsBonus(_ name: String) -> (Double, String?) {
            guard let v = clipStars(name) else { return (0, nil) }
            return (0.05 * (v - 3), Self.starsText(v))
        }

        // Bring in a silent track (or start, if nothing is playing).
        for t in 0..<tracks where playing[t] == nil && !columns[t].isEmpty {
            let (need, why) = Self.need(roles[t], playing: playingRoles)
            let clip: Clip
            var detail: [String] = [Self.energyText(count, count + 1)]
            if let median {
                clip = columns[t].min { a, b in
                    Self.logRatio(a.density ?? median, median) < Self.logRatio(b.density ?? median, median)
                }!
                if let d = clip.density {
                    let r = d / max(median, 0.05)
                    detail.append(r > 1.4 ? "denser than what's playing (\(Self.num(d)) hits per beat, the median \(Self.num(median))): it pushes"
                                  : r < 0.7 ? "less dense than what's playing (\(Self.num(d)) hits per beat): it comes in without getting in the way"
                                  : "on a par with what's playing (\(Self.num(d)) hits per beat)")
                }
            } else {
                clip = columns[t].min { ($0.density ?? 99) < ($1.density ?? 99) }!
                if let d = clip.density { detail.append("it is the least dense on the track (\(Self.num(d)) hits per beat): it comes in softly") }
            }
            if let k = keyText(t, scene: clip.scene) { detail.append(k) }
            if let l = likeness(clip.features, track: t, playing: sounding) { detail.append(l) }
            if count > 0, phrases(t) >= 1 { detail.append("\(trackName(t)) has been silent for \(Int(phrases(t))) phrase\(Int(phrases(t)) == 1 ? "" : "s")") }
            if let s = stillText { detail.append(s) }
            let (bonus, starsWhy) = starsBonus(clip.name)
            if let starsWhy { detail.append(starsWhy) }
            let score = need + min(0.3, 0.1 * (count == 0 ? 0 : phrases(t))) + bonus
            let kind: Suggestion.Kind = count == 0 ? .start : .enter
            let title = count == 0 ? "Start with “\(clip.name)” on \(trackName(t))" : "Bring in “\(clip.name)” on \(trackName(t))"
            out.append(Suggestion(id: 0, kind: kind, track: t, title: title, reason: why + ".",
                                  action: .launch(SlotID(track: t, scene: clip.scene)),
                                  key: "entra:\(t):\(clip.scene)", score: score, detail: detail))
        }

        // Swap what plays for another clip of the track: similar, but more or less dense.
        for t in playingTracks {
            guard let cur = current(t), let dc = cur.density else { continue }
            let others = columns[t].filter { $0.scene != cur.scene && $0.density != nil }
            func dist(_ c: Clip) -> Double {
                if let a = cur.features, let b = c.features { return Similarity.distance(a, b) }
                return 1 + Self.logRatio(c.density!, dc)
            }
            let stale = phrases(t)
            for denser in [true, false] {
                let pool = others.filter { denser ? $0.density! > dc * 1.2 + 0.05 : $0.density! < dc / 1.2 - 0.05 }
                guard let best = pool.min(by: { dist($0) < dist($1) }) else { continue }
                let d = dist(best)
                var score = 0.45 + min(0.35, 0.12 * stale) - 0.08 * min(d, 3)
                if denser && count <= 2 { score += 0.1 }
                if !denser && count >= 5 { score += 0.1 }
                let reason: String
                if stale >= 2 {
                    reason = "“\(cur.name)” has been the same for \(Int(stale)) phrases: \(denser ? "a denser clip" : "a calmer one") from the same track freshens it up without touching the rest."
                } else if denser {
                    reason = count <= 2 ? "Not much is playing: the same track, denser, pushes without adding another." : "To go up a notch without changing color: the same track, denser."
                } else {
                    reason = count >= 5 ? "\(count) tracks are playing: the same one, calmer, leaves room." : "To ease off without removing anything: the same track, calmer."
                }
                var detail = ["\(denser ? "More" : "Less") dense than the one playing (\(Self.num(best.density!)) vs. \(Self.num(dc)) hits per beat); energy goes \(denser ? "up" : "down") a little"]
                if let a = cur.features, let b = best.features {
                    let tt = Similarity.terms(a, b)
                    if tt.timbre < 0.35 { detail.append("almost the same timbre as “\(cur.name)”") }
                    else if tt.timbre < 0.7 { detail.append("similar timbre to “\(cur.name)”") }
                    else { detail.append("it changes the color of the track") }
                }
                if let k = keyText(t, scene: best.scene) { detail.append(k) }
                if let s = stillText { detail.append(s) }
                let (bonus, starsWhy) = starsBonus(best.name)
                if let starsWhy { detail.append(starsWhy) }
                score += bonus
                out.append(Suggestion(id: 0, kind: .swap, track: t, title: "Swap \(trackName(t)) for “\(best.name)”",
                                      reason: reason, action: .launch(SlotID(track: t, scene: best.scene)),
                                      key: "cambia:\(t):\(best.scene)", score: score, detail: detail))
            }
        }

        // Bring a similar sample from the library into an empty cell.
        if let library, !library.entries.isEmpty {
            let key = session.key, bpm = session.bpm
            for t in 0..<tracks where roles[t] != .otro {
                guard let target = empties[t].first else { continue }
                let reference = current(t)?.features ?? columns[t].first { $0.features != nil }?.features
                let role = roles[t]
                var pool: [(Double, SampleFeatures)] = []
                // First what barely needs stretching or transposing; if there is nothing, the net is
                // widened (LoopGrid transposes it anyway), paying the difference.
                for strict in [true, false] where pool.isEmpty {
                    for e in library.entries where e.role == role && e.kind == .loop && !inSession.contains(e.path) {
                        var cost = strict ? 0.0 : 0.5
                        if let b = e.bpm {
                            let r = Similarity.tempoRelation(bpm, b)
                            guard strict ? r.stretch > 0.8 && r.stretch < 1.25 : r.stretch > 0.7 && r.stretch < 1.43 else { continue }
                            cost += r.cost * 0.3
                        }
                        if e.tonal {
                            let rel = Similarity.keyRelation(key, e.musicalKey)
                            guard rel.compatible || !strict else { continue }
                            cost += rel.penalty
                        }
                        pool.append(((reference.map { Similarity.distance($0, e) } ?? 0) + cost, e))
                    }
                }
                pool.sort { $0.0 < $1.0 }
                var offered = 0
                for (d, e) in pool where offered < 3 {
                    guard SampleIndex.isLocal(e.path) else { continue }
                    offered += 1
                    var why: [String] = []
                    if let reference { why = Array(Similarity.reasons(reference, e).filter { !$0.hasPrefix("also") }.prefix(3)) }
                    else {
                        if e.tonal, let k = e.key {
                            why.append(Similarity.keyRelation(key, e.musicalKey).compatible
                                       ? "in \(k), which fits \(key.short)" : "in \(k), transposed to \(key.short)")
                        }
                        if let b = e.bpm { why.append("at \(Int(b.rounded())) BPM") }
                    }
                    let n = columns[t].count
                    let reason = n <= 2 ? "On \(trackName(t)) there \(n == 0 ? "is nothing" : n == 1 ? "is only one clip" : "are only two clips"): a new one from the library gives you more to choose from."
                        : reference == nil ? "Something new for \(trackName(t)), from the library." : "A new sample from the library, similar to the one on \(trackName(t))."
                    var detail = ["From “\(e.group)”" + (why.isEmpty ? "" : ": " + why.joined(separator: ", "))]
                    if playing[t] != nil { detail.append("it replaces the one playing; the energy hardly changes") }
                    else { detail.append(Self.energyText(count, count + 1)) }
                    if let s = stillText { detail.append(s) }
                    detail.append("it goes to cell \(target + 1), which is empty")
                    var score = 0.5 + (playing[t] != nil ? 0.1 : 0) - 0.06 * min(d, 4) - 0.05 * Double(offered - 1)
                    if columns[t].count <= 2 { score += 0.1 }
                    out.append(Suggestion(id: 0, kind: .bring, track: t,
                                          title: "Add “\(SlotInfo.displayName(e.name))” to \(trackName(t))", reason: reason,
                                          action: .load(path: e.path, into: SlotID(track: t, scene: target), autoPitch: !role.percussive),
                                          key: "trae:\(t):\(e.path)", score: score, detail: detail))
                }
            }
        }

        // Drop a track: the mix breathes.
        if count >= 4 {
            let densest = playingTracks.max { (current($0)?.density ?? 0) < (current($1)?.density ?? 0) }
            let bassiest = playingTracks.max { (current($0)?.features?.bass ?? 0) < (current($1)?.features?.bass ?? 0) }
            for t in playingTracks {
                let stale = phrases(t)
                var score = 0.25 + 0.06 * Double(count) + min(0.25, 0.08 * stale)
                let reason: String
                if roles[t] == .bateria {
                    score += 0.1
                    reason = "\(count) tracks are playing: a break without drums, and it comes back stronger."
                } else if stale >= 1 {
                    reason = "\(count) tracks are playing and this one has been the same for \(Int(stale)) phrase\(Int(stale) == 1 ? "" : "s"): let it breathe."
                } else {
                    reason = "\(count) tracks are playing: let the mix breathe."
                }
                var detail = [Self.energyText(count, count - 1)]
                if t == densest, let d = current(t)?.density { detail.append("it is the densest of what's playing (\(Self.num(d)) hits per beat)") }
                if t == bassiest, (current(t)?.features?.bass ?? 0) > 0.3 { detail.append("it adds the most bass: it clears the low end") }
                if let s = stillText { detail.append(s) }
                if let name = current(t)?.rawName, let v = clipStars(name) {
                    detail.append(Self.starsText(v))
                    score -= 0.05 * (v - 3)
                }
                out.append(Suggestion(id: 0, kind: .drop, track: t, title: "Take out \(trackName(t)) for a while", reason: reason,
                                      action: .stop(track: t), key: "quita:\(t)", score: score, detail: detail))
            }
        }
        return out
    }

    /// The best ones, of different types and tracks while possible, without repeating what was seen.
    func choose(_ all: [Suggestion]) -> [Suggestion] {
        let sorted = all.sorted { $0.score > $1.score || $0.score == $1.score && $0.key < $1.key }
        func pick(_ pool: [Suggestion]) -> [Suggestion] {
            var out: [Suggestion] = []
            var kinds = Set<String>(), tracks = Set<Int>()
            for pass in 0..<3 {
                for s in pool where out.count < Self.maxCards && !out.contains(where: { $0.key == s.key }) {
                    if pass == 0 && (kinds.contains(s.kind.rawValue) || tracks.contains(s.track)) { continue }
                    if pass == 1 && tracks.contains(s.track) { continue }
                    out.append(s)
                    kinds.insert(s.kind.rawValue)
                    tracks.insert(s.track)
                }
            }
            return out.sorted { $0.score > $1.score }
        }
        let need = min(2, sorted.count)
        var out = pick(sorted.filter { !seen.contains($0.key) })
        if out.count < need {
            // Almost everything has been seen: new round. First filled with what is not in
            // view now and, if there is no other way, with the current ones.
            seen.removeAll()
            let current = Set(cards.map(\.key))
            let rest = sorted.filter { s in !out.contains { $0.key == s.key } }
            for s in rest.filter({ !current.contains($0.key) }) + rest.filter({ current.contains($0.key) }) where out.count < Self.maxCards {
                out.append(s)
            }
        }
        return out
    }
}
