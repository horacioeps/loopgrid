import Foundation

/// `LoopGrid search-test`: normal phrases against the real index, with what is expected from
/// each one (what was understood and the first 8 results), hits by phrase type and timings
/// with 20,000 samples.
public enum SearchTest {
    public struct Expect {
        var mode: SearchQuery.Mode? = nil
        /// What was understood.
        var roles: [SampleRole]? = nil
        var referenceRoles: [SampleRole]? = nil
        var excludedRoles: [SampleRole]? = nil
        var bpm: Double? = nil
        var key: String? = nil
        var traits: [(SearchQuery.Trait, Int, Bool)] = []
        var words: [String] = []
        /// In the results.
        var resultRoles: Set<SampleRole>? = nil
        var notResultRoles: Set<SampleRole> = []
        /// That they fit the session's tempo and key (complement).
        var sessionFit = false
        var similar = false
        var opposite = false
        var group: String? = nil
    }

    struct Case {
        var category: String
        var phrase: String
        var context: String
        var expect: Expect
    }

    static func cases() -> [Case] {
        func c(_ cat: String, _ p: String, _ ctx: String, _ e: Expect) -> Case { Case(category: cat, phrase: p, context: ctx, expect: e) }
        func c(_ cat: String, _ p: String, _ e: Expect) -> Case { Case(category: cat, phrase: p, context: "vacio", expect: e) }
        return [
            c("type", "un bajo", Expect(roles: [.bajo], resultRoles: [.bajo])),
            c("type", "batería", Expect(roles: [.bateria], resultRoles: [.bateria])),
            c("type", "voces", Expect(roles: [.voz], resultRoles: [.voz])),
            c("type", "algo de guitarra", Expect(roles: [.guitarra], resultRoles: [.guitarra])),
            c("type", "unas teclas", Expect(roles: [.teclas], resultRoles: [.teclas])),
            c("type", "un piano", Expect(roles: [.teclas], resultRoles: [.teclas])),
            c("tempo", "bajo a 90", Expect(roles: [.bajo], bpm: 90, resultRoles: [.bajo])),
            c("tempo", "batería a 128 bpm", Expect(roles: [.bateria], bpm: 128, resultRoles: [.bateria])),
            c("tempo", "guitarra a ciento veinte", Expect(roles: [.guitarra], bpm: 120, resultRoles: [.guitarra])),
            c("tempo", "voz a 140", Expect(roles: [.voz], bpm: 140, resultRoles: [.voz])),
            c("tempo", "batería a mitad de tempo", "vacio140", Expect(roles: [.bateria], bpm: 70, resultRoles: [.bateria])),
            c("key", "pad brillante en re menor", Expect(roles: [.pad], key: "Dm", traits: [(.brightness, 1, false)], resultRoles: [.pad])),
            c("key", "bajo en Dm", Expect(roles: [.bajo], key: "Dm", resultRoles: [.bajo])),
            c("key", "guitarra en mi mayor", Expect(roles: [.guitarra], key: "E", resultRoles: [.guitarra])),
            c("key", "voz en fa sostenido menor", Expect(roles: [.voz], key: "F#m", resultRoles: [.voz])),
            c("key", "teclas en la menor", Expect(roles: [.teclas], key: "Am", resultRoles: [.teclas])),
            c("traits", "bajo oscuro a 90", Expect(roles: [.bajo], bpm: 90, traits: [(.brightness, -1, false)], resultRoles: [.bajo])),
            c("traits", "batería densa", Expect(roles: [.bateria], traits: [(.density, 1, false)], resultRoles: [.bateria])),
            c("traits", "batería suelta y suave", Expect(roles: [.bateria], traits: [(.density, -1, false), (.level, -1, false)], resultRoles: [.bateria])),
            c("traits", "guitarra brillante", Expect(roles: [.guitarra], traits: [(.brightness, 1, false)], resultRoles: [.guitarra])),
            c("traits", "bajo gordo", Expect(roles: [.bajo], traits: [(.bass, 1, false)], resultRoles: [.bajo])),
            c("traits", "voz suave", Expect(roles: [.voz], traits: [(.level, -1, false)], resultRoles: [.voz])),
            c("traits", "voz femenina lenta", Expect(roles: [.voz], traits: [(.density, -1, false)], words: ["female"], resultRoles: [.voz])),
            c("traits", "un pad muy oscuro", Expect(roles: [.pad], traits: [(.brightness, -1, false)], resultRoles: [.pad])),
            c("references", "batería más densa que la que suena", "bateria",
              Expect(roles: [.bateria], traits: [(.density, 1, true)], resultRoles: [.bateria])),
            c("references", "un bajo más brillante que este", "base",
              Expect(roles: [.bajo], traits: [(.brightness, 1, true)], resultRoles: [.bajo])),
            c("references", "algo parecido a esto", "base", Expect(mode: .similar, resultRoles: [.bajo], similar: true)),
            c("references", "otra guitarra como esta", "guitarras", Expect(mode: .similar, roles: [.guitarra], resultRoles: [.guitarra], similar: true)),
            c("references", "lo contrario de esto", "base", Expect(mode: .opposite, resultRoles: [.bajo], opposite: true)),
            c("negations", "algo sin batería a 120", Expect(excludedRoles: [.bateria], bpm: 120, notResultRoles: [.bateria])),
            c("negations", "bajo sin graves", Expect(roles: [.bajo], traits: [(.bass, -1, false)], resultRoles: [.bajo])),
            c("negations", "voz que no sea oscura", Expect(roles: [.voz], traits: [(.brightness, 1, false)], resultRoles: [.voz])),
            c("negations", "nada de voces, algo melódico", Expect(excludedRoles: [.voz], traits: [(.tonalness, 1, false)], notResultRoles: [.voz])),
            c("complement", "algo que complemente a estas guitarras", "guitarras",
              Expect(mode: .complement, roles: [], referenceRoles: [.guitarra], notResultRoles: [.guitarra], sessionFit: true)),
            c("complement", "un bajo que vaya con la batería", "bateria",
              Expect(mode: .complement, roles: [.bajo], referenceRoles: [.bateria], resultRoles: [.bajo], sessionFit: true)),
            c("complement", "qué le falta a esto", "base", Expect(mode: .complement, sessionFit: true)),
            c("complement", "algo que acompañe a la voz", "voz",
              Expect(mode: .complement, referenceRoles: [.voz], notResultRoles: [.voz], sessionFit: true)),
            c("names", "algo de night-drive", Expect(words: ["night-drive"], group: "night-drive")),
            c("names", "guitarra de night", Expect(roles: [.guitarra], words: ["night"], resultRoles: [.guitarra], group: "night")),
        ]
    }

