import Foundation

/// A search result, with the sentence on why it fits.
public struct SearchResult: Sendable {
    public var item: LibraryClip
    /// Penalty: lower is better.
    public var penalty: Double
    /// 0-100, for the interface.
    public var fit: Int
    public var why: String
}

/// Orders the library according to a `SearchQuery`. Prepared once per library (percentiles by
/// track type) and each search is one pass over all samples: with 20,000, milliseconds.
public final class LibrarySearcher {
    public let items: [LibraryClip]
    private var sorted: [SampleRole: [SearchQuery.Trait: [Double]]] = [:]
    private var roleCount: [SampleRole: Int] = [:]
    /// Words from each sample's name and song, already folded (no accents or capitals).
    private let nameTokens: [[String]]

    /// Percentile of each feature of each sample within its type (NaN if the data is missing).
    private var pctTable: [[Double]] = []

    public init(items: [LibraryClip]) {
        self.items = items
        var values: [SampleRole: [SearchQuery.Trait: [Double]]] = [:]
        for it in items {
            let f = it.features
            roleCount[f.role, default: 0] += 1
            for t in SearchQuery.Trait.allCases {
                if let v = Self.value(f, t) { values[f.role, default: [:]][t, default: []].append(v) }
            }
        }
        for (r, byTrait) in values { sorted[r] = byTrait.mapValues { $0.sorted() } }
        nameTokens = items.map { it in
            Self.nameTokens(it.features.name + " " + it.features.group + " " + (it.features.track ?? ""))
        }
        pctTable.reserveCapacity(items.count)
        for it in items {
            pctTable.append(SearchQuery.Trait.allCases.map { percentile(it.features, $0) ?? .nan })
        }
    }

