import Foundation
import LoopGridCore
import LoopGridRemote

/// Two decks in Standalone mode, what the interface sees: the two songs, the crossfader, the
/// key and the load of B (`LocalEngine.decksInfo`).
struct DecksInfo: Equatable {
    var titleA = ""
    /// nil: deck B is empty.
    var titleB: String?
    /// Song being opened on B and what happens meanwhile (downloading, error…).
    var loadingB: String?
    var message: String?
    /// 0 = A, 1 = B.
    var visible = 0
    var crossfader = 0.5
    var curve = DeckPair.Curve.power
    var keyChoice = DeckPair.KeyChoice.a
    /// Key of each song in its session and the one playing.
    var homeKeyA = ""
    var homeKeyB: String?
    var keyA = ""
    var keyB: String?
    var bpm = 120.0
    /// The crossfader that moves by itself (`AutoFader`).
    var autoOn = false
    var autoMode = AutoFader.Mode.listen
    var autoBars = 4
    var autoWhy = ""

    var hasB: Bool { titleB != nil }
}

/// Two-deck mashups in the hub: `mashups/<nombre>.json` with `"kind": "platos"`. Always on
/// the server (no copy counts if it is only on the iPad), never overwriting: if the name exists,
/// the next _vN.
enum PlatosHub {
    static let folder = "mashups"

    struct Listed: Identifiable, Equatable {
        var rel: String
        var name: String
        var mashup: PlatosMashup
        var id: String { rel }
    }

    /// Where the session `name` (open on the iPad) is in the hub and with what hash.
    static func ref(forSession name: String) -> PlatosMashup.SessionRef? {
        let idx = HubLocal.load()
        // Made on the iPad and already uploaded.
        if let rel = idx.uploadedAs[name], let sha = idx.made[name], !sha.isEmpty {
            return .init(hub: rel, sha256: sha, name: name)
        }
        // Downloaded from the hub: the hash is that of the file exactly as it is there.
        if idx.made[name] == nil, let sha = idx.sessions[name],
           let rel = idx.files.keys.sorted().first(where: { HubWorker.isSession($0) && HubWorker.sessionName($0) == name }) {
            return .init(hub: rel, sha256: sha, name: name)
        }
        return nil
    }

    static func clean(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return (s.isEmpty ? "Mashup" : s).precomposedStringWithCanonicalMapping
    }