    /// Contexts taken from the index itself: what “is playing” and what is already in the session.
    static func contexts(_ entries: [SampleFeatures]) -> [String: SearchContext] {
        func pick(_ group: String, _ role: SampleRole, _ n: Int = 1) -> [SampleFeatures] {
            let g = entries.filter { $0.group == group && $0.role == role && $0.kind == .loop }
            return Array((g.isEmpty ? entries.filter { $0.role == role && $0.kind == .loop } : g).prefix(n))
        }
        func ctx(_ playing: [SampleFeatures], focus: SampleFeatures?, group: String) -> SearchContext {
            let first = playing.first { $0.tonal } ?? playing.first
            return SearchContext(bpm: first?.bpm, key: first?.musicalKey ?? MusicalKey(tonic: 0, mode: .minor), playing: playing,
                                 focus: focus, exclude: Set(entries.filter { $0.group == group }.map(\.path)))
        }
        var out: [String: SearchContext] = [:]
        out["vacio"] = SearchContext(bpm: 120, key: MusicalKey(tonic: 9, mode: .minor))
        out["vacio140"] = SearchContext(bpm: 140, key: MusicalKey(tonic: 4, mode: .minor))
        let gtr = pick("night", .guitarra, 2)
        out["guitarras"] = ctx(gtr, focus: gtr.first, group: "night")
        let base = pick("night", .bateria) + pick("night", .bajo) + pick("night", .guitarra)
        out["base"] = ctx(base, focus: base.first { $0.role == .bajo }, group: "night")
        let drums = pick("night-drive", .bateria)
        out["bateria"] = ctx(drums, focus: drums.first, group: "night-drive")
        out["bateria"]?.bpm = drums.first?.bpm
        out["bateria"]?.key = MusicalKey(tonic: 9, mode: .major)
        let voz = pick("night-drive", .voz)
        out["voz"] = ctx(voz, focus: voz.first, group: "night-drive")
        return out
    }

    struct Outcome {
        var parseOK: Bool
        var parseWhy: [String]
        var resultShare: Double
        var resultWhy: [String]
        var ms: Double
        var ok: Bool { parseOK && resultShare >= 0.75 }
    }