    /// Words of a name, without accents or capitals (cheaper than `NaturalSearch.tokenize`).
    static func nameTokens(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Precomputed percentile of sample `idx`.
    @inline(__always) func pct(_ idx: Int, _ t: SearchQuery.Trait) -> Double? {
        let v = pctTable[idx][Self.traitIndex(t)]
        return v.isNaN ? nil : v
    }

    @inline(__always) static func traitIndex(_ t: SearchQuery.Trait) -> Int {
        switch t {
        case .brightness: return 0
        case .density: return 1
        case .bass: return 2
        case .level: return 3
        case .tonalness: return 4
        }
    }

    public convenience init(index: SampleIndex) {
        self.init(items: index.entries.map { LibraryClip(features: $0) })
    }

    /// The value of a feature on the scale on which it's compared.
    public static func value(_ f: SampleFeatures, _ t: SearchQuery.Trait) -> Double? {
        switch t {
        case .brightness: return log2(f.centroid + 50)
        case .density: return f.density.map { log2($0 + 0.25) }
        case .bass: return f.bass
        case .level: return f.rmsDb
        case .tonalness: return f.tonalness
        }
    }

    /// How much must happen for "more" to be noticeable.
    static func margin(_ t: SearchQuery.Trait) -> Double {
        switch t {
        case .brightness: return 0.2
        case .density: return 0.25
        case .bass: return 0.05
        case .level: return 1.5
        case .tonalness: return 0.08
        }
    }

    /// 0...1: what share of those of its type have the feature below.
    public func percentile(_ f: SampleFeatures, _ t: SearchQuery.Trait) -> Double? {
        guard let v = Self.value(f, t), let arr = sorted[f.role]?[t], !arr.isEmpty else { return nil }
        // Binary search: the lower ones and half of the equal ones.
        var lo = 0, hi = arr.count
        while lo < hi { let m = (lo + hi) / 2; if arr[m] < v { lo = m + 1 } else { hi = m } }
        var up = lo
        while up < arr.count, arr[up] == v { up += 1 }
        return arr.count == 1 ? 0.5 : (Double(lo) + Double(up - lo) / 2) / Double(arr.count)
    }

    // MARK: - Searching

    public func search(_ text: String, context: SearchContext, count: Int = 8) -> (query: SearchQuery, results: [SearchResult]) {
        let q = NaturalSearch.parse(text, context: context)
        return (q, search(q, context: context, count: count))
    }

    /// What the query takes as reference ("these guitars", "this", what's playing).
    func references(_ q: SearchQuery, _ ctx: SearchContext) -> [SampleFeatures] {
        if !q.referenceRoles.isEmpty {
            let r = ctx.playing.filter { q.referenceRoles.contains($0.role) }
            if !r.isEmpty { return r }
            // "these guitars" with the focus on a guitar that isn't playing.
            if let f = ctx.focus, q.referenceRoles.contains(f.role) { return [f] }
            return []
        }
        if q.referenceFocus, let f = ctx.focus { return [f] }
        if q.referenceFocus || q.referencePlaying { return ctx.playing.isEmpty ? ctx.focus.map { [$0] } ?? [] : ctx.playing }
        return []
    }

    static func roleLabel(_ r: SampleRole, plural: Bool) -> String {
        switch r {
        case .bateria: return plural ? "the drums" : "the drums"
        case .percusion: return plural ? "the percussion" : "the percussion"
        case .bajo: return plural ? "the basses" : "the bass"
        case .voz: return plural ? "the vocals" : "the vocals"
        case .teclas: return "the keys"
        case .guitarra: return plural ? "the guitars" : "the guitar"
        case .sinte: return plural ? "the synths" : "the synth"
        case .pad: return plural ? "the pads" : "the pad"
        case .resto: return plural ? "the “other” loops" : "the “other” loop"
        case .instrumental: return plural ? "the instrumentals" : "the instrumental"
        case .instrumento: return plural ? "the instruments" : "the instrument"
        case .otro: return plural ? "the rest" : "the rest"
        }
    }

    static func feminine(_ r: SampleRole) -> Bool { [.bateria, .percusion, .voz, .guitarra, .teclas, .instrumental].contains(r) }

    static func adjective(_ t: SearchQuery.Trait, _ dir: Int, fem: Bool) -> String {
        switch (t, dir > 0) {
        case (.brightness, true): return "brighter"
        case (.brightness, false): return "darker"
        case (.density, true): return "denser"
        case (.density, false): return "sparser"
        case (.bass, true): return "bassier"
        case (.bass, false): return "less bassy"
        case (.level, true): return "louder"
        case (.level, false): return "softer"
        case (.tonalness, true): return "more melodic"
        case (.tonalness, false): return "noisier"
        }
    }

    static func num(_ v: Double) -> String { String(format: "%.1f", v) }

    static func traitText(_ t: SearchQuery.Trait, _ f: SampleFeatures) -> String {
        switch t {
        case .brightness: return "\(Int(f.centroid.rounded())) Hz"
        case .density: return f.density.map { "\(num($0)) hits per beat" } ?? "?"
        case .bass: return "bass \(Int((f.bass * 100).rounded()))%"
        case .level: return "\(Int(f.rmsDb.rounded())) dB"
        case .tonalness: return "\(Int((f.tonalness * 100).rounded()))% notes"
        }
    }

    /// Correlation of two timbre profiles (13 bands): 1 = the same area of the spectrum.
    static func correlation(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, a.count > 1 else { return 0 }
        let n = Double(a.count)
        var ma = 0.0, mb = 0.0
        for i in 0..<a.count { ma += Double(a[i]); mb += Double(b[i]) }
        ma /= n; mb /= n
        var sab = 0.0, saa = 0.0, sbb = 0.0
        for i in 0..<a.count {
            let x = Double(a[i]) - ma, y = Double(b[i]) - mb
            sab += x * y; saa += x * x; sbb += y * y
        }
        return saa > 0 && sbb > 0 ? sab / (saa * sbb).squareRoot() : 0
    }

    public func search(_ q: SearchQuery, context ctx: SearchContext, count: Int = 8) -> [SearchResult] {
        let refs = references(q, ctx)
        let focus = refs.first
        let playingRoles = ctx.playing.map(\.role)

        // Valid types and what each one costs.
        var rolePenalty: [SampleRole: Double] = [:]
        var needText: [SampleRole: String] = [:]
        if !q.roles.isEmpty {
            for r in q.roles { rolePenalty[r] = 0 }
            // None of that type in the library: those of its family, with a penalty.
            if q.roles.allSatisfy({ (roleCount[$0] ?? 0) == 0 }) {
                for r in SampleRole.allCases where q.roles.contains(where: { $0.distance(to: r) <= 0.5 && r != .otro }) {
                    rolePenalty[r] = 1.5
                }
            }
        } else if q.mode == .complement {
            let present = playingRoles + refs.map(\.role)
            for r in SampleRole.allCases where r != .otro && r != .resto && !q.excludedRoles.contains(r)
                && !q.referenceRoles.contains(r) && (roleCount[r] ?? 0) > 0 {
                let (need, why) = Suggester.need(r, playing: present)
                rolePenalty[r] = (1 - need) * 2.5 + (present.contains(r) ? 1 : 0)
                needText[r] = why
            }
        } else if (q.mode == .similar || q.mode == .opposite), let f = focus {
            rolePenalty[f.role] = 0
        }
        for r in q.excludedRoles { rolePenalty[r] = nil }
        let anyRole = rolePenalty.isEmpty

        // Tempo and key: the stated ones weigh a lot; the session's, little (LoopGrid stretches and transposes).
        let explicitBpm = q.bpm != nil
        let targetBpm = q.bpm ?? ctx.bpm ?? refs.compactMap(\.bpm).first
        let tempoWeight: Double = explicitBpm ? 2.5 : q.mode == .complement ? 1.0 : q.mode == .similar ? 0 : 0.2
        let targetKey = q.key ?? ctx.key ?? refs.first(where: \.tonal)?.musicalKey
        let keyWeight: Double = q.key != nil ? 2.5 : q.mode == .complement ? 2.0 : q.mode == .similar ? 0 : 0.25

        // References for "more … than": those playing of the searched type, or the sentence's.
        var relRefs = refs
        if !q.roles.isEmpty {
            let same = ctx.playing.filter { q.roles.contains($0.role) }
            if !same.isEmpty, q.referenceRoles.isEmpty, !q.referenceFocus { relRefs = same }
        }
        if relRefs.isEmpty, q.traits.contains(where: \.relative) {
            relRefs = ctx.focus.map { [$0] } ?? ctx.playing
        }
        var refValue: [SearchQuery.Trait: Double] = [:]
        for t in SearchQuery.Trait.allCases {
            let vs = relRefs.compactMap { Self.value($0, t) }
            if !vs.isEmpty { refValue[t] = vs.reduce(0, +) / Double(vs.count) }
        }

        // Complement: the mean timbre of the reference and whether it already has low end.
        var refTimbre: [Float] = []
        if q.mode == .complement, !refs.isEmpty, let n = refs.first?.timbre.count, n > 0 {
            refTimbre = [Float](repeating: 0, count: n)
            for r in refs where r.timbre.count == n { for i in 0..<n { refTimbre[i] += r.timbre[i] / Float(refs.count) } }
        }
        let refHeavyBass = refs.contains { $0.role != .bateria && $0.role != .percusion && $0.bass > 0.5 }

        // Percentiles of the focus for "the opposite".
        var focusPct: [SearchQuery.Trait: Double] = [:]
        if q.mode == .opposite, let f = focus {
            for t in [SearchQuery.Trait.brightness, .density, .bass, .level] { focusPct[t] = percentile(f, t) }
        }

        let words = q.words.filter { $0.count >= 3 }
        var scored: [(Double, Int)] = []
        scored.reserveCapacity(min(items.count, 4096))
        for (idx, it) in items.enumerated() {
            let e = it.features
            if ctx.exclude.contains(e.path) || e.path == focus?.path { continue }
            var pen: Double
            if anyRole {
                if q.excludedRoles.contains(e.role) { continue }
                pen = 0
            } else {
                guard let rp = rolePenalty[e.role] else { continue }
                pen = rp
            }
            if !q.excludedWords.isEmpty, nameTokens[idx].contains(where: { t in q.excludedWords.contains { t.hasPrefix($0) } }) { continue }

            // Tempo.
            if let tb = targetBpm, tempoWeight > 0 {
                if let b = e.bpm {
                    let cost = q.strictTempo ? abs(log2(b / tb)) / log2(1.15) : Similarity.tempoRelation(tb, b).cost
                    pen += tempoWeight * min(cost, 3)
                    if explicitBpm, cost > 1.6 { pen += 4 }
                } else {
                    pen += tempoWeight * 1.2
                }
            }
            // Key.
            if let tk = targetKey, keyWeight > 0 {
                if e.tonal, let k = e.musicalKey {
                    pen += keyWeight * Similarity.keyRelation(tk, k).penalty
                } else if q.key != nil, !e.role.percussive {
                    pen += keyWeight * 0.4
                }
            }
            // Traits.
            for w in q.traits {
                guard let v = Self.value(e, w.trait) else { pen += 0.8 * w.weight; continue }
                let dir = Double(w.direction)
                if w.relative, let r = refValue[w.trait] {
                    let m = Self.margin(w.trait)
                    let diff = (v - r) * dir
                    if diff > m { pen += 0.05 * min(3, diff / m) } else { pen += w.weight * (2 + (m - diff) / m) }
                } else if let p = pct(idx, w.trait) {
                    pen += w.weight * 2.2 * (w.direction > 0 ? 1 - p : p)
                }
            }
            // Modes.
            switch q.mode {
            case .similar:
                if let f = focus { pen += Similarity.distance(f, e) }
            case .opposite:
                if let f = focus {
                    for (t, fp) in focusPct { if let p = pct(idx, t) { pen += 1.2 * abs(p - (1 - fp)) } }
                    pen += 0.6 * max(0, 1 - Similarity.terms(f, e).timbre)
                }
            case .complement:
                if !refTimbre.isEmpty { pen += 1.2 * max(0, Self.correlation(e.timbre, refTimbre)) }
                if refHeavyBass, e.bass > 0.5, !e.role.percussive { pen += 0.8 }
            case .describe:
                break
            }
            // Name.
            if !words.isEmpty {
                let toks = nameTokens[idx]
                if words.contains(where: { w in toks.contains { $0 == w || $0.hasPrefix(w) && w.count >= 4 } }) { pen -= 1.5 }
            }
            // Hit or loop.
            if let k = q.kind { if e.kind != k { pen += 2 } } else if e.kind == .oneShot { pen += 0.5 }
            scored.append((pen, idx))
        }
        scored.sort { $0.0 < $1.0 || $0.0 == $1.0 && $0.1 < $1.1 }

        // Variety: in complement, at most half of one type; never two with the same name.
        var out: [SearchResult] = []
        var perRole: [SampleRole: Int] = [:]
        var names = Set<String>()
        let roleCap = q.mode == .complement && q.roles.isEmpty ? max(2, (count + 1) / 2) : Int.max
        var skipped: [(Double, Int)] = []
        for (pen, idx) in scored {
            if out.count >= count { break }
            let e = items[idx].features
            guard names.insert(e.name).inserted else { continue }
            if perRole[e.role, default: 0] >= roleCap { skipped.append((pen, idx)); continue }
            perRole[e.role, default: 0] += 1
            out.append(result(items[idx], pen, q, ctx, refs: refs, relRefs: relRefs, targetBpm: targetBpm, targetKey: targetKey,
                              needText: needText, matched: words, tokens: nameTokens[idx]))
        }
        for (pen, idx) in skipped where out.count < count {
            out.append(result(items[idx], pen, q, ctx, refs: refs, relRefs: relRefs, targetBpm: targetBpm, targetKey: targetKey,
                              needText: needText, matched: words, tokens: nameTokens[idx]))
        }
        return out
    }

    // MARK: - The why

    func refLabel(_ q: SearchQuery, _ refs: [SampleFeatures]) -> String {
        if let r = q.referenceRoles.first { return Self.roleLabel(r, plural: refs.count > 1) }
        if q.referenceFocus, let f = refs.first { return "“\(f.name)”" }
        if refs.count == 1, let f = refs.first { return "“\(f.name)”" }
        return "what's playing"
    }

    func result(_ item: LibraryClip, _ pen: Double, _ q: SearchQuery, _ ctx: SearchContext, refs: [SampleFeatures],
                relRefs: [SampleFeatures], targetBpm: Double?, targetKey: MusicalKey?, needText: [SampleRole: String],
                matched: [String], tokens: [String]) -> SearchResult {
        let e = item.features
        let fem = Self.feminine(e.role)
        var parts: [String] = []
        if let why = needText[e.role] {
            parts.append("\(e.role.title): \(why.prefix(1).lowercased() + why.dropFirst())")
        } else if !q.roles.isEmpty || q.mode != .describe {
            parts.append(e.role.title)
        }
        if q.mode == .similar, let f = refs.first {
            parts += Similarity.reasons(f, e).prefix(3).map { $0 }
        }
        if q.mode == .opposite, let f = refs.first {
            var diffs: [String] = []
            for t in [SearchQuery.Trait.brightness, .density, .bass] {
                guard let a = Self.value(f, t), let b = Self.value(e, t), abs(b - a) > Self.margin(t) else { continue }
                diffs.append(Self.adjective(t, b > a ? 1 : -1, fem: fem))
            }
            parts.append("the opposite of “\(f.name)”" + (diffs.isEmpty ? "" : ": " + diffs.joined(separator: ", ")))
        }
        if let tb = targetBpm, q.bpm != nil || q.mode == .complement, let b = e.bpm {
            let r = Similarity.tempoRelation(tb, b)
            let pct = Int(((q.strictTempo ? b / tb : r.stretch) - 1) * 100)
            if r.factor != 1, !q.strictTempo {
                parts.append("\(Int(b.rounded())) BPM, \(r.factor > 1 ? "at half time" : "at double time")" + (abs(pct) >= 3 ? " (stretched \(pct > 0 ? "+" : "")\(pct)%)" : ""))
            } else if abs(pct) < 3 {
                parts.append("\(Int(b.rounded())) BPM, in tempo")
            } else {
                parts.append("\(Int(b.rounded())) BPM (stretched \(pct > 0 ? "+" : "")\(pct)%)")
            }
        }
        if let tk = targetKey, q.key != nil || q.mode == .complement {
            if e.tonal, let k = e.musicalKey {
                switch Similarity.keyRelation(tk, k) {
                case .same, .atonal: parts.append("in \(k.short)")
                case .relative: parts.append("in \(k.short), relative of \(tk.short)")
                case .fifth: parts.append("in \(k.short), neighbor of \(tk.short)")
                case .other(let st): parts.append("in \(k.short) (transposed \(st > 0 ? "+" : "")\(st))")
                }
            } else {
                parts.append("no key to clash")
            }
        }
        for w in q.traits where w.weight >= 0.4 {
            if w.relative, !relRefs.isEmpty, let v = Self.value(e, w.trait) {
                let vs = relRefs.compactMap { Self.value($0, w.trait) }
                let r = vs.isEmpty ? v : vs.reduce(0, +) / Double(vs.count)
                let ok = (v - r) * Double(w.direction) > Self.margin(w.trait)
                let label = q.referenceRoles.isEmpty && relRefs.count == 1 ? "“\(relRefs[0].name)”" : refLabel(q, relRefs)
                let ref = relRefs.count == 1 ? Self.traitText(w.trait, relRefs[0]) : "the average"
                parts.append("\(ok ? "" : "not ")\(Self.adjective(w.trait, w.direction, fem: fem)) than \(label) (\(Self.traitText(w.trait, e)) vs. \(ref))")
            } else if let p = percentile(e, w.trait) {
                let n = Int(((w.direction > 0 ? p : 1 - p) * 100).rounded())
                let roleWord = Self.roleLabel(e.role, plural: true)
                parts.append(n >= 50 ? "\(Self.adjective(w.trait, w.direction, fem: fem)) than \(n)% of \(roleWord)"
                                     : "not clearly \(Self.adjective(w.trait, w.direction, fem: fem).replacingOccurrences(of: "more ", with: "")) (only \(n)%)")
            }
        }
        if q.mode == .complement, !refs.isEmpty {
            let corr = Self.correlation(e.timbre, refs[0].timbre)
            if corr < 0.3 { parts.append("timbre in a different range from \(refLabel(q, refs))") }
            else if corr > 0.7 { parts.append("timbre close to \(refLabel(q, refs))") }
        }
        if let w = matched.first(where: { w in tokens.contains { $0 == w || $0.hasPrefix(w) && w.count >= 4 } }) {
            parts.append("“\(w)” in the name")
        }
        if let where_ = item.whereText { parts.append(where_) }
        if parts.isEmpty { parts.append(e.role.title) }
        var why = parts.joined(separator: " · ")
        why = why.prefix(1).uppercased() + why.dropFirst()
        let fit = Int((100 * exp(-max(0, pen) / 4)).rounded())
        return SearchResult(item: item, penalty: pen, fit: fit, why: why)
    }
}

/// The live search: redoes the preparation only when a library changes.
public final class LibrarySearchService {
    public var sources: [LibrarySource]
    private var searcher: LibrarySearcher?
    private var generations: [Int] = []

