import Foundation
import LoopGridCore
import LoopGridRemote

/// Dos platos en el modo Autónomo, lo que ve la interfaz: los dos temas, el crossfader, la
/// tonalidad y la carga del B (`LocalEngine.decksInfo`).
struct DecksInfo: Equatable {
    var titleA = ""
    /// nil: el plato B está vacío.
    var titleB: String?
    /// Tema que se está abriendo en el B y lo que pasa mientras (bajando, error…).
    var loadingB: String?
    var message: String?
    /// 0 = A, 1 = B.
    var visible = 0
    var crossfader = 0.5
    var curve = DeckPair.Curve.power
    var keyChoice = DeckPair.KeyChoice.a
    /// Tonalidad de cada tema en su sesión y la que suena.
    var homeKeyA = ""
    var homeKeyB: String?
    var keyA = ""
    var keyB: String?
    var bpm = 120.0

    var hasB: Bool { titleB != nil }
}

/// Mashups de dos platos en el hub: `mashups/<nombre>.json` con `"kind": "platos"`. Siempre en
/// el servidor (no hay copia que valga solo en el iPad), sin pisar nunca: si el nombre ya existe,
/// la siguiente _vN.
enum PlatosHub {
    static let folder = "mashups"

    struct Listed: Identifiable, Equatable {
        var rel: String
        var name: String
        var mashup: PlatosMashup
        var id: String { rel }
    }

    /// Dónde está en el hub la sesión `name` (abierta en el iPad) y con qué huella.
    static func ref(forSession name: String) -> PlatosMashup.SessionRef? {
        let idx = HubLocal.load()
        // Hecha en el iPad y ya subida.
        if let rel = idx.uploadedAs[name], let sha = idx.made[name], !sha.isEmpty {
            return .init(hub: rel, sha256: sha, name: name)
        }
        // Bajada del hub: la huella es la del fichero tal cual está allí.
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

    /// Sube el mashup con un nombre libre (el pedido o su siguiente _vN). Devuelve el nombre final.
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
                trace("platos", "mashup subido al hub", ["path": rel, "bytes": data.count])
                return name
            }
            // Otro aparato acaba de usar ese nombre: el siguiente.
            taken.insert(name)
            name = HubLocal.nextVersion(of: name, taken: taken)
        }
        throw HubError("no hay nombre libre para «\(m.name)»")
    }

    /// Copia tal cual en Hub/mashups/, para abrirlo sin volver a bajarlo.
    static func cache(_ rel: String, _ data: Data) {
        let url = HubLocal.hubDir.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Los mashups de platos del hub (los de columnas se saltan), del más nuevo al más viejo.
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
        return d
    }

    /// Abre `name` en el plato B, a la vez que suena el A.
    func loadB(_ name: String, then: ((Bool) -> Void)? = nil) {
        trace("ui", "tema en el plato B", ["name": name])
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

    /// ¿Cambiaron las casillas del plato desde que se abrió? (la mezcla va en el mashup; las
    /// casillas no: si cambiaron, antes se guarda la sesión con _vN).
    private func slotsChanged(_ d: Int) -> Bool {
        guard let saved = decks[d].savedFile, let now = fullSnapshot(d) else { return false }
        // Con «ordenar siempre por densidad», el orden dentro de cada columna lo pone LoopGrid
        // al abrir (y saldrá igual la próxima vez): solo cuenta qué hay en cada pista.
        func content(_ f: SessionController.File) -> [String] {
            f.normalized().slots.map { e in
                "\(e.track)|\(f.autoSort == true ? "" : "\(e.scene)")|\(e.path)|\(e.kind?.rawValue ?? "")|\(e.autoPitch ?? true)"
            }.sorted()
        }
        return content(now) != content(saved)
    }

    /// Guarda la combinación de los dos platos en el hub. Devuelve el nombre con que quedó.
    @MainActor
    func savePlatos(name: String? = nil) async throws -> String {
        guard let b = pair.b, !decks[0].title.isEmpty, !decks[1].title.isEmpty else {
            throw HubError("hacen falta dos temas: uno en cada plato")
        }
        guard let api = HubConfig.api() else { throw HubError("falta el token del hub") }
        for d in 0...1 where slotsChanged(d) { save(d) }
        var refA = PlatosHub.ref(forSession: decks[0].title), refB = PlatosHub.ref(forSession: decks[1].title)
        if refA == nil || refB == nil {
            // Sesiones hechas en el iPad que aún no han subido: una pasada las sube.
            let r = await HubSync.shared.sync()
            for d in 0...1 { if let n = r.renamed[decks[d].title] { decks[d].title = n } }
            refA = PlatosHub.ref(forSession: decks[0].title)
            refB = PlatosHub.ref(forSession: decks[1].title)
            if let e = r.error, refA == nil || refB == nil { throw HubError("no se pudo subir la sesión: \(e)") }
        }
        guard let refA, let refB else {
            throw HubError("«\(PlatosHub.ref(forSession: decks[0].title) == nil ? decks[0].title : decks[1].title)» no está en el hub")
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

    /// Abre un mashup de platos: el A y el B con sus temas (los samples bajan al vuelo, como al
    /// abrir una sesión), su mezcla, el tempo, la tonalidad y el crossfader; y vuelve a lanzar lo
    /// que sonaba en cuanto sus clips están listos, los dos platos en el mismo compás.
    @MainActor
    func openPlatos(_ m: PlatosMashup) async throws {
        trace("platos", "abrir mashup", ["name": m.name, "a": m.a.session.hub, "b": m.b.session.hub])
        let names = [m.a.session.name, m.b.session.name]
        if !names.allSatisfy(LocalStore.sessionNames.contains) {
            // Sesiones del hub que este iPad aún no tiene en su lista: una pasada las trae.
            _ = await HubSync.shared.sync()
        }
        if let missing = names.first(where: { !LocalStore.sessionNames.contains($0) }) {
            throw HubError("la sesión «\(missing)» no está ni en el hub ni en el \(Device.name)")
        }
        for r in [m.a.session, m.b.session] {
            if let now = PlatosHub.ref(forSession: r.name), now.sha256 != r.sha256 {
                trace("warn", "la sesión del mashup ha cambiado desde que se guardó", ["session": r.hub])
            }
        }
        pair.stopBoth()
        pair.setKeyChoice(m.keyChoice)
        pair.setCurve(m.curve)
        pair.setCrossfader(m.crossfader)
        let okA = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            open(m.a.session.name, deck: 0) { c.resume(returning: $0) }
        }
        guard okA else { throw HubError("no se pudo abrir «\(m.a.session.name)» en el plato A") }
        PlatosMashup.apply(m.a, to: deckA)
        deckA.setBpm(m.bpm)
        if dirty(1) { save(1) }
        let okB = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            open(m.b.session.name, deck: 1) { c.resume(returning: $0) }
        }
        guard okB, let b = pair.b else { throw HubError("no se pudo abrir «\(m.b.session.name)» en el plato B") }
        PlatosMashup.apply(m.b, to: b)
        pair.setKeyChoice(m.keyChoice)
        scheduleState(0)
        scheduleState(1)
        scheduleDecks()
        relaunch(m, a: deckA, b: b)
    }

    /// Lanza lo que sonaba cuando estén sus clips (como mucho 90 s esperando a que bajen):
    /// primero los del B (en cola para el tiempo 0) y luego los del A, que arranca el transporte.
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
            trace("platos", "mashup sonando", ["a": m.a.playing.count, "b": m.b.playing.count, "waitMs": Int(Date().timeIntervalSince(t0) * 1000)])
        }
    }
}
