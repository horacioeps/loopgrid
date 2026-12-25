import Foundation
import LoopGridCore

/// `search` y `search-test`: buscar en la librería con frases normales desde la terminal.
enum SearchCLI {
    /// El índice de `--index` (o el de siempre); si está vacío, uno temporal hecho con las
    /// sesiones y las parrillas (solo lectura: el de verdad no se toca).
    static func loadIndex(_ rest: [String]) -> SampleIndex {
        let url = SimilarCLI.indexURL(rest)
        var index = SampleIndex.load(url)
        if index.entries.isEmpty {
            let (sessions, folders) = SimilarCLI.library(rest)
            print("sin índice en \(url.path): midiendo las sesiones y las parrillas (solo lectura)…")
            index = SampleIndex.update(SampleIndex(), sources: SampleIndex.sources(sessionDirs: sessions, folders: folders),
                                       workers: max(2, ProcessInfo.processInfo.activeProcessorCount - 2)).0
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-similares-\(CLI.stamp()).json")
            try? index.save(tmp)
            print("índice temporal: \(tmp.path)")
        }
        return index
    }

    /// `search "frase" [-n 8] [--index F] [--bpm 120] [--tono Am] [--suena RUTA]… [--esto RUTA]`
    static func search(_ rest: [String]) throws -> Int32 {
        var args = rest
        var count = 8
        if let i = args.firstIndex(of: "-n"), i + 1 < args.count {
            count = Int(args[i + 1]) ?? 8
            args.removeSubrange(i...(i + 1))
        }
        let phrase = CLI.positional(args).joined(separator: " ")
        guard !phrase.isEmpty else { throw CLI.usage }
        let index = loadIndex(args)
        let byPath = Dictionary(index.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        func feature(_ p: String) -> SampleFeatures? {
            let path = SimilarCLI.expand(p).path.precomposedStringWithCanonicalMapping
            return byPath[path] ?? index.entries.first { $0.name.lowercased() == p.lowercased() }
        }
        let playing = SimilarCLI.options(args, "--suena").compactMap(feature)
        let focus = CLI.option(args, "--esto").flatMap(feature)
        let ctx = SearchContext(bpm: CLI.option(args, "--bpm").flatMap(Double.init) ?? playing.first?.bpm ?? 120,
                                key: CLI.option(args, "--tono").flatMap(MusicalKey.parse) ?? playing.first(where: \.tonal)?.musicalKey,
                                playing: playing, focus: focus ?? playing.last,
                                exclude: Set(playing.map(\.path)))
        let t0 = Date()
        let searcher = LibrarySearcher(index: index)
        let t1 = Date()
        let (q, results) = searcher.search(phrase, context: ctx, count: count)
        let t2 = Date()
        print("«\(phrase)» → \(q.understood.isEmpty ? "nada concreto" : q.understood.joined(separator: " · "))")
        print(String(format: "%d samples · preparar %.1f ms · buscar %.1f ms", index.entries.count,
                     t1.timeIntervalSince(t0) * 1000, t2.timeIntervalSince(t1) * 1000))
        for (i, r) in results.enumerated() {
            let e = r.item.features
            print(String(format: "%2d. %3d  ", i + 1, r.fit) + "\(e.role.title) · \(e.group) · «\(e.name)» · \(SimilarCLI.fmt(e))")
            print("          " + r.why)
        }
        return results.isEmpty ? 1 : 0
    }

    /// `search-test [--index F] [--quiet]`
    static func test(_ rest: [String]) throws -> Int32 {
        let index = loadIndex(rest)
        let checks = SearchTest.run(index: index, verbose: !rest.contains("--quiet"))
        print("")
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }

    /// `column-map SESION.json PISTA [--index F] [-n 8]`: la red de una columna en texto.
    static func columnMap(_ rest: [String]) throws -> Int32 {
        let pos = CLI.positional(rest)
        guard pos.count >= 2, let t = Int(pos[1]), t >= 1, t <= 8 else { throw CLI.usage }
        var url = SimilarCLI.expand(pos[0])
        if url.pathExtension != "json" {
            url = SampleLibrary.musicDir.appendingPathComponent("Sesiones").appendingPathComponent(pos[0] + ".json")
        }
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        let index = loadIndex(rest)
        let byPath = Dictionary(index.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let name = t - 1 < file.tracks.count ? file.tracks[t - 1].name : "\(t)"
        var column: [ColumnMap.ColumnClip] = []
        for slot in file.slots where slot.track == t - 1 {
            let p = slot.path.precomposedStringWithCanonicalMapping
            guard let f = byPath[p] ?? (try? FeatureExtractor.extract(SampleSource(path: p, track: name))) else { continue }
            column.append(.init(scene: slot.scene, features: f, playing: false))
        }
        let role = SampleRole.from(text: name) ?? column.first?.features.role ?? .otro
        let exclude = Set(file.slots.map { $0.path.precomposedStringWithCanonicalMapping })
        let t0 = Date()
        let graph = ColumnMap.build(title: name, column: column, role: role, items: index.entries.map { LibraryClip(features: $0) },
                                    bpm: file.bpm, key: MusicalKey.parse(file.key), exclude: exclude,
                                    localCount: Int(CLI.option(rest, "-n") ?? "8") ?? 8)
        print(String(format: "«%@» (%@): %d nodos, %d transiciones en %.1f ms", name, role.title, graph.nodes.count,
                     graph.edges.count, Date().timeIntervalSince(t0) * 1000))
        for n in graph.nodes {
            let tag = n.group == .column ? "casilla \((n.scene ?? 0) + 1)" : "candidato \(n.fit ?? 0)"
            print("  [\(tag)] \(n.label) — \(n.detail) · energía \(String(format: "%.1f", n.level))")
        }
        let label = Dictionary(graph.nodes.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        for e in graph.edges.prefix(20) {
            print("  \(e.score)  \(label[e.a] ?? "?") → \(label[e.b] ?? "?")")
            print("        \(e.reason)")
        }
        return graph.nodes.isEmpty ? 1 : 0
    }
}