    public init(sources: [LibrarySource]) { self.sources = sources }

    public var current: LibrarySearcher {
        let all = sources + LibraryHub.extraSources
        let gens = all.map(\.generation)
        if let s = searcher, gens == generations { return s }
        let s = LibrarySearcher(items: LibraryHub.merged(sources))
        searcher = s
        generations = gens
        return s
    }
}

// MARK: - What's playing, for searching

public extension SessionController {
    /// A track's type: by its name, or the most common in its column.
    func trackRole(_ t: Int) -> SampleRole {
        if let r = SampleRole.from(text: mix[t].name) { return r }
        var count: [SampleRole: Int] = [:]
        for s in 0..<Self.scenes {
            guard let p = slots[t][s].path else { continue }
            count[suggest.features(p)?.role ?? SampleRole.guess(track: nil, path: p), default: 0] += 1
        }
        return count.filter { $0.key != .otro }.max { $0.value < $1.value }?.key ?? .otro
    }

    /// What plays, the chosen clip (`focusTrack`: the one playing on that track, or its first clip)
    /// and what's already in the session.
    func searchContext(focusTrack: Int? = nil) -> SearchContext {
        var playing: [SampleFeatures] = []
        var exclude = Set<String>()
        for t in 0..<Self.tracks {
            for s in 0..<Self.scenes { if let p = slots[t][s].path { exclude.insert(p.precomposedStringWithCanonicalMapping) } }
            if let s = playingSlot[t], let p = slots[t][s].path, let f = suggest.features(p) { playing.append(f) }
        }
        var focus: SampleFeatures?
        if let t = focusTrack {
            let s = playingSlot[t] ?? (0..<Self.scenes).first { slots[t][$0].path != nil }
            if let s, let p = slots[t][s].path { focus = suggest.features(p) }
        }
        return SearchContext(bpm: bpm, key: key, playing: playing, focus: focus ?? playing.last, exclude: exclude)
    }
}
