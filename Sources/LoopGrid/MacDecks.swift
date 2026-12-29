import AppKit
import CryptoKit
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote

/// THE DECKS on the Mac (A, B and, since v49, C and D: `DeckNet.swift`), as on the iPad: another song on deck B, playing along with A, at
/// A's tempo and bar (`DeckPair`, in LoopGridCore). The chosen deck (`deck`) rules on all
/// pages: grid, mixer, SELECT, PADS, SCRATCH, LANDSCAPES, Generate and What next? The tempo, the
/// grid and the transport belong to both. In the deck bar, the A ↔ B crossfader, curve and key.
///
/// Two-deck mashups are saved in `~/Music/LoopGrid/Mashups/` with the same JSON the
/// iPad uploads to the hub (`mashups/`, `"kind": "platos"`): each deck points to its session by name.
extension AppModel {
    /// `~/Music/LoopGrid/Mashups` (tests swap it for a temporary folder).
    nonisolated(unsafe) static var mashupsDir: URL =
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Mashups", isDirectory: true)

    /// The session of the chosen deck.
    var visibleSession: SessionController { deckPair.session(deck) ?? session }

    var hasB: Bool { deckPair.b != nil }

    /// There is something to mix: B, or C or D in the net (auto crossfader).
    var canMix: Bool { hasB || deckPair.netOn }

    /// View a deck: A (0), B, C or D (3). If empty, the list comes up to load a song on it.
    func showDeck(_ d: Int) {
        if deckPair.session(d) == nil {
            openDeckList(d)
            return
        }
        guard deck != d else { return }
        selectDeck(d)
        KeyboardMap.shared.panel = nil
        trace("platos", "deck in view", ["deck": DeckPair.letters[d]])
    }

    /// Changes deck leaving the previous one tidied: nothing held or playing halfway.
    func selectDeck(_ d: Int) {
        leaveDeck()
        setDeck(d)
        wirePads()
    }

    /// What the screen had half done on the chosen deck (or if its song is about to change).
    func leaveDeck() {
        let s = visibleSession
        // SELECT: its cells belong to this song.
        group(selection.clear())
        player.releaseAll()
        scratchPad.reset()
        s.scratch.disarm()
        if s.scapes.travel.fader != nil { RemoteAdapter.apply(RemoteTravel.release, to: s) }
        scapesUI.focus = nil
        scapesUI.marked = nil
        scapesUI.selected = nil
        scapesUI.trail = []
        scapesUI.showTravel = false
        generateUI.marked = nil
        LGKeys.shared.stepCursor = nil
    }

    /// A command for the chosen deck. TOGETHER takes to the iPad only A's, the one it shares.
    func applyVisible(_ c: RemoteCommand) {
        RemoteAdapter.apply(c, to: visibleSession)
        if visibleSession === session { mirror.forward(c) }
    }

    /// Which song is shown on the pages (so each view starts from zero on changing).
    var deckIdentity: String { DeckPair.letters[deck] + " " + (deckURL(deck)?.path ?? "") }

    func deckURL(_ d: Int) -> URL? { d == 0 ? currentURL : d == 1 ? deckBURL : extraURLs[d - 2] }
    func deckTitle(_ d: Int) -> String? {
        d == 0 ? deckATitle : deckPair.session(d) == nil ? nil : deckURL(d)?.deletingPathExtension().lastPathComponent
    }

    func openDeckList(_ d: Int) {
        loadTarget = d
        KeyboardMap.shared.toggle(.list(.decks), model: self)
    }

    /// Loads a session on whichever deck applies.
    func loadDeck(_ d: Int, _ url: URL) {
        if d == 1 { loadB(url) } else if d > 1 { loadExtra(d, url) }
    }

    /// A song on deck C (2) or D (3). The first comes in in the background with only its rhythm; the
    /// deck being played stays in view.
    @discardableResult
    func loadExtra(_ d: Int, _ url: URL, role: DeckPair.Extra.Role? = nil, show: Bool = false) -> Bool {
        guard let file = Self.read(url) else {
            deckMessage = "Can't open “\(url.deletingPathExtension().lastPathComponent)” on deck \(DeckPair.letters[d])"
            return false
        }
        if deck == d { leaveDeck() }
        let fresh = deckPair.extra(d) == nil
        let s = deckPair.loadExtra(d, file, role: role)
        extraURLs[d - 2] = url
        deckMessage = nil
        let title = url.deletingPathExtension().lastPathComponent
        s.scapes.persist = false
        s.scapes.prepares = persist
        s.scapes.open(title)
        s.scapes.persist = persist && keepsScapes(d, title)
        if s.suggest.library == nil { s.suggest.library = session.suggest.library }
        s.auto.title = { [weak self] in self?.deckTitle(d) ?? "Deck \(DeckPair.letters[d])" }
        // In the background the rhythm is needed: the rest, silent until asked.
        if deckPair.extra(d)?.role == .background, fresh || role != nil, !deckPair.setRhythmOnly(d, true) {
            deckMessage = "“\(title)” has no drum track: it plays in full"
        }
        if show { selectDeck(d) }
        return true
    }

