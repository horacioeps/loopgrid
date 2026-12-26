import AppKit
import CryptoKit
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote

/// LOS PLATOS en el Mac (A, B y, desde la v49, C y D: `DeckNet.swift`), como en el iPad: otro tema en el plato B, sonando a la vez que el A, al
/// tempo y en el compás del A (`DeckPair`, en LoopGridCore). El plato elegido (`deck`) manda en todas
/// las páginas: parrilla, mezclador, SELEC, PADS, SCRATCH, PAISAJES, Generar y ¿Y ahora? El tempo, la
/// rejilla y el transporte son de los dos. En la barra de platos, el crossfader A ↔ B, la curva y la tonalidad.
///
/// Los mashups de dos platos se guardan en `~/Music/LoopGrid/Mashups/` con el mismo JSON que el
/// iPad sube al hub (`mashups/`, `"kind": "platos"`): cada plato apunta a su sesión por nombre.
extension AppModel {
    /// `~/Music/LoopGrid/Mashups` (las pruebas lo cambian por una carpeta temporal).
    nonisolated(unsafe) static var mashupsDir: URL =
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Mashups", isDirectory: true)

    /// La sesión del plato elegido.
    var visibleSession: SessionController { deckPair.session(deck) ?? session }

    var hasB: Bool { deckPair.b != nil }

    /// Hay algo que mezclar: B, o C o D en la red (el crossfader solo).
    var canMix: Bool { hasB || deckPair.netOn }

    /// Ver un plato: A (0), B, C o D (3). Si está vacío, sale la lista para cargarle un tema.
    func showDeck(_ d: Int) {
        if deckPair.session(d) == nil {
            openDeckList(d)
            return
        }
        guard deck != d else { return }
        selectDeck(d)
        KeyboardMap.shared.panel = nil
        trace("platos", "plato a la vista", ["deck": DeckPair.letters[d]])
    }

    /// Cambia de plato dejando el de antes recogido: nada agarrado ni sonando a medias.
    func selectDeck(_ d: Int) {
        leaveDeck()
        setDeck(d)
        wirePads()
    }

