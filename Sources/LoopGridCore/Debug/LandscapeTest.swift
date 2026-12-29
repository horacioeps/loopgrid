import Foundation
import LoopGridRemote

/// LANDSCAPES tests (in the selftest): when they are saved, that they aren't duplicated, that launching one
/// leaves exactly those clips playing, that the score is consistent, the measured splice, the disk, the
/// protocol and the reason for the suggestions. With synthetic samples in a temporary folder.
public enum LandscapeTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) -> [CheckResult] {
        var out: [CheckResult] = []
        let dir = outDir.appendingPathComponent("paisajes", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedDir = LandscapeRecorder.directory, savedImpro = ImproMemory.directory
        LandscapeRecorder.directory = dir.appendingPathComponent("guardados", isDirectory: true)
        ImproMemory.directory = dir.appendingPathComponent("impro", isDirectory: true)
        defer {
            LandscapeRecorder.directory = savedDir
            ImproMemory.directory = savedImpro
        }

        // Drums, bass (two) and keys (two) in A minor at 120.
        let am = MusicalKey.parse("Am")!
        let files: [(String, StereoBuffer)] = [
            ("pais Batería 120 bpm 2c", Synth.drums(bpm: 120, bars: 2, sampleRate: sr)),
            ("pais Bajo 1 120 bpm A 2c", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: false, sampleRate: sr)),
            ("pais Bajo 2 120 bpm A 2c", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: true, sampleRate: sr)),
            ("pais Teclas 1 120 bpm Am 4c", Synth.chords(key: am, bpm: 120, bars: 4, sampleRate: sr)),
            ("pais Teclas 2 120 bpm C 4c", Synth.chords(key: MusicalKey.parse("C")!, bpm: 120, bars: 4, sampleRate: sr)),
        ]
        for (name, b) in files { try? AudioIO.writeWAV(b, to: dir.appendingPathComponent(name + ".wav")) }
        func path(_ i: Int) -> String { dir.appendingPathComponent(files[i].0 + ".wav").path }
        let file = SessionController.File(
            bpm: 120, key: "Am", quantum: 4, masterDb: -3,
            tracks: ["Batería", "Bajo", "Teclas"].map { TrackMix(name: $0) } + (3..<8).map { TrackMix(name: "\($0 + 1)") },
            slots: [.init(track: 0, scene: 0, path: path(0), kind: nil, autoPitch: false),
                    .init(track: 1, scene: 0, path: path(1), kind: nil, autoPitch: true),
                    .init(track: 1, scene: 1, path: path(2), kind: nil, autoPitch: true),
                    .init(track: 2, scene: 0, path: path(3), kind: nil, autoPitch: true),
                    .init(track: 2, scene: 1, path: path(4), kind: nil, autoPitch: true)])
        let s = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
        s.restore(file)
        s.auto.learning = false
        let sc = s.scapes
        sc.open("prueba")
        func play(_ beats: Double) { SimilarTest.play(s, beats: beats) }
        func playing() -> [Int?] { s.playingSlot }

        // 1. Saved only if held for 4 bars.
        s.launch(SlotID(track: 0, scene: 0))
        play(1)
        s.launch(SlotID(track: 1, scene: 0))
        play(4 + 0.5) // drums alone for one bar: doesn't count
        let early = sc.scapes.count
        play(15)
        let afterHold = sc.scapes.count
        out.append(CheckResult("landscapes: saved after 4 identical bars, not before", pass: early == 0 && afterHold == 1,
                               value: Double(afterHold), limit: "0 → 1",
                               "with one bar: \(early); with 4: \(afterHold) (\(sc.scapes.first.map { "\($0.trackCount) tracks, \($0.source)" } ?? "-"))"))

        // 2. The keyboard comes in: another landscape and a lived transition.
        s.launch(SlotID(track: 2, scene: 0))
        play(4 + 17)
        let a = sc.scapes.first?.id ?? -1, b = sc.scapes.last?.id ?? -1
        out.append(CheckResult("landscapes: a new one on a change, with the transition you played", pass: sc.scapes.count == 2 && sc.moves.contains { $0.from == a && $0.to == b },
                               "\(sc.scapes.count) landscapes; transitions \(sc.moves.map { "#\($0.from)→#\($0.to)" })"))

        // 3. Going back to the previous one doesn't duplicate: counts once more and notes the return.
        s.stopTrack(2)
        play(4 + 17)
        let back = sc.scapes.first { $0.id == a }
        out.append(CheckResult("landscapes: going back to an existing one doesn't duplicate it", pass: sc.scapes.count == 2 && back?.seen == 2
                               && sc.moves.contains { $0.from == b && $0.to == a } && sc.current == a,
                               "\(sc.scapes.count) landscapes; #\(a) seen \(back?.seen ?? 0) times; transitions \(sc.moves.map { "#\($0.from)→#\($0.to)" })"))

        // 4. Applying a suggestion saves it without waiting the 4 bars.
        s.suggest.refresh()
        let card = s.suggest.cards.first { if case .launch = $0.action { return true }; if case .stop = $0.action { return true }; return false }
        // Counts every time something is saved: a new one or one that comes back.
        func saves() -> Int { sc.scapes.reduce(0) { $0 + $1.seen } }
        let before = saves()
        if let card {
            s.suggest.apply(id: card.id)
            play(4 + 1)
        }
        let now = sc.scapes.first { $0.id == sc.current }
        out.append(CheckResult("landscapes: applying a suggestion saves it as soon as it plays", pass: card != nil && saves() == before + 1
                               && now?.signature == s.playingSlot.enumerated().map { t, e in e.flatMap { s.slot(SlotID(track: t, scene: $0)).path?.precomposedStringWithCanonicalMapping } },
                               "\(card?.title ?? "no suggestion"): \(before) → \(saves()) saved; now #\(now?.id ?? -1) (\(now?.source ?? "-"))"))

        // 5. Launching a landscape leaves exactly its clips playing (and stops the other tracks).
        if let target = sc.scapes.first(where: { $0.id == b }) {
            s.launch(SlotID(track: 1, scene: 1)) // the bass in another cell, so that it has to be changed
            play(5)
            sc.launch(target.id)
            play(5)
            let want = sc.scenes(target).map { $0 >= 0 ? $0 : nil }
            out.append(CheckResult("landscapes: launching one leaves exactly those clips playing", pass: playing() == want && sc.current == target.id && sc.sounding,
                                   "wants \(want.prefix(3).map { $0.map(String.init) ?? "-" }), playing \(playing().prefix(3).map { $0.map(String.init) ?? "-" })"))
            // And it launches everything on the same bar: what changes starts at once.
            s.stopTrack(0)
            play(5)
            sc.launch(target.id)
            play(5)
            out.append(CheckResult("landscapes: launching one restarts what was stopped", pass: playing() == want, "\(playing().prefix(3))"))
        }

        // 6. AUTO stars: they are recorded on the landscape that is playing.
        s.auto.seed = 1
        s.auto.start()
        play(2)
        s.auto.rate(5)
        let rated = sc.scapes.first { $0.id == sc.current }
        s.auto.stop()
        out.append(CheckResult("landscapes: AUTO's stars go to the landscape that is playing", pass: rated?.stars == 5,
                               "#\(rated?.id ?? -1): \(rated?.stars ?? 0)★"))
        s.stopAll()
        play(1)

        // 7. The score: consistent with each part.
        let f = { (p: String) in s.suggest.features(p) }
        func scape(_ id: Int, _ clips: [Int?], key: String = "Am") -> Landscape {
            let parts: [Landscape.Part?] = (0..<SessionController.tracks).map { t in
                guard t < clips.count, let i = clips[t] else { return nil }
                return .init(path: path(i).precomposedStringWithCanonicalMapping, name: files[i].0, density: f(path(i))?.density ?? 1)
            }
            return Landscape(id: id, parts: parts, bpm: 120, key: key, fx: 0, stars: 0, favorite: false, first: Date(), seen: 1, source: "prueba")
        }
        func score(_ x: Landscape, _ y: Landscape, lived: Int = 0) -> LandscapeScore.Result {
            LandscapeScore.score(x, y, lived: lived, splice: nil, features: f)
        }
        let base = scape(1, [0, 1])
        let same = score(base, scape(2, [0, 1, 3])), far = score(base, scape(3, [0, 1, 3], key: "D#m"))
        let fifth = score(base, scape(4, [0, 1, 3], key: "Em"))
        out.append(CheckResult("score: same key > neighboring > distant", pass: same.score > fifth.score && fifth.score > far.score,
                               "Am→Am \(same.score), Am→Em \(fifth.score), Am→D#m \(far.score)"))
        let one = score(scape(5, [0, 1, nil, nil]), scape(6, [0, 1, 3, nil]))
        let many = score(scape(7, [0, 1, nil, nil, nil, nil, nil, nil]), scape(8, [nil, 2, 4, 0, 3, 1, 2, 0]))
        out.append(CheckResult("score: changing one track > changing almost all of them", pass: one.score > many.score,
                               "1 track \(one.score), 7 tracks \(many.score)"))
        let flat = score(scape(9, [0, 1, 3]), scape(10, [0, 2, 3])), step = score(scape(11, [0, 1]), scape(12, [0, 1, 3]))
        let jump = score(scape(13, [0]), scape(14, [0, 2, 4, 3, 1, 2]))
        out.append(CheckResult("score: going up one or two energy levels > staying flat or jumping",
                               pass: (step.parts[1]) > (flat.parts[1]) && step.parts[1] > jump.parts[1],
                               "energy: one step \(step.parts[1]), flat \(flat.parts[1]), jump \(jump.parts[1])"))
        let similar = score(scape(15, [0, 1]), scape(16, [0, 2])), other = score(scape(17, [0, 1]), scape(18, [0, 0]))
        out.append(CheckResult("score: similar timbre (bass for bass) > different (bass for drums)",
                               pass: similar.parts[3] > other.parts[3], "timbre: \(similar.parts[3]) vs. \(other.parts[3])"))
        var starred = scape(20, [0, 1, 3]); starred.favorite = true
        let lived = score(base, starred, lived: 3)
        out.append(CheckResult("score: played and starred > not played", pass: lived.score > same.score && lived.parts[4] > same.parts[4],
                               "played 3 times and ★: \(lived.score); not played: \(same.score)"))
        let reason = RemoteLandscapes.Link(a: 1, b: 2, score: same.score, lived: 0, parts: same.parts, facts: same.facts).reason
        out.append(CheckResult("score: the reason in one sentence", pass: reason.contains("key") && reason.contains("energy") && reason.contains("track"),
                               reason))

        // 8. Measured splice: bringing in the bass raises the volume; removing it lowers it.
        func voices(_ ids: [SlotID]) -> [LandscapeScore.Voice] { ids.compactMap { s.clipBuffer($0).map { .init(clip: $0, gain: 1) } } }
        let drums = voices([SlotID(track: 0, scene: 0)]), full = voices([SlotID(track: 0, scene: 0), SlotID(track: 1, scene: 0), SlotID(track: 2, scene: 0)])
        // A 55 Hz sub (4 s = 8 beats at 120) under the keys: more low end.
        let sub = ClipBuffer(Synth.tone(midi: 33, seconds: 4, sampleRate: sr), isLoop: true, beats: 8, renderedBpm: 120, label: "sub")
        let keys = voices([SlotID(track: 2, scene: 0)])
        let up = LandscapeScore.measureSplice(a: drums, b: full, bpm: 120, sampleRate: sr)
        let withBass = LandscapeScore.measureSplice(a: keys, b: keys + [LandscapeScore.Voice(clip: sub, gain: 0.5)], bpm: 120, sampleRate: sr)
        let down = LandscapeScore.measureSplice(a: full, b: drums, bpm: 120, sampleRate: sr)
        let flatSplice = LandscapeScore.measureSplice(a: full, b: full, bpm: 120, sampleRate: sr)
        out.append(CheckResult("splice: bringing in bass and keys goes up, removing them goes down, the same doesn't jump, a sub raises the lows",
                               pass: (up?.db ?? 0) > 1 && (down?.db ?? 0) < -1 && abs(flatSplice?.db ?? 9) < 1.5 && (withBass?.bass ?? 0) > 0.3,
                               String(format: "bass and keys come in %+.1f dB; they leave %+.1f dB; same %+.1f dB; with a sub: lows %+.0f%%",
                                      up?.db ?? .nan, down?.db ?? .nan, flatSplice?.db ?? .nan, (withBass?.bass ?? .nan) * 100)))
        let t0 = Date()
        let links = sc.currentLinks()
        let ms = Date().timeIntervalSince(t0) * 1000
        let measured = links.filter { $0.part(.splice) != nil }.count
        out.append(CheckResult("splice: measured on the transitions", pass: measured >= 1 && measured == links.count,
                               value: Double(measured), "\(measured)/\(links.count) transitions with a measured splice, \(String(format: "%.1f", ms)) ms"))

        // 9. Disk: they are saved and come back.
        func digest() -> String {
            sc.scapes.map { "\($0.id) \($0.signature) \($0.stars) \($0.favorite) \($0.seen)" }.joined(separator: ";")
                + sc.moves.map { "\($0.from)>\($0.to)x\($0.count)" }.joined(separator: ",")
        }
        let saved = digest()
        sc.open("otra")
        let emptied = sc.scapes.isEmpty
        LandscapeRecorder.waitWrites()
        sc.open("prueba")
        out.append(CheckResult("landscapes: saved per session and read back", pass: emptied && digest() == saved && !sc.scapes.isEmpty,
                               "\(sc.scapes.count) landscapes and \(sc.moves.count) transitions in \(LandscapeRecorder.directory.lastPathComponent)/prueba.json"))

        // 10. Over the protocol: compact, star, forget and launch.
        var state = RemoteAdapter.state(s, title: "prueba", dirty: false, sessions: [])
        let bytes = (try? JSONEncoder().encode(state.landscapes)).map(\.count) ?? 0
        let per = state.landscapes.map { Double(bytes) / Double(max(1, $0.scapes.count + $0.links.count)) } ?? 0
        out.append(CheckResult("protocol: landscapes travel in the state, compact", pass: state.landscapes?.scapes.count == sc.scapes.count && per < 140,
                               value: per, limit: "< 140 B per landscape or transition",
                               "\(bytes) B for \(state.landscapes?.scapes.count ?? 0) landscapes and \(state.landscapes?.links.count ?? 0) transitions"))
        if let id = sc.scapes.first?.id {
            RemoteAdapter.apply(RemoteLandscapes.star(id), to: s)
            state = RemoteAdapter.state(s, title: "prueba", dirty: false, sessions: [])
            let on = state.landscapes?.scape(id)?.isFavorite == true
            RemoteAdapter.apply(RemoteLandscapes.launch(id), to: s)
            play(5)
            let want = sc.scenes(sc.scapes.first!).map { $0 >= 0 ? $0 : nil }
            out.append(CheckResult("protocol: star by hand and launch from the iPad", pass: on && playing() == want,
                                   "★ \(on); playing \(playing().prefix(3))"))
            let n = sc.scapes.count
            RemoteAdapter.apply(RemoteLandscapes.forget(sc.scapes.last!.id), to: s)
            out.append(CheckResult("protocol: forget a landscape", pass: sc.scapes.count == n - 1, "\(n) → \(sc.scapes.count)"))
        }

        // 11. The reason for the suggestions: two parts, in plain words.
        s.suggest.refresh()
        let cards = s.suggest.remote.cards
        out.append(CheckResult("suggestions: each card explains why (what is missing or too much, and energy, density, key…)",
                               pass: !cards.isEmpty && cards.allSatisfy { !$0.reason.isEmpty && ($0.detail?.count ?? 0) >= 1 }
                                   && cards.contains { $0.detail?.contains { $0.hasPrefix("Energy") || $0.hasPrefix("More") || $0.hasPrefix("Less") || $0.hasPrefix("From “") } ?? false },
                               cards.map { "\($0.title): \($0.reason) [\($0.detail?.joined(separator: " · ") ?? "")]" }.joined(separator: " | ")))
        s.stopAll()
        play(1)
        sc.persist = false
        out += prepared(dir: dir, sampleRate: sr)
        // JOURNEY and the net layout.
        out += TravelTest.run(outDir: outDir, sampleRate: sr)
        return out
    }

    /// Ready-made LANDSCAPES: with and without measured parts, on a song opened for the first time.
    static func prepared(dir: URL, sampleRate sr: Double) -> [CheckResult] {
        var out: [CheckResult] = []
        let d = dir.appendingPathComponent("cancion", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let am = MusicalKey.parse("Am")!, sections = ["estrofa", "estribillo", "final"]
        var slots: [SessionController.File.SlotEntry] = [], parts: [String: String] = [:]
        for sc in 0..<3 {
            for (t, b) in [Synth.drums(bpm: 120, bars: 1, sampleRate: sr), SimilarTest.bassLine(key: am, bpm: 120, bars: 1, busy: sc == 1, sampleRate: sr),
                           Synth.chords(key: am, bpm: 120, bars: 2, sampleRate: sr), Synth.chords(key: am, bpm: 120, bars: 1, sampleRate: sr)].enumerated() {
                let u = d.appendingPathComponent("cancion \(["Batería", "Bajo", "Teclas", "Instrumental"][t]) \(sc + 1) 120 bpm Am.wav")
                try? AudioIO.writeWAV(b, to: u)
                parts[u.lastPathComponent] = sections[sc]
                slots.append(.init(track: t, scene: sc, path: u.path, kind: nil, autoPitch: false))
            }
        }
        let file = SessionController.File(bpm: 120, key: "Am", quantum: 4, masterDb: -3,
                                          tracks: ["Batería", "Bajo", "Teclas", "Instrumental"].map { TrackMix(name: $0) } + (4..<8).map { TrackMix(name: "\($0 + 1)") }, slots: slots)
        func open(_ name: String, prepares: Bool = true, fresh: Bool = false) -> SessionController {
            let s = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
            s.auto.learning = false
            s.scapes.prepares = prepares
            s.scapes.open(name, fresh: fresh)
            s.restore(file)
            for _ in 0..<30 { s.pump() }
            return s
        }
        let structure = SongStructure(song: "cancion", duration: 60, sections: sections.enumerated().map { .init(name: $1, start: Double($0) * 20, end: Double($0 + 1) * 20) }, clips: parts)
        try? JSONEncoder().encode(structure).write(to: d.appendingPathComponent(SongStructure.fileName))
        SongStructure.forget()

        let s = open("con partes"), sc = s.scapes
        let titles = sc.scapes.compactMap(\.title)
        let inOrder = ["Verse", "Chorus", "Ending"].compactMap { titles.firstIndex(of: $0) }
        out.append(CheckResult("prepared: on opening, without touching anything, one per part and in order", pass: inOrder.count == 3 && inOrder == inOrder.sorted() && !s.transportPlaying,
                               titles.joined(separator: ", ")))
        let right = sc.scapes.filter { x in ["Verse", "Chorus", "Ending"].contains(x.title ?? "") }
            .allSatisfy { x in x.parts.compactMap { $0 }.allSatisfy { EnglishNames.part(SongStructure.section(path: $0.path) ?? "") == x.title!.lowercased() } }
        let double = sc.scapes.contains { $0.parts[3] != nil }
        let whole = sc.scapes.allSatisfy { !sc.scenes($0).contains(-2) && $0.trackCount >= 2 }
        out.append(CheckResult("prepared: each part with its clips; the full mix doesn't play on top of its tracks", pass: right && !double && whole, ""))
        let links = sc.currentLinks(), linked = Set(links.flatMap { [$0.a, $0.b] })
        out.append(CheckResult("prepared: all with some step, with a score and none marked as played", pass: linked == Set(sc.scapes.map(\.id)) && !sc.moves.isEmpty && links.allSatisfy { $0.lived == 0 && $0.score > 0 },
                               "\(sc.moves.count) prepared out of \(links.count)"))
        let id = sc.scapes.last!.id
        sc.launch(id)
        SimilarTest.play(s, beats: 5)
        out.append(CheckResult("prepared: one launches with a click", pass: s.playingSlot == sc.scenes(sc.scapes.last!).map { $0 >= 0 ? $0 : nil }, ""))
        let n = sc.scapes.count
        for x in sc.scapes { sc.forget(x.id) }
        sc.flush(); LandscapeRecorder.waitWrites()
        out.append(CheckResult("prepared: if all are deleted, they don't come back", pass: n >= 4 && open("con partes").scapes.scapes.isEmpty, "\(n) deleted"))
        LandscapeRecorder.waitWrites()
        let one = open("con uno", prepares: false)
        one.launch(SlotID(track: 0, scene: 0)); SimilarTest.play(one, beats: 5); one.scapes.captureNow()
        let mine = one.scapes.scapes
        one.scapes.flush(); LandscapeRecorder.waitWrites()
        let more = open("con uno").scapes.scapes
        out.append(CheckResult("prepared: with one of your own, they are added after it and yours stays", pass: mine.count == 1 && more.count > 4 && more.first?.keySignature == mine.first?.keySignature && more.first?.seen == 1, "\(mine.count) → \(more.count)"))
        out.append(CheckResult("prepared: neither in a new session nor with the option off", pass: open("nueva", fresh: true).scapes.scapes.isEmpty && open("apagada", prepares: false).scapes.scapes.isEmpty, ""))
        try? FileManager.default.removeItem(at: d.appendingPathComponent(SongStructure.fileName))
        SongStructure.forget()
        let k = open("sin partes").scapes
        out.append(CheckResult("prepared: without measured parts, by type and chained", pass: k.scapes.count >= 2 && k.moves.count >= k.scapes.count - 1, k.scapes.compactMap(\.title).joined(separator: ", ")))
        return out
    }
}