    func removeDeck(_ d: Int) {
        guard d > 0 else { return }
        if d == 1 { removeB(); return }
        guard let s = deckPair.extra(d)?.session else { return }
        let bpm = s.drums.sessionBpm
        if deck == d { selectDeck(0) }
        s.scapes.flush()
        deckPair.removeExtra(d)
        if let bpm { session.setBpm(bpm) }
        extraURLs[d - 2] = nil
        deckMessage = nil
    }

    /// A song's landscapes are saved by a single deck: the first that has it.
    private func keepsScapes(_ d: Int, _ title: String) -> Bool { !(0..<d).contains { deckTitle($0) == title } }

    func nextRhythm(_ d: Int) {
        if !deckPair.nextRhythm(d) { deckMessage = "There are no rhythm loops ready on deck \(DeckPair.letters[d])" }
    }

    /// Landscapes go by song name: with the same one on both decks, only A saves them.
    func claimScapes(_ nameA: String) {
        for d in 2..<4 {
            guard let s = deckPair.extra(d)?.session, let mine = deckTitle(d) else { continue }
            if s.scapes.persist, mine == nameA {
                s.scapes.flush()
                LandscapeRecorder.waitWrites()
                s.scapes.persist = false
            }
        }
        guard let b = deckPair.b else { return }
        let mine = b.scapes.name != nameA, was = b.scapes.persist
        if was, !mine {
            b.scapes.flush()
            LandscapeRecorder.waitWrites()
        }
        b.scapes.persist = persist && mine
        if persist, mine, !was {
            // A had this same song and is leaving it: B reads what A saved.
            session.scapes.flush()
            LandscapeRecorder.waitWrites()
            b.scapes.persist = false
            b.scapes.open(b.scapes.name)
            b.scapes.persist = true
        }
    }

    /// Opens the session `url` on deck B (at A's tempo and in the chosen key) and shows it.
    @discardableResult
    func loadB(_ url: URL, show: Bool = true) -> Bool {
        guard let file = Self.read(url) else {
            deckMessage = "Can't open “\(url.deletingPathExtension().lastPathComponent)” on deck B"
            return false
        }
        // What is left half done on B, if it was being viewed (it is another song).
        if deck == 1 { leaveDeck() }
        let b = deckPair.loadB(file)
        deckBURL = url
        deckBSaved = file
        isDirtyB = false
        b.onChange = { [weak self] in self?.checkDirtyB() }
        deckMessage = nil
        // Its own landscapes, those of its session, and the same similarity library as A.
        let title = url.deletingPathExtension().lastPathComponent
        if title == deckATitle {
            session.scapes.flush()
            LandscapeRecorder.waitWrites()
        }
        b.scapes.prepares = persist
        b.scapes.open(title)
        b.scapes.persist = persist && title != deckATitle
        if b.suggest.library == nil { b.suggest.library = session.suggest.library }
        b.auto.title = { [weak self] in self?.deckBTitle ?? "Deck B" }
        if show { selectDeck(1) }
        trace("platos", "song on deck B", ["path": url.path, "clips": file.slots.count])
        return true
    }

    func removeB() {
        // A PADS lesson on B had changed the tempo of both: it is restored.
        let bpm = deckPair.b?.drums.sessionBpm
        if deck == 1 { selectDeck(0) }
        deckPair.b?.scapes.flush()
        deckPair.removeB()
        if let bpm { session.setBpm(bpm) }
        deckBURL = nil
        deckBSaved = nil
        isDirtyB = false
        deckMessage = nil
    }

    // MARK: Deck B's own session

