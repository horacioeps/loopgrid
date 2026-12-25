import AppKit
import CryptoKit
import Foundation
import LoopGridCore
import LoopGridRemote

/// DOS PLATOS en el Mac, como en el iPad: otro tema en el plato B, sonando a la vez que el A, al
/// tempo y en el compás del A (`DeckPair`, en LoopGridCore). La parrilla y el mezclador de CLIPS
/// son del plato a la vista (`deck`); lo demás (barra de arriba, PADS, SCRATCH, PAISAJES, SELEC,
/// ¿Y ahora?) sigue siendo del A. Abajo, el crossfader A ↔ B, la curva y la tonalidad.
///
/// Los mashups de dos platos se guardan en `~/Music/LoopGrid/Mashups/` con el mismo JSON que el
/// iPad sube al hub (`mashups/`, `"kind": "platos"`): cada plato apunta a su sesión por nombre.
extension AppModel {
    /// `~/Music/LoopGrid/Mashups` (las pruebas lo cambian por una carpeta temporal).
    nonisolated(unsafe) static var mashupsDir: URL =
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Mashups", isDirectory: true)

    /// La sesión del plato a la vista (la de la parrilla y el mezclador de CLIPS).
    var visibleSession: SessionController { deck == 1 ? (deckPair.b ?? session) : session }

    var hasB: Bool { deckPair.b != nil }

    /// Ver el plato A (0) o el B (1). Sin tema en el B, sale la lista para cargar uno.
    func showDeck(_ d: Int) {
        if d == 1 && !hasB {
            KeyboardMap.shared.toggle(.list(.decks), model: self)
            return
        }
        guard deck != d else { return }
        deck = d
        KeyboardMap.shared.panel = nil
        trace("platos", "plato a la vista", ["deck": d == 0 ? "A" : "B"])
    }

    /// Abre la sesión `url` en el plato B (al tempo del A y en la tonalidad elegida) y la enseña.
    @discardableResult
    func loadB(_ url: URL, show: Bool = true) -> Bool {
        guard let file = Self.read(url) else {
            deckMessage = "No se puede abrir «\(url.deletingPathExtension().lastPathComponent)» en el plato B"
            return false
        }
        deckPair.loadB(file)
        deckBURL = url
        deckMessage = nil
        if show { deck = 1 }
        trace("platos", "tema en el plato B", ["path": url.path, "clips": file.slots.count])
        return true
    }

    func removeB() {
        deckPair.removeB()
        deckBURL = nil
        deck = 0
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
        let m = PlatosMashup(name: name, bpm: session.bpm, keyChoice: deckPair.keyChoice, crossfader: deckPair.crossfader,
                             curve: deckPair.curve,
                             a: PlatosMashup.deck(session, ref: ref(urlA), homeKey: deckPair.homeKeyA),
                             b: PlatosMashup.deck(b, ref: ref(urlB), homeKey: deckPair.homeKeyB ?? b.key),
                             created: f.string(from: Date()), device: "Mac")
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
        if let missing = [urlA, urlB].first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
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
        deckMessage = "«\(m.name)»: A «\(m.a.session.name)» · B «\(m.b.session.name)»"
        // Lo que sonaba, en cuanto estén sus clips (primero el B, luego el A, que arranca).
        let all = m.a.playing.map { (session, $0) } + m.b.playing.map { (b, $0) }
        guard !all.isEmpty else { return }
        let t0 = Date()
        let a = session
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
            let ready = all.allSatisfy { s, id in s.slot(id).status == .ready }
            guard ready || Date().timeIntervalSince(t0) > 60 else { return }
            timer.invalidate()
            for id in m.b.playing where b.slot(id).status == .ready { b.launch(id) }
            for id in m.a.playing where a.slot(id).status == .ready { a.launch(id) }
        }
    }
}
