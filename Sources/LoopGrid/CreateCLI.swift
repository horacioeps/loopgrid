import Foundation
import LoopGridCore

/// `arrange SESSION.json [--out X.wav]`: the session's saved arrangement, to an audio file.
/// `song-map [SONG]`: which songs sound alike. `combos SONG [SONG]`: the best combinations.
/// `song-info SONG`: its sheet. `open-music "trip hop" [--nc yes] [--get N] [--process yes]`: music that may be reused.
enum CreateCLI {
    static func map() -> SongMap { SongMap.build(SampleIndex.load(SampleIndex.defaultURL).entries) }

    static func run(_ command: String, _ rest: [String]) throws -> Int32 {
        let names = CLI.positional(rest)
        switch command {
        case "arrange":
            guard let path = names.first else { print("usage: arrange SESSION.json [--out X.wav]"); return 2 }
            let url = URL(fileURLWithPath: path), name = url.deletingPathExtension().lastPathComponent
            let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
            guard let a = Arranger.read(name) else { print("no arrangement for “\(name)”"); return 1 }
            let out = URL(fileURLWithPath: CLI.option(rest, "--out") ?? "\(name) arrangement.wav")
            let audio = try ArrangementRender.audio(file: file, blocks: a.blocks)
            try AudioIO.writeWAV(audio, to: out)
            print("\(a.blocks.count) blocks, \(a.bars) bars, \(Int(audio.duration)) s → \(out.path)")
        case "song-map":
            let t0 = Date(), m = map()
            print("\(m.songs.count) songs, \(m.entries.count) clips, \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            let list = names.isEmpty ? m.songs : names.compactMap { m.song(named: $0) }
            for s in list { print("\(s.name): " + s.near.prefix(5).map { "\(m.songs[$0.song].name) \($0.score)" }.joined(separator: " · ")) }
            if let s = list.first, !names.isEmpty {
                for c in m.clips(s).prefix(12) {
                    print("  \(c.name)")
                    for n in m.nearest(to: c, count: 2) { print("     \(n.score)  \(n.song) · \(n.entry.name) · \(n.reasons.prefix(3).joined(separator: ", "))") }
                }
            }
        case "open-music":
            guard let words = names.first else { print("usage: open-music \"trip hop\" [--nc yes] [--get N] [--process yes]"); return 2 }
            nonisolated(unsafe) var result: Result<([OpenMusic.Track], URL?), Error>?
            let pick = CLI.option(rest, "--get").flatMap(Int.init), nc = CLI.option(rest, "--nc") == "yes"
            Task.detached {
                do {
                    let list = try await OpenMusic.search(words, upTo: nc ? .nonCommercial : .shareAlike)
                    var file: URL?
                    if let pick, list.indices.contains(pick - 1) { file = try await OpenMusic.download(list[pick - 1]) }
                    let r = (list, file)
                    await MainActor.run { result = .success(r) }
                } catch { await MainActor.run { result = .failure(error) } }
            }
            while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let (list, file) = try result!.get()
            for (i, t) in list.enumerated() { print("\(i + 1). \(t.title) · \(t.artist) · \(t.bpm.map { "\(Int($0)) BPM · " } ?? "")\(t.license.text)\n     \(t.page)") }
            if let pick, let file {
                print("→ \(file.path)")
                if CLI.option(rest, "--process") == "yes" {
                    let songs = SongProcessor()
                    var ok: Bool?
                    songs.process(file, label: SongProcessor.label(list[pick - 1].title), origin: list[pick - 1].origin) { ok = $0 }
                    while ok == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
                    print(songs.message)
                    return ok! ? 0 : 1
                }
            }
        case "combos":
            let m = map()
            guard let a = names.first.flatMap(m.song(named:)) else { print("usage: combos SONG [SONG]"); return 2 }
            let b = names.dropFirst().first.flatMap(m.song(named:)), t0 = Date()
            let list = Combos.find(m.clips(a), b.map(m.clips) ?? [])
            print("\(a.name) × \(b?.name ?? "itself"): \(list.count) in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            for c in list { print("\(c.score)  \(c.pieces.map { $0.clip.name }.joined(separator: " + "))\n      \(c.why.joined(separator: " · "))") }
        default:
            let dir = SampleLibrary.musicDir.appendingPathComponent("Canciones")
            let all = SongSheet.all(in: dir)
            guard let n = names.first else { print("\(all.count) songs with a sheet"); return 0 }
            for s in all where SongMap.fold(s.label) == SongMap.fold(n) {
                print("\(s.label) \(s.version) · \(s.song) · \(s.date.map { "\($0)" } ?? "?") · \(s.engine) · \(s.bpm ?? 0) BPM · \(s.key ?? "?")")
                for c in s.columns { print("  \(c.name) (\(c.source)): " + c.clips.map { "\($0.start.map { String(format: "%.0fs", $0) } ?? "-") \($0.section ?? "") \($0.made ?? "")" }.joined(separator: " | ")) }
                for o in s.origin { print("  \(o.0): \(o.1)") }
            }
        }
        return 0
    }
}