    /// Deck B as a session: it plays at A's tempo and maybe in another key, but it is saved with its own.
    func snapshotB() -> SessionController.File? {
        guard var file = deckPair.b?.snapshot() else { return nil }
        if let saved = deckBSaved { (file.bpm, file.key) = (saved.bpm, deckPair.homeKeyB?.short ?? saved.key) }
        return file
    }

    /// Keys are compared as keys: «Am» and «A minor» in a file are the same one.
    private static func comparable(_ file: SessionController.File) -> SessionController.File {
        var f = file.comparable()
        f.key = MusicalKey.parse(f.key)?.short ?? f.key
        return f
    }

    func checkDirtyB() {
        guard let saved = deckBSaved, let now = snapshotB() else { return }
        let dirty = Self.comparable(now) != Self.comparable(saved)
        if dirty != isDirtyB { isDirtyB = dirty }
    }

    /// Saves deck B in its own session. With the same song on A, into the next _vN: A's is not touched.
    @discardableResult
    func saveB(to target: URL? = nil) -> Bool {
        guard let b = deckPair.b, let file = snapshotB(), let data = Self.encode(file), var url = target ?? deckBURL else { return false }
        if url == currentURL {
            let folder = url.deletingLastPathComponent(), name = url.deletingPathExtension().lastPathComponent
            var n = 2
            repeat {
                url = folder.appendingPathComponent("\(name)_v\(n).json")
                n += 1
            } while FileManager.default.fileExists(atPath: url.path)
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            deckMessage = "Could not save deck B: \(error.localizedDescription)"
            trace("error", "could not save deck B", ["path": url.path, "error": "\(error)"])
            return false
        }
        let renamed = url != deckBURL, title = url.deletingPathExtension().lastPathComponent
        deckBURL = url
        deckBSaved = file
        isDirtyB = false
        if renamed {
            // Same landscapes under the new name; from now on they are its own, no longer A's.
            b.scapes.rename(title)
            b.scapes.persist = persist && keepsScapes(1, title)
        }
        refreshSessions()
        deckMessage = "Deck B saved: \(title)"
        trace("app", "deck B saved", ["path": url.path])
        return true
    }