    static func evaluate(_ c: Case, searcher: LibrarySearcher, ctx: SearchContext) -> (Outcome, SearchQuery, [SearchResult]) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let (q, results) = searcher.search(c.phrase, context: ctx, count: 8)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let e = c.expect
        var pw: [String] = []
        if let m = e.mode, q.mode != m { pw.append("mode \(q.mode.rawValue) ≠ \(m.rawValue)") }
        if let r = e.roles, Set(q.roles) != Set(r) { pw.append("types \(q.roles) ≠ \(r)") }
        if let r = e.referenceRoles, Set(q.referenceRoles) != Set(r) { pw.append("reference \(q.referenceRoles) ≠ \(r)") }
        if let r = e.excludedRoles, Set(q.excludedRoles) != Set(r) { pw.append("without \(q.excludedRoles) ≠ \(r)") }
        if let b = e.bpm, abs((q.bpm ?? 0) - b) > 0.5 { pw.append("tempo \(q.bpm.map { "\($0)" } ?? "none") ≠ \(b)") }
        if let k = e.key, q.key?.short != k { pw.append("key \(q.key?.short ?? "none") ≠ \(k)") }
        for (t, d, rel) in e.traits where !q.traits.contains(where: { $0.trait == t && $0.direction == d && $0.relative == rel }) {
            pw.append("trait \(t.rawValue) \(d > 0 ? "+" : "-")\(rel ? " relative" : "") not understood")
        }
        for w in e.words where !q.words.contains(w) { pw.append("word “\(w)” not understood") }