    /// Uploads the mashup with a free name (the requested one or its next _vN). Returns final name.
    static func put(_ m: PlatosMashup, api: HubAPI) async throws -> String {
        let manifest = try await api.manifest()
        var taken = Set(manifest.keys.filter { $0.hasPrefix(folder + "/") && $0.hasSuffix(".json") }
            .map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
        var name = clean(m.name)
        if taken.contains(name) { name = HubLocal.nextVersion(of: name, taken: taken) }
        for _ in 0..<50 {
            var mm = m
            mm.name = name
            let data = mm.encoded()
            let rel = "\(folder)/\(name).json".precomposedStringWithCanonicalMapping
            let code = try await api.put(rel, data: data)
            if code == 200 || code == 201 {
                cache(rel, data)
                trace("platos", "mashup uploaded to the hub", ["path": rel, "bytes": data.count])
                return name
            }
            // Another device has just used that name: the next one.
            taken.insert(name)
            name = HubLocal.nextVersion(of: name, taken: taken)
        }
        throw HubError("there is no free name for “\(m.name)”")
    }

    /// Exact copy in Hub/mashups/, to open it without downloading it again.
    static func cache(_ rel: String, _ data: Data) {
        let url = HubLocal.hubDir.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The deck mashups in the hub (column ones are skipped), from newest to oldest.
    static func list(api: HubAPI) async throws -> [Listed] {
        let manifest = try await api.manifest()
        var out: [Listed] = []
        for (rel, f) in manifest where rel.hasPrefix(folder + "/") && rel.hasSuffix(".json") && rel.split(separator: "/").count == 2 {
            let local = HubLocal.hubDir.appendingPathComponent(rel)
            var data = try? Data(contentsOf: local)
            if data == nil || HubLocal.sha256(data!) != f.sha256 {
                data = try await api.data(rel)
                if let d = data { cache(rel, d) }
            }
            guard let d = data, PlatosMashup.isPlatos(d), let m = try? JSONDecoder().decode(PlatosMashup.self, from: d) else { continue }
            out.append(.init(rel: rel, name: URL(fileURLWithPath: rel).deletingPathExtension().lastPathComponent, mashup: m))
        }
        return out.sorted { ($0.mashup.created ?? "", $0.name) > ($1.mashup.created ?? "", $1.name) }
    }
}

extension LocalEngine {
    var decksInfo: DecksInfo {
        var d = DecksInfo()
        d.titleA = decks[0].title
        d.titleB = pair.b != nil && !decks[1].title.isEmpty ? decks[1].title : nil
        d.loadingB = loadingB
        d.message = deckMessage
        d.visible = visible
        d.crossfader = pair.crossfader
        d.curve = pair.curve
        d.keyChoice = pair.keyChoice
        d.homeKeyA = pair.homeKeyA.short
        d.homeKeyB = pair.homeKeyB?.short
        d.keyA = deckA.key.short
        d.keyB = pair.b?.key.short
        d.bpm = deckA.bpm
        (d.autoOn, d.autoMode, d.autoBars, d.autoWhy) = (pair.auto.on, pair.auto.mode, pair.auto.bars, pair.auto.why)
        return d
    }

    /// Opens `name` on deck B, while A keeps playing.
    func loadB(_ name: String, then: ((Bool) -> Void)? = nil) {
        trace("ui", "song in deck B", ["name": name])
        if dirty(1) { save(1) }
        open(name, deck: 1, then: then)
    }

    func removeB() {
        if dirty(1) { save(1) }
        pair.removeB()
        decks[1] = Deck()
        loadingB = nil
        deckMessage = nil
        setVisible(0)
        scheduleState(1)
        scheduleDecks()
    }

    func setCrossfader(_ x: Double) { pair.setCrossfader(x) }
    func setCurve(_ c: DeckPair.Curve) { pair.setCurve(c) }
    func setKeyChoice(_ c: DeckPair.KeyChoice) { pair.setKeyChoice(c) }

    /// Have the deck's cells changed since it was opened? (the mix goes in the mashup; the
    /// cells don't: if they changed, the session is saved first with _vN).
    private func slotsChanged(_ d: Int) -> Bool {
        guard let saved = decks[d].savedFile, let now = fullSnapshot(d) else { return false }
        // With “always sort by density”, the order within each column is set by LoopGrid
        // on opening (and it will be the same next time): only what is in each track counts.
        func content(_ f: SessionController.File) -> [String] {
            f.normalized().slots.map { e in
                "\(e.track)|\(f.autoSort == true ? "" : "\(e.scene)")|\(e.path)|\(e.kind?.rawValue ?? "")|\(e.autoPitch ?? true)"
            }.sorted()
        }
        return content(now) != content(saved)
    }

    /// Saves the combination of the two decks to the hub. Returns the name it ended up with.
    @MainActor
    func savePlatos(name: String? = nil) async throws -> String {
        guard let b = pair.b, !decks[0].title.isEmpty, !decks[1].title.isEmpty else {
            throw HubError("two songs are needed: one in each deck")
        }
        guard let api = HubConfig.api() else { throw HubError("the hub token is missing") }
        for d in 0...1 where slotsChanged(d) { save(d) }
        var refA = PlatosHub.ref(forSession: decks[0].title), refB = PlatosHub.ref(forSession: decks[1].title)
        if refA == nil || refB == nil {
            // Sessions made on the iPad not yet uploaded: one pass uploads them.
            let r = await HubSync.shared.sync()
            for d in 0...1 { if let n = r.renamed[decks[d].title] { decks[d].title = n } }
            refA = PlatosHub.ref(forSession: decks[0].title)
            refB = PlatosHub.ref(forSession: decks[1].title)
            if let e = r.error, refA == nil || refB == nil { throw HubError("could not upload the session: \(e)") }
        }
        guard let refA, let refB else {
            throw HubError("“\(PlatosHub.ref(forSession: decks[0].title) == nil ? decks[0].title : decks[1].title)” is not on the hub")
        }
        let f = ISO8601DateFormatter()
        let m = PlatosMashup(name: name ?? "\(decks[0].title) + \(decks[1].title)", bpm: deckA.bpm, keyChoice: pair.keyChoice,
                             crossfader: pair.crossfader, curve: pair.curve,
                             a: PlatosMashup.deck(deckA, ref: refA, homeKey: pair.homeKeyA),
                             b: PlatosMashup.deck(b, ref: refB, homeKey: pair.homeKeyB ?? b.key),
                             created: f.string(from: Date()), device: Device.name)
        let final = try await PlatosHub.put(m, api: api)
        scheduleDecks()
        return final
    }

    /// Opens a deck mashup: A and B with their songs (samples download on the fly, as when
    /// opening a session), their mix, the tempo, the key and the crossfader; and relaunches what
    /// was playing as soon as its clips are ready, both decks on the same bar.
    @MainActor
    func openPlatos(_ m: PlatosMashup) async throws {
        trace("platos", "open mashup", ["name": m.name, "a": m.a.session.hub, "b": m.b.session.hub])
        let names = [m.a.session.name, m.b.session.name]
        if !names.allSatisfy(LocalStore.sessionNames.contains) {
            // Hub sessions this iPad doesn't have in its list yet: one pass brings them.
            _ = await HubSync.shared.sync()
        }
        if let missing = names.first(where: { !LocalStore.sessionNames.contains($0) }) {
            throw HubError("the session “\(missing)” is neither on the hub nor on the \(Device.name)")
        }
        for r in [m.a.session, m.b.session] {
            if let now = PlatosHub.ref(forSession: r.name), now.sha256 != r.sha256 {
                trace("warn", "the mashup’s session has changed since it was saved", ["session": r.hub])
            }
        }
        pair.stopBoth()
        pair.setKeyChoice(m.keyChoice)
        pair.setCurve(m.curve)
        pair.setCrossfader(m.crossfader)
        let okA = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            open(m.a.session.name, deck: 0) { c.resume(returning: $0) }
        }
        guard okA else { throw HubError("could not open “\(m.a.session.name)” in deck A") }
        PlatosMashup.apply(m.a, to: deckA)
        deckA.setBpm(m.bpm)
        if dirty(1) { save(1) }
        let okB = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            open(m.b.session.name, deck: 1) { c.resume(returning: $0) }
        }
        guard okB, let b = pair.b else { throw HubError("could not open “\(m.b.session.name)” in deck B") }
        PlatosMashup.apply(m.b, to: b)
        pair.setKeyChoice(m.keyChoice)
        scheduleState(0)
        scheduleState(1)
        scheduleDecks()
        relaunch(m, a: deckA, b: b)
    }

    /// Launches what was playing once its clips are there (waiting at most 90 s for downloads):
    /// first B's (queued for time 0) and then A's, which starts the transport.
    private func relaunch(_ m: PlatosMashup, a: SessionController, b: SessionController) {
        let all = m.a.playing.map { (a, $0) } + m.b.playing.map { (b, $0) }
        guard !all.isEmpty else { return }
        let t0 = Date()
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            let ready = all.allSatisfy { s, id in s.slot(id).status == .ready && !s.slot(id).provisional }
            guard ready || Date().timeIntervalSince(t0) > 90 else { return }
            timer.invalidate()
            for id in m.b.playing where b.slot(id).status == .ready { b.launch(id) }
            for id in m.a.playing where a.slot(id).status == .ready { a.launch(id) }
            trace("platos", "mashup playing", ["a": m.a.playing.count, "b": m.b.playing.count, "waitMs": Int(Date().timeIntervalSince(t0) * 1000)])
        }
    }
}