    @discardableResult
    func saveBAs() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = Self.sessionsDir
        panel.nameFieldStringValue = deckBURL?.lastPathComponent ?? "Deck B.json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return saveB(to: url)
    }

    /// ⌘S: the session of the deck in view, if it is B; otherwise, A's.
    @discardableResult
    func saveVisible() -> Bool { deck == 1 ? saveB() : save() }
    @discardableResult
    func saveVisibleAs() -> Bool { deck == 1 ? saveBAs() : saveAs() }

    var deckBTitle: String? { deckBURL?.deletingPathExtension().lastPathComponent }
    var deckATitle: String { currentURL?.deletingPathExtension().lastPathComponent ?? "Untitled" }

    // MARK: Mashups

    var savedMashups: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.mashupsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Where a session is “on the hub” and with what hash (that of the file here).
    private func ref(_ url: URL) -> PlatosMashup.SessionRef {
        let name = url.deletingPathExtension().lastPathComponent
        let data = (try? Data(contentsOf: url)) ?? Data()
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return .init(hub: "sesiones/\(name).json", sha256: sha, name: name)
    }

    /// Saves the combination of both decks in Mashups/ (“A + B.json”, or _vN if it exists).
    @discardableResult
    func saveMashup() -> URL? {
        guard let b = deckPair.b, let urlA = currentURL, let urlB = deckBURL else {
            deckMessage = "To save a mashup, each deck needs a saved song"
            return nil
        }
        let f = ISO8601DateFormatter()
        let name = "\(deckATitle) + \(deckBTitle ?? "B")"
        var m = PlatosMashup(name: name, bpm: session.bpm, keyChoice: deckPair.keyChoice, crossfader: deckPair.crossfader,
                             curve: deckPair.curve,
                             a: PlatosMashup.deck(session, ref: ref(urlA), homeKey: deckPair.homeKeyA),
                             b: PlatosMashup.deck(b, ref: ref(urlB), homeKey: deckPair.homeKeyB ?? b.key),
                             created: f.string(from: Date()), device: "Mac")
        let more = (2..<4).compactMap { d -> PlatosMashup.ExtraDeck? in
            guard let e = deckPair.extra(d), let url = extraURLs[d - 2] else { return nil }
            return .init(index: d, deck: PlatosMashup.deck(e.session, ref: ref(url), homeKey: e.homeKey), role: e.role,
                         levelDb: e.levelDb, assist: e.assist)
        }
        if !more.isEmpty { (m.extras, m.net) = (more, deckPair.net) }
        try? FileManager.default.createDirectory(at: Self.mashupsDir, withIntermediateDirectories: true)
        var file = name, n = 1
        while FileManager.default.fileExists(atPath: Self.mashupsDir.appendingPathComponent(file + ".json").path) {
            n += 1
            file = "\(name)_v\(n)"
        }
        let url = Self.mashupsDir.appendingPathComponent(file + ".json")
        do {
            try m.encoded().write(to: url, options: .atomic)
            // A mashup points to each deck's session: clips edited and not saved are not in it.
            let edited = [isDirty ? "A" : nil, isDirtyB ? "B" : nil].compactMap { $0 }.joined(separator: " and ")
            deckMessage = "Saved: Mashups/\(url.lastPathComponent)" + (edited.isEmpty ? "" : ". To keep the edited clips, also save deck \(edited)")
            trace("platos", "mashup saved", ["path": url.path])
            return url
        } catch {
            deckMessage = "Could not save the mashup: \(error.localizedDescription)"
            return nil
        }
    }

    /// Opens a two-deck mashup: A's song (like opening a session), B's, their mix,
    /// tempo, key and crossfader; and relaunches what was playing when its clips are ready.
    func openMashup(_ url: URL) {
        guard let data = try? Data(contentsOf: url), PlatosMashup.isPlatos(data),
              let m = try? JSONDecoder().decode(PlatosMashup.self, from: data) else {
            deckMessage = "“\(url.lastPathComponent)” is not a two-deck mashup"
            return
        }
        let urlA = Self.sessionsDir.appendingPathComponent(m.a.session.name + ".json")
        let urlB = Self.sessionsDir.appendingPathComponent(m.b.session.name + ".json")
        let more = (m.extras ?? []).map { Self.sessionsDir.appendingPathComponent($0.deck.session.name + ".json") }
        if let missing = ([urlA, urlB] + more).first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            deckMessage = "The session “\(missing.deletingPathExtension().lastPathComponent)” is missing from Sesiones/"
            return
        }
        openMashup(m, a: urlA, b: urlB)
    }

    private func openMashup(_ m: PlatosMashup, a urlA: URL, b urlB: URL) {
        trace("platos", "open mashup", ["name": m.name])
        deckPair.stopBoth()
        if currentURL != urlA {
            open(urlA)
            guard currentURL == urlA else { return } // cancelled (unsaved changes)
        }
        PlatosMashup.apply(m.a, to: session)
        session.setBpm(m.bpm)
        deckPair.setCurve(m.curve)
        deckPair.setCrossfader(m.crossfader)
        guard loadB(urlB, show: false), let b = deckPair.b else { return }
        PlatosMashup.apply(m.b, to: b)
        deckPair.setKeyChoice(m.keyChoice)
        var others: [(SessionController, SlotID)] = []
        for d in 2..<4 {
            guard let x = m.extras?.first(where: { $0.index == d }) else { removeDeck(d); continue }
            guard loadExtra(d, Self.sessionsDir.appendingPathComponent(x.deck.session.name + ".json"), role: x.role),
                  let s = deckPair.extra(d)?.session else { continue }
            // Saved mutes override “rhythm only”.
            deckPair.setRhythmOnly(d, false)
            PlatosMashup.apply(x.deck, to: s)
            deckPair.setLevel(d, db: x.levelDb)
            deckPair.setAssist(d, x.assist)
            others += x.deck.playing.map { (s, $0) }
        }
        if let net = m.net, net.count == 4 { deckPair.setNet(net) }
        deckMessage = "“\(m.name)”: A “\(m.a.session.name)” · B “\(m.b.session.name)”"
        // What was playing, as soon as its clips are there (first B, then A, which starts).
        let all = m.a.playing.map { (session, $0) } + m.b.playing.map { (b, $0) } + others
        guard !all.isEmpty else { return }
        let t0 = Date()
        let a = session
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            let ready = all.allSatisfy { s, id in s.slot(id).status == .ready }
            guard ready || Date().timeIntervalSince(t0) > 60 else { return }
            timer.invalidate()
            for (s, id) in others where s.slot(id).status == .ready { s.launch(id) }
            for id in m.b.playing where b.slot(id).status == .ready { b.launch(id) }
            for id in m.a.playing where a.slot(id).status == .ready { a.launch(id) }
        }
    }
}