        // Results: each one meets everything that applies.
        var good = 0
        _ = good
        var rw: [String] = []
        let refs = searcher.references(q, ctx)
        var relRefs = refs
        if !q.roles.isEmpty {
            let same = ctx.playing.filter { q.roles.contains($0.role) }
            if !same.isEmpty, q.referenceRoles.isEmpty, !q.referenceFocus { relRefs = same }
        }
        // Distances of the half of its type to the focus, for “similar” and “opposite”.
        var medianDist: Double?
        if let f = refs.first, e.similar || e.opposite {
            let ds = searcher.items.filter { $0.features.role == f.role && $0.path != f.path }
                .map { Similarity.distance(f, $0.features, audioOnly: true) }.sorted()
            if !ds.isEmpty { medianDist = ds[ds.count / 2] }
        }
        func problems(_ f: SampleFeatures) -> [String] {
            var bad: [String] = []
            if let rr = e.resultRoles, !rr.contains(f.role) { bad.append("type \(f.role.rawValue)") }
            if e.notResultRoles.contains(f.role) { bad.append("forbidden type \(f.role.rawValue)") }
            if let b = q.bpm, e.bpm != nil {
                if let fb = f.bpm {
                    let cost = q.strictTempo ? abs(log2(fb / b)) / log2(1.15) : Similarity.tempoRelation(b, fb).cost
                    if cost > 1.3 { bad.append("tempo \(Int(fb))") }
                } else { bad.append("no tempo") }
            }
            if let k = q.key, e.key != nil, f.tonal, let fk = f.musicalKey, !Similarity.keyRelation(k, fk).compatible {
                bad.append("key \(fk.short)")
            }
            for (t, d, rel) in e.traits {
                if rel, !relRefs.isEmpty, let v = LibrarySearcher.value(f, t) {
                    let vs = relRefs.compactMap { LibrarySearcher.value($0, t) }
                    let ref = vs.reduce(0, +) / Double(max(1, vs.count))
                    if (v - ref) * Double(d) <= 0 { bad.append("\(t.rawValue) not \(d > 0 ? "more" : "less")") }
                } else if let p = searcher.percentile(f, t), d > 0 ? p < 0.5 : p > 0.5 {
                    bad.append("\(t.rawValue) p\(Int(p * 100))")
                }
            }
            if e.sessionFit {
                if let sb = ctx.bpm, let fb = f.bpm, Similarity.tempoRelation(sb, fb).cost > 1.3 { bad.append("tempo \(Int(fb)) vs. \(Int(sb))") }
                if let sk = ctx.key, f.tonal, let fk = f.musicalKey, !Similarity.keyRelation(sk, fk).compatible { bad.append("key \(fk.short)") }
            }
            if let m = medianDist, let fo = refs.first {
                let d = Similarity.distance(fo, f, audioOnly: true)
                if e.similar, d > m { bad.append("not that similar (\(String(format: "%.2f", d)) > median \(String(format: "%.2f", m)))") }
                if e.opposite, d < m { bad.append("not that opposite (\(String(format: "%.2f", d)) < median \(String(format: "%.2f", m)))") }
            }
            if let g = e.group, !f.group.lowercased().contains(g) { bad.append("song \(f.group)") }
            return bad
        }
        func ok(_ r: SearchResult) -> Bool { problems(r.item.features).isEmpty }
        for r in results {
            let bad = problems(r.item.features)
            if bad.isEmpty { good += 1 } else if rw.count < 3 { rw.append("“\(r.item.features.name)”: " + bad.joined(separator: ", ")) }
        }
        // How many in the whole library meet it (up to 8), without what is already in the session.
        var possible = 0
        for it in searcher.items where possible < results.count {
            let f = it.features
            if ctx.exclude.contains(f.path) || f.path == refs.first?.path { continue }
            if q.mode == .similar || q.mode == .opposite, let fo = refs.first, f.role != fo.role { continue }
            if problems(f).isEmpty { possible += 1 }
        }
        // What was achievable: if only 3 in the whole library qualify, the first 3 are checked.
        let achievable = min(results.count, possible)
        let goodTop = results.prefix(achievable).filter { ok($0) }.count
        let share = results.isEmpty ? 0 : achievable == 0 ? 1 : Double(goodTop) / Double(achievable)
        return (Outcome(parseOK: pw.isEmpty, parseWhy: pw, resultShare: share, resultWhy: rw, ms: ms), q, results)
    }

    /// `verbose`: prints each phrase with what was understood and the first 3.
    public static func run(index: SampleIndex, verbose: Bool = true) -> [CheckResult] {
        var out: [CheckResult] = []
        let entries = index.entries
        out.append(CheckResult("index with samples", pass: entries.count >= 100, value: Double(entries.count), limit: "≥ 100", ""))
        let t0 = Date()
        let searcher = LibrarySearcher(index: index)
        let prepMs = Date().timeIntervalSince(t0) * 1000
        let ctxs = contexts(entries)
        var byCat: [String: (ok: Int, n: Int, parse: Int, share: Double)] = [:]
        var order: [String] = []
        var maxMs = 0.0, total = 0, okCount = 0
        for c in cases() {
            guard let ctx = ctxs[c.context] else { continue }
            let (o, q, results) = evaluate(c, searcher: searcher, ctx: ctx)
            if byCat[c.category] == nil { order.append(c.category) }
            var b = byCat[c.category] ?? (0, 0, 0, 0)
            b.n += 1
            if o.ok { b.ok += 1; okCount += 1 }
            if o.parseOK { b.parse += 1 }
            b.share += o.resultShare
            byCat[c.category] = b
            total += 1
            maxMs = max(maxMs, o.ms)
            if verbose {
                print("\(o.ok ? "✓" : "✗") [\(c.category)] “\(c.phrase)” → \(q.understood.joined(separator: " · ")) — \(Int(o.resultShare * 100))% right, \(String(format: "%.1f", o.ms)) ms")
                for w in o.parseWhy { print("      understood: \(w)") }
                for w in o.resultWhy { print("      miss: \(w)") }
                for r in results.prefix(3) { print("      \(r.fit)  \(r.item.features.name) — \(r.why)") }
            }
        }
        for cat in order {
            let b = byCat[cat]!
            out.append(CheckResult("search: \(cat)", pass: Double(b.ok) / Double(b.n) >= 0.75, value: Double(b.ok) / Double(b.n),
                                   limit: "≥ 0.75", "\(b.ok)/\(b.n) phrases right; understood \(b.parse)/\(b.n); right results \(Int(b.share / Double(b.n) * 100))% on average"))
        }
        out.append(CheckResult("search: all the phrases", pass: Double(okCount) / Double(max(1, total)) >= 0.85,
                               value: Double(okCount) / Double(max(1, total)), limit: "≥ 0.85", "\(okCount)/\(total) phrases"))
        out.append(CheckResult("search: time with the real index", pass: maxMs < 50, value: maxMs, limit: "< 50 ms",
                               "\(entries.count) samples; preparing \(String(format: "%.1f", prepMs)) ms; the slowest phrase \(String(format: "%.1f", maxMs)) ms"))
        out += scale(entries, target: 20_000, ctxs: ctxs)
        out += parserChecks()
        return out
    }

    /// 20,000 samples (the index repeated with slightly changed paths and measures).
    static func scale(_ entries: [SampleFeatures], target: Int, ctxs: [String: SearchContext]) -> [CheckResult] {
        guard !entries.isEmpty else { return [] }
        var big: [SampleFeatures] = []
        big.reserveCapacity(target)
        var rng = SystemRandomNumberGenerator()
        var copy = 0
        while big.count < target {
            for var e in entries where big.count < target {
                if copy > 0 {
                    e.path += "#\(copy)"
                    e.name += " v\(copy)"
                    e.centroid *= Double.random(in: 0.85...1.15, using: &rng)
                    e.density = e.density.map { $0 * Double.random(in: 0.8...1.2, using: &rng) }
                    e.bass = min(1, e.bass * Double.random(in: 0.9...1.1, using: &rng))
                }
                big.append(e)
            }
            copy += 1
        }
        let t0 = Date()
        let s = LibrarySearcher(items: big.map { LibraryClip(features: $0) })
        let prep = Date().timeIntervalSince(t0) * 1000
        var times: [Double] = []
        var slowest = ("", 0.0)
        for c in cases() {
            guard let ctx = ctxs[c.context] else { continue }
            let t = DispatchTime.now().uptimeNanoseconds
            _ = s.search(c.phrase, context: ctx, count: 8)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
            times.append(ms)
            if ms > slowest.1 { slowest = (c.phrase, ms) }
        }
        times.sort()
        let mx = times.last ?? 0
        let mean = times.reduce(0, +) / Double(max(1, times.count))
        return [CheckResult("search: \(target) samples", pass: mx < 30, value: mx, limit: "< 30 ms on the Mac (100 on the iPad)",
                            "preparing \(String(format: "%.0f", prep)) ms (once per library); average phrase \(String(format: "%.1f", mean)) ms, the worst \(String(format: "%.1f", mx)) ms (“\(slowest.0)”)")]
    }

    /// The interpreter alone, without an index: what it must not confuse.
    static func parserChecks() -> [CheckResult] {
        let ctx = SearchContext(bpm: 100, key: MusicalKey(tonic: 0, mode: .minor))
        var bad: [String] = []
        func check(_ p: String, _ ok: (SearchQuery) -> Bool) { if !ok(NaturalSearch.parse(p, context: ctx)) { bad.append(p) } }
        check("algo para la voz en la menor") { $0.key?.short == "Am" && $0.referenceRoles == [.voz] }
        check("bajo a noventa y cinco") { $0.bpm == 95 }
        check("batería al doble") { $0.bpm == 200 && $0.strictTempo }
        check("sin graves") { $0.traits.first?.trait == .bass && $0.traits.first?.direction == -1 }
        check("una voz no muy brillante") { $0.traits.first?.direction == -1 && $0.roles == [.voz] }
        check("guitarra en F#m") { $0.key?.short == "F#m" }
        check("en si bemol") { $0.key?.short == "Bb" }
        check("bajo 90bpm") { $0.bpm == 90 }
        check("pad en la") { $0.key?.short == "A" }
        check("menos denso que esto") { $0.traits.first.map { $0.relative && $0.direction == -1 } ?? false && $0.referenceFocus }
        func english(_ p: String, _ ok: (SearchQuery) -> Bool) { if !ok(NaturalSearch.parse(p, context: ctx)) { bad.append(p) } }
        english("dark bass at 90") { $0.roles == [.bajo] && $0.bpm == 90 && $0.traits.first?.trait == .brightness && $0.traits.first?.direction == -1 && $0.words.isEmpty }
        english("a bass") { $0.roles == [.bajo] && $0.referenceRoles.isEmpty }
        english("something for the vocals in A minor") { $0.key?.short == "Am" && $0.referenceRoles == [.voz] && $0.words.isEmpty }
        english("a voice that is not very bright") { $0.roles == [.voz] && $0.traits.first?.direction == -1 }
        english("something that goes with these guitars") { $0.mode == .complement && $0.referenceRoles == [.guitarra] }
        english("the opposite of this") { $0.mode == .opposite && $0.referenceFocus }
        english("drums at double time") { $0.roles == [.bateria] && $0.bpm == 200 }
        english("bass at ninety five") { $0.bpm == 95 }
        english("less dense than this") { $0.traits.first.map { $0.relative && $0.direction == -1 } ?? false && $0.referenceFocus }
        english("female vocals") { $0.roles == [.voz] && $0.words.contains("female") }
        english("pad in B flat") { $0.key?.short == "Bb" && $0.roles == [.pad] }
        return [CheckResult("parser: tricky phrases", pass: bad.isEmpty, value: Double(21 - bad.count), limit: "21/21",
                            bad.isEmpty ? "all right" : "wrong: " + bad.joined(separator: " | "))]
    }
}
