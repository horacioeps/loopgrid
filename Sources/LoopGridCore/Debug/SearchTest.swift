import Foundation

/// `LoopGrid search-test`: frases normales contra el índice de verdad, con lo que se espera de
/// cada una (lo entendido y los 8 primeros resultados), aciertos por tipo de frase y tiempos
/// con 20.000 samples.
public enum SearchTest {
    public struct Expect {
        var mode: SearchQuery.Mode? = nil
        /// Lo entendido.
        var roles: [SampleRole]? = nil
        var referenceRoles: [SampleRole]? = nil
        var excludedRoles: [SampleRole]? = nil
        var bpm: Double? = nil
        var key: String? = nil
        var traits: [(SearchQuery.Trait, Int, Bool)] = []
        var words: [String] = []
        /// En los resultados.
        var resultRoles: Set<SampleRole>? = nil
        var notResultRoles: Set<SampleRole> = []
        /// Que cuadren con el tempo y la tonalidad de la sesión (complemento).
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
            c("tipo", "un bajo", Expect(roles: [.bajo], resultRoles: [.bajo])),
            c("tipo", "batería", Expect(roles: [.bateria], resultRoles: [.bateria])),
            c("tipo", "voces", Expect(roles: [.voz], resultRoles: [.voz])),
            c("tipo", "algo de guitarra", Expect(roles: [.guitarra], resultRoles: [.guitarra])),
            c("tipo", "unas teclas", Expect(roles: [.teclas], resultRoles: [.teclas])),
            c("tipo", "un piano", Expect(roles: [.teclas], resultRoles: [.teclas])),
            c("tempo", "bajo a 90", Expect(roles: [.bajo], bpm: 90, resultRoles: [.bajo])),
            c("tempo", "batería a 128 bpm", Expect(roles: [.bateria], bpm: 128, resultRoles: [.bateria])),
            c("tempo", "guitarra a ciento veinte", Expect(roles: [.guitarra], bpm: 120, resultRoles: [.guitarra])),
            c("tempo", "voz a 140", Expect(roles: [.voz], bpm: 140, resultRoles: [.voz])),
            c("tempo", "batería a mitad de tempo", "vacio140", Expect(roles: [.bateria], bpm: 70, resultRoles: [.bateria])),
            c("tonalidad", "pad brillante en re menor", Expect(roles: [.pad], key: "Dm", traits: [(.brightness, 1, false)], resultRoles: [.pad])),
            c("tonalidad", "bajo en Dm", Expect(roles: [.bajo], key: "Dm", resultRoles: [.bajo])),
            c("tonalidad", "guitarra en mi mayor", Expect(roles: [.guitarra], key: "E", resultRoles: [.guitarra])),
            c("tonalidad", "voz en fa sostenido menor", Expect(roles: [.voz], key: "F#m", resultRoles: [.voz])),
            c("tonalidad", "teclas en la menor", Expect(roles: [.teclas], key: "Am", resultRoles: [.teclas])),
            c("rasgos", "bajo oscuro a 90", Expect(roles: [.bajo], bpm: 90, traits: [(.brightness, -1, false)], resultRoles: [.bajo])),
            c("rasgos", "batería densa", Expect(roles: [.bateria], traits: [(.density, 1, false)], resultRoles: [.bateria])),
            c("rasgos", "batería suelta y suave", Expect(roles: [.bateria], traits: [(.density, -1, false), (.level, -1, false)], resultRoles: [.bateria])),
            c("rasgos", "guitarra brillante", Expect(roles: [.guitarra], traits: [(.brightness, 1, false)], resultRoles: [.guitarra])),
            c("rasgos", "bajo gordo", Expect(roles: [.bajo], traits: [(.bass, 1, false)], resultRoles: [.bajo])),
            c("rasgos", "voz suave", Expect(roles: [.voz], traits: [(.level, -1, false)], resultRoles: [.voz])),
            c("rasgos", "voz femenina lenta", Expect(roles: [.voz], traits: [(.density, -1, false)], words: ["female"], resultRoles: [.voz])),
            c("rasgos", "un pad muy oscuro", Expect(roles: [.pad], traits: [(.brightness, -1, false)], resultRoles: [.pad])),
            c("referencias", "batería más densa que la que suena", "bateria",
              Expect(roles: [.bateria], traits: [(.density, 1, true)], resultRoles: [.bateria])),
            c("referencias", "un bajo más brillante que este", "base",
              Expect(roles: [.bajo], traits: [(.brightness, 1, true)], resultRoles: [.bajo])),
            c("referencias", "algo parecido a esto", "base", Expect(mode: .similar, resultRoles: [.bajo], similar: true)),
            c("referencias", "otra guitarra como esta", "guitarras", Expect(mode: .similar, roles: [.guitarra], resultRoles: [.guitarra], similar: true)),
            c("referencias", "lo contrario de esto", "base", Expect(mode: .opposite, resultRoles: [.bajo], opposite: true)),
            c("negaciones", "algo sin batería a 120", Expect(excludedRoles: [.bateria], bpm: 120, notResultRoles: [.bateria])),
            c("negaciones", "bajo sin graves", Expect(roles: [.bajo], traits: [(.bass, -1, false)], resultRoles: [.bajo])),
            c("negaciones", "voz que no sea oscura", Expect(roles: [.voz], traits: [(.brightness, 1, false)], resultRoles: [.voz])),
            c("negaciones", "nada de voces, algo melódico", Expect(excludedRoles: [.voz], traits: [(.tonalness, 1, false)], notResultRoles: [.voz])),
            c("complemento", "algo que complemente a estas guitarras", "guitarras",
              Expect(mode: .complement, roles: [], referenceRoles: [.guitarra], notResultRoles: [.guitarra], sessionFit: true)),
            c("complemento", "un bajo que vaya con la batería", "bateria",
              Expect(mode: .complement, roles: [.bajo], referenceRoles: [.bateria], resultRoles: [.bajo], sessionFit: true)),
            c("complemento", "qué le falta a esto", "base", Expect(mode: .complement, sessionFit: true)),
            c("complemento", "algo que acompañe a la voz", "voz",
              Expect(mode: .complement, referenceRoles: [.voz], notResultRoles: [.voz], sessionFit: true)),
            c("nombres", "algo de night-drive", Expect(words: ["night-drive"], group: "night-drive")),
            c("nombres", "guitarra de night", Expect(roles: [.guitarra], words: ["night"], resultRoles: [.guitarra], group: "night")),
        ]
    }

    /// Contextos sacados del propio índice: lo que «suena» y lo que ya está en la sesión.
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
        if let m = e.mode, q.mode != m { pw.append("modo \(q.mode.rawValue) ≠ \(m.rawValue)") }
        if let r = e.roles, Set(q.roles) != Set(r) { pw.append("tipos \(q.roles) ≠ \(r)") }
        if let r = e.referenceRoles, Set(q.referenceRoles) != Set(r) { pw.append("referencia \(q.referenceRoles) ≠ \(r)") }
        if let r = e.excludedRoles, Set(q.excludedRoles) != Set(r) { pw.append("sin \(q.excludedRoles) ≠ \(r)") }
        if let b = e.bpm, abs((q.bpm ?? 0) - b) > 0.5 { pw.append("tempo \(q.bpm.map { "\($0)" } ?? "nada") ≠ \(b)") }
        if let k = e.key, q.key?.short != k { pw.append("tonalidad \(q.key?.short ?? "nada") ≠ \(k)") }
        for (t, d, rel) in e.traits where !q.traits.contains(where: { $0.trait == t && $0.direction == d && $0.relative == rel }) {
            pw.append("rasgo \(t.rawValue) \(d > 0 ? "+" : "-")\(rel ? " relativo" : "") no entendido")
        }
        for w in e.words where !q.words.contains(w) { pw.append("palabra «\(w)» no entendida") }

        // Resultados: cada uno cumple todo lo que aplica.
        var good = 0
        _ = good
        var rw: [String] = []
        let refs = searcher.references(q, ctx)
        var relRefs = refs
        if !q.roles.isEmpty {
            let same = ctx.playing.filter { q.roles.contains($0.role) }
            if !same.isEmpty, q.referenceRoles.isEmpty, !q.referenceFocus { relRefs = same }
        }
        // Distancias de la mitad de su tipo al foco, para «parecido» y «contrario».
        var medianDist: Double?
        if let f = refs.first, e.similar || e.opposite {
            let ds = searcher.items.filter { $0.features.role == f.role && $0.path != f.path }
                .map { Similarity.distance(f, $0.features, audioOnly: true) }.sorted()
            if !ds.isEmpty { medianDist = ds[ds.count / 2] }
        }
        func problems(_ f: SampleFeatures) -> [String] {
            var bad: [String] = []
            if let rr = e.resultRoles, !rr.contains(f.role) { bad.append("tipo \(f.role.rawValue)") }
            if e.notResultRoles.contains(f.role) { bad.append("tipo prohibido \(f.role.rawValue)") }
            if let b = q.bpm, e.bpm != nil {
                if let fb = f.bpm {
                    let cost = q.strictTempo ? abs(log2(fb / b)) / log2(1.15) : Similarity.tempoRelation(b, fb).cost
                    if cost > 1.3 { bad.append("tempo \(Int(fb))") }
                } else { bad.append("sin tempo") }
            }
            if let k = q.key, e.key != nil, f.tonal, let fk = f.musicalKey, !Similarity.keyRelation(k, fk).compatible {
                bad.append("tonalidad \(fk.short)")
            }
            for (t, d, rel) in e.traits {
                if rel, !relRefs.isEmpty, let v = LibrarySearcher.value(f, t) {
                    let vs = relRefs.compactMap { LibrarySearcher.value($0, t) }
                    let ref = vs.reduce(0, +) / Double(max(1, vs.count))
                    if (v - ref) * Double(d) <= 0 { bad.append("\(t.rawValue) no \(d > 0 ? "más" : "menos")") }
                } else if let p = searcher.percentile(f, t), d > 0 ? p < 0.5 : p > 0.5 {
                    bad.append("\(t.rawValue) p\(Int(p * 100))")
                }
            }
            if e.sessionFit {
                if let sb = ctx.bpm, let fb = f.bpm, Similarity.tempoRelation(sb, fb).cost > 1.3 { bad.append("tempo \(Int(fb)) frente a \(Int(sb))") }
                if let sk = ctx.key, f.tonal, let fk = f.musicalKey, !Similarity.keyRelation(sk, fk).compatible { bad.append("tonalidad \(fk.short)") }
            }
            if let m = medianDist, let fo = refs.first {
                let d = Similarity.distance(fo, f, audioOnly: true)
                if e.similar, d > m { bad.append("no tan parecido (\(String(format: "%.2f", d)) > mediana \(String(format: "%.2f", m)))") }
                if e.opposite, d < m { bad.append("no tan contrario (\(String(format: "%.2f", d)) < mediana \(String(format: "%.2f", m)))") }
            }
            if let g = e.group, !f.group.lowercased().contains(g) { bad.append("canción \(f.group)") }
            return bad
        }
        func ok(_ r: SearchResult) -> Bool { problems(r.item.features).isEmpty }
        for r in results {
            let bad = problems(r.item.features)
            if bad.isEmpty { good += 1 } else if rw.count < 3 { rw.append("«\(r.item.features.name)»: " + bad.joined(separator: ", ")) }
        }
        // Cuántos de toda la librería lo cumplen (hasta 8), sin lo que ya está en la sesión.
        var possible = 0
        for it in searcher.items where possible < results.count {
            let f = it.features
            if ctx.exclude.contains(f.path) || f.path == refs.first?.path { continue }
            if q.mode == .similar || q.mode == .opposite, let fo = refs.first, f.role != fo.role { continue }
            if problems(f).isEmpty { possible += 1 }
        }
        // Lo que se podía conseguir: si en toda la librería solo hay 3 que cumplen, se miran los 3 primeros.
        let achievable = min(results.count, possible)
        let goodTop = results.prefix(achievable).filter { ok($0) }.count
        let share = results.isEmpty ? 0 : achievable == 0 ? 1 : Double(goodTop) / Double(achievable)
        return (Outcome(parseOK: pw.isEmpty, parseWhy: pw, resultShare: share, resultWhy: rw, ms: ms), q, results)
    }

    /// `verbose`: imprime cada frase con lo entendido y los 3 primeros.
    public static func run(index: SampleIndex, verbose: Bool = true) -> [CheckResult] {
        var out: [CheckResult] = []
        let entries = index.entries
        out.append(CheckResult("índice con samples", pass: entries.count >= 100, value: Double(entries.count), limit: "≥ 100", ""))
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
                print("\(o.ok ? "✓" : "✗") [\(c.category)] «\(c.phrase)» → \(q.understood.joined(separator: " · ")) — \(Int(o.resultShare * 100)) % bien, \(String(format: "%.1f", o.ms)) ms")
                for w in o.parseWhy { print("      entendido: \(w)") }
                for w in o.resultWhy { print("      fallo: \(w)") }
                for r in results.prefix(3) { print("      \(r.fit)  \(r.item.features.name) — \(r.why)") }
            }
        }
        for cat in order {
            let b = byCat[cat]!
            out.append(CheckResult("búsqueda: \(cat)", pass: Double(b.ok) / Double(b.n) >= 0.75, value: Double(b.ok) / Double(b.n),
                                   limit: "≥ 0,75", "\(b.ok)/\(b.n) frases bien; entendidas \(b.parse)/\(b.n); resultados bien \(Int(b.share / Double(b.n) * 100)) % de media"))
        }
        out.append(CheckResult("búsqueda: todas las frases", pass: Double(okCount) / Double(max(1, total)) >= 0.85,
                               value: Double(okCount) / Double(max(1, total)), limit: "≥ 0,85", "\(okCount)/\(total) frases"))
        out.append(CheckResult("búsqueda: tiempo con el índice real", pass: maxMs < 50, value: maxMs, limit: "< 50 ms",
                               "\(entries.count) samples; preparar \(String(format: "%.1f", prepMs)) ms; la frase más lenta \(String(format: "%.1f", maxMs)) ms"))
        out += scale(entries, target: 20_000, ctxs: ctxs)
        out += parserChecks()
        return out
    }

    /// 20.000 samples (el índice repetido con rutas y medidas algo cambiadas).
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
        return [CheckResult("búsqueda: \(target) samples", pass: mx < 30, value: mx, limit: "< 30 ms en el Mac (100 en el iPad)",
                            "preparar \(String(format: "%.0f", prep)) ms (una vez por librería); frase media \(String(format: "%.1f", mean)) ms, la peor \(String(format: "%.1f", mx)) ms («\(slowest.0)»)")]
    }

    /// El intérprete solo, sin índice: lo que no debe confundir.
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
        return [CheckResult("intérprete: frases trampa", pass: bad.isEmpty, value: Double(10 - bad.count), limit: "10/10",
                            bad.isEmpty ? "todas bien" : "mal: " + bad.joined(separator: " | "))]
    }
}