    /// Lo que la pantalla tenía a medias en el plato elegido (o si va a cambiar su canción).
    func leaveDeck() {
        let s = visibleSession
        // SELEC: sus casillas son de esta canción.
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

    /// Una orden para el plato elegido. JUNTOS lleva al iPad solo las del A, que es el que comparte.
    func applyVisible(_ c: RemoteCommand) {
        RemoteAdapter.apply(c, to: visibleSession)
        if visibleSession === session { mirror.forward(c) }
    }

    /// Qué canción se ve en las páginas (para que cada vista empiece de cero al cambiar).
    var deckIdentity: String { DeckPair.letters[deck] + " " + (deckURL(deck)?.path ?? "") }

    func deckURL(_ d: Int) -> URL? { d == 0 ? currentURL : d == 1 ? deckBURL : extraURLs[d - 2] }
    func deckTitle(_ d: Int) -> String? {
        d == 0 ? deckATitle : deckPair.session(d) == nil ? nil : deckURL(d)?.deletingPathExtension().lastPathComponent
    }

    func openDeckList(_ d: Int) {
        loadTarget = d
        KeyboardMap.shared.toggle(.list(.decks), model: self)
    }

    /// Carga una sesión en el plato que toque.
    func loadDeck(_ d: Int, _ url: URL) {
        if d == 1 { loadB(url) } else if d > 1 { loadExtra(d, url) }
    }

    /// Un tema en el plato C (2) o D (3). El primero entra de fondo y solo con su ritmo; se queda a la
    /// vista el plato que se estaba tocando.
    @discardableResult
    func loadExtra(_ d: Int, _ url: URL, role: DeckPair.Extra.Role? = nil, show: Bool = false) -> Bool {
        guard let file = Self.read(url) else {
            deckMessage = "No se puede abrir «\(url.deletingPathExtension().lastPathComponent)» en el plato \(DeckPair.letters[d])"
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
        s.auto.title = { [weak self] in self?.deckTitle(d) ?? "Plato \(DeckPair.letters[d])" }
        // De fondo hace falta el ritmo: lo demás, callado hasta que se pida.
        if deckPair.extra(d)?.role == .background, fresh || role != nil, !deckPair.setRhythmOnly(d, true) {
            deckMessage = "«\(title)» no tiene ninguna pista de batería: suena entera"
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

    /// Los paisajes de una canción los guarda un solo plato: el primero que la tenga.
    private func keepsScapes(_ d: Int, _ title: String) -> Bool { !(0..<d).contains { deckTitle($0) == title } }

    func nextRhythm(_ d: Int) {
        if !deckPair.nextRhythm(d) { deckMessage = "En el plato \(DeckPair.letters[d]) no hay loops de ritmo listos" }
    }

    /// Los paisajes van por nombre de canción: con la misma en los dos platos, solo los guarda el A.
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
            // El A tenía esta misma canción y ya la deja: el B lee lo que el A guardó.
            session.scapes.flush()
            LandscapeRecorder.waitWrites()
            b.scapes.persist = false
            b.scapes.open(b.scapes.name)
            b.scapes.persist = true
        }
    }

    /// Abre la sesión `url` en el plato B (al tempo del A y en la tonalidad elegida) y la enseña.
    @discardableResult
    func loadB(_ url: URL, show: Bool = true) -> Bool {
        guard let file = Self.read(url) else {
            deckMessage = "No se puede abrir «\(url.deletingPathExtension().lastPathComponent)» en el plato B"
            return false
        }
        // Lo que quede a medias en el B, si se estaba viendo (es otra canción).
        if deck == 1 { leaveDeck() }
        let b = deckPair.loadB(file)
        deckBURL = url
        deckMessage = nil
        // Sus propios paisajes, los de su sesión, y la misma librería de parecidos que el A.
        let title = url.deletingPathExtension().lastPathComponent
        if title == deckATitle {
            session.scapes.flush()
            LandscapeRecorder.waitWrites()
        }
        b.scapes.prepares = persist
        b.scapes.open(title)
        b.scapes.persist = persist && title != deckATitle
        if b.suggest.library == nil { b.suggest.library = session.suggest.library }
        b.auto.title = { [weak self] in self?.deckBTitle ?? "Plato B" }
        if show { selectDeck(1) }
        trace("platos", "tema en el plato B", ["path": url.path, "clips": file.slots.count])
        return true
    }

    func removeB() {
        // Una lección de PADS en el B había cambiado el tempo de los dos: se devuelve.
        let bpm = deckPair.b?.drums.sessionBpm
        if deck == 1 { selectDeck(0) }
        deckPair.b?.scapes.flush()
        deckPair.removeB()
        if let bpm { session.setBpm(bpm) }
        deckBURL = nil
        deckMessage = nil
    }

    var deckBTitle: String? { deckBURL?.deletingPathExtension().lastPathComponent }
    var deckATitle: String { currentURL?.deletingPathExtension().lastPathComponent ?? "Sin título" }

    // MARK: Mashups

    var savedMashups: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.mashupsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Dónde está una sesión «en el hub» y con qué huella (la del fichero de aquí).
    private func ref(_ url: URL) -> PlatosMashup.SessionRef {
        let name = url.deletingPathExtension().lastPathComponent
        let data = (try? Data(contentsOf: url)) ?? Data()
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return .init(hub: "sesiones/\(name).json", sha256: sha, name: name)
    }

    /// Guarda la combinación de los dos platos en Mashups/ («A + B.json», o _vN si ya existe).
    @discardableResult
    func saveMashup() -> URL? {
        guard let b = deckPair.b, let urlA = currentURL, let urlB = deckBURL else {
            deckMessage = "Para guardar un mashup hace falta un tema guardado en cada plato"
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
            deckMessage = "Guardado: Mashups/\(url.lastPathComponent)"
            trace("platos", "mashup guardado", ["path": url.path])
            return url
        } catch {
            deckMessage = "No se pudo guardar el mashup: \(error.localizedDescription)"
            return nil
        }
    }

    /// Abre un mashup de dos platos: el tema del A (como abrir una sesión), el del B, su mezcla,
    /// tempo, tonalidad y crossfader; y relanza lo que sonaba cuando sus clips estén listos.
    func openMashup(_ url: URL) {
        guard let data = try? Data(contentsOf: url), PlatosMashup.isPlatos(data),
              let m = try? JSONDecoder().decode(PlatosMashup.self, from: data) else {
            deckMessage = "«\(url.lastPathComponent)» no es un mashup de dos platos"
            return
        }
        let urlA = Self.sessionsDir.appendingPathComponent(m.a.session.name + ".json")
        let urlB = Self.sessionsDir.appendingPathComponent(m.b.session.name + ".json")
        let more = (m.extras ?? []).map { Self.sessionsDir.appendingPathComponent($0.deck.session.name + ".json") }
        if let missing = ([urlA, urlB] + more).first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
            deckMessage = "Falta la sesión «\(missing.deletingPathExtension().lastPathComponent)» en Sesiones/"
            return
        }
        openMashup(m, a: urlA, b: urlB)
    }

    private func openMashup(_ m: PlatosMashup, a urlA: URL, b urlB: URL) {
        trace("platos", "abrir mashup", ["name": m.name])
        deckPair.stopBoth()
        if currentURL != urlA {
            open(urlA)
            guard currentURL == urlA else { return } // cancelado (cambios sin guardar)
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
            // Los mutes guardados mandan sobre «solo ritmo».
            deckPair.setRhythmOnly(d, false)
            PlatosMashup.apply(x.deck, to: s)
            deckPair.setLevel(d, db: x.levelDb)
            deckPair.setAssist(d, x.assist)
            others += x.deck.playing.map { (s, $0) }
        }
        if let net = m.net, net.count == 4 { deckPair.setNet(net) }
        deckMessage = "«\(m.name)»: A «\(m.a.session.name)» · B «\(m.b.session.name)»"
        // Lo que sonaba, en cuanto estén sus clips (primero el B, luego el A, que arranca).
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
