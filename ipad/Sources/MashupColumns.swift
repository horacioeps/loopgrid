import Foundation
import LoopGridCore

/// Temas, sesiones y mashups (modo Autónomo) y el mashup «corto»: mezclar columnas de dos temas
/// en una sola parrilla, como `mashup/grid_mashup.py`. Las vistas están en `StartViews.swift`.
///
/// Dónde vive cada cosa en el hub:
/// - TEMAS: `sesiones/<canción> (vN).json`, las parrillas de canción que hace `song_grid.py`.
/// - SESIONES: lo guardado a mano: `ipad/sesiones/…` (_vN) y lo de `sesiones/` que no es tema.
/// - MASHUPS: `mashups/<nombre>.json`. Llevan una ficha `"mashup": {"kind": …}`:
///   - `"kind": "columnas"`: una sesión normal de 8 columnas (cada una entera de uno de los dos
///     temas), con `"a"` y `"b"` (nombre, ruta en el hub y huella de cada tema) y `"cols"`.
///   - Otros tipos (p. ej. `"platos"`, dos sesiones a la vez): su código dice cómo se abren con
///     `MashupKinds.register("platos", label: "DOS PLATOS") { info, model in … }`. Sin eso, la
///     lista los enseña pero no los abre.
///
/// El hub no pisa nunca: un mashup con nombre ya usado sale como `<nombre>_v2`, `_v3`…; guardar
/// cambios en un mashup lo sube otra vez a `mashups/` con la siguiente _vN.

// MARK: - Tipos de mashup

enum MashupKinds {
    typealias Opener = (SessionInfo, PadModel) -> Void
    private(set) static var openers: [String: Opener] = ["platos": PadModel.openPlatos(info:model:)]
    private(set) static var labels: [String: String] = ["columnas": "COLUMNAS", "platos": "DOS PLATOS"]

    /// Para otros tipos de mashup: cómo se abre y qué etiqueta lleva en la lista.
    static func register(_ kind: String, label: String, open: @escaping Opener) {
        openers[kind] = open
        labels[kind] = label
    }

    static func label(_ kind: String?) -> String { labels[kind ?? "columnas"] ?? (kind ?? "MASHUP").uppercased() }

    /// «columnas» (y lo que no lleva ficha) se abre como una sesión más.
    static func canOpen(_ info: SessionInfo) -> Bool {
        info.isSessionFile || info.mashupKind.map { openers[$0] != nil } == true
    }
}

// MARK: - Catálogo: qué es cada sesión

enum SessionKind: String, CaseIterable, Identifiable {
    case tema, sesion, mashup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .tema: return "TEMAS"
        case .sesion: return "SESIONES"
        case .mashup: return "MASHUPS"
        }
    }
}

struct SessionInfo: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let kind: SessionKind
    /// Tema: la canción sin « (vN)»; lo demás, el nombre.
    let song: String
    /// (vN) del tema y _vM de encima: para ordenar versiones.
    let version: [Int]
    let date: Date
    let bpm: Double?
    let key: String?
    let tracks: [String]
    /// «columnas», «platos»… (solo mashups).
    let mashupKind: String?
    /// Ruta en el hub, si viene de allí o ya subió.
    let hubRel: String?
    /// "hub", el aparato o "Mac".
    let origin: String
    /// Hay `Sesiones/<nombre>.json`: se abre como sesión normal.
    let isSessionFile: Bool
}

enum SessionCatalog {
    /// Columnas de `song_grid.py`: si una sesión « (vN)» las trae, es un tema.
    private static let songColumns: Set<String> = ["batería", "bajo", "guitarra", "teclas", "resto", "voz", "voz frases", "instrumental"]

    private static var cache: (names: [String], at: Date, list: [SessionInfo])?
    private static var peeks: [String: (Date, Peek)] = [:]

    private struct Peek: Decodable {
        struct T: Decodable { var name: String }
        struct M: Decodable { var kind: String? }
        var bpm: Double?
        var key: String?
        var tracks: [T]?
        var mashup: M?
    }

    /// «la-ultima (v1)_v2» → («la-ultima», [1, 2]); sin « (vN)», nil.
    static func songVersion(_ name: String) -> (String, [Int])? {
        guard let r = name.range(of: #" \(v(\d+)\)(_v(\d+))?$"#, options: .regularExpression) else { return nil }
        let tail = String(name[r])
        let nums = tail.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return (String(name[..<r.lowerBound]), nums + (nums.count == 1 ? [1] : []))
    }

    /// Todas, al día con lo que hay en el aparato y lo último que se supo del hub. Se recalcula
    /// si cambian los nombres o cada 20 s (la barra de arriba lo pide a menudo).
    static func list(_ names: [String], fresh: Bool = false) -> [SessionInfo] {
        if !fresh, let c = cache, c.names == names, Date().timeIntervalSince(c.at) < 20 { return c.list }
        let idx = HubLocal.load()
        var relOf: [String: String] = [:]
        for rel in idx.files.keys where HubWorker.isSession(rel) { relOf[HubWorker.sessionName(rel)] = rel }
        for (n, rel) in idx.uploadedAs { relOf[n] = rel }
        let local = Set(LocalStore.sessionNames)
        var out = names.map { info($0, rel: relOf[$0], idx: idx, isFile: local.contains($0)) }
        // Mashups del hub que no son una sesión (p. ej. «platos»): solo está su ficha en Hub/.
        let listed = Set(names)
        for (name, rel) in relOf where rel.hasPrefix("mashups/") && !listed.contains(name) {
            out.append(info(name, rel: rel, idx: idx, isFile: false))
        }
        cache = (names, Date(), out)
        return out
    }

    static func invalidate() { cache = nil }

    private static func peek(_ url: URL) -> (Date, Peek?) {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let p = peeks[url.path], p.0 == date { return (date, p.1) }
        guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Peek.self, from: data) else { return (date, nil) }
        peeks[url.path] = (date, p)
        return (date, p)
    }

    private static func info(_ name: String, rel: String?, idx: HubLocal.Index, isFile: Bool) -> SessionInfo {
        let (date, p) = isFile ? peek(LocalStore.sessionURL(name)) : (Date.distantPast, nil)
        // La ficha «mashup» no pasa a Sesiones/ (se queda en la copia tal cual del hub, en Hub/).
        var kindOf = idx.mashups?[name].flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }?["kind"] as? String
        var rawDate: Date?
        if let rel {
            // Del hub: su fecha en el hub (la de la copia tal cual), no la de cuando bajó.
            let (d, raw) = peek(HubLocal.hubDir.appendingPathComponent(rel))
            if kindOf == nil { kindOf = raw?.mashup?.kind ?? (rel.hasPrefix("mashups/") ? "columnas" : nil) }
            if d > .distantPast { rawDate = d }
        }
        let tracks = p?.tracks?.map(\.name) ?? []
        let madeHere = idx.made[name] != nil || rel?.hasPrefix("ipad/") == true
        let sv = songVersion(name)
        let kind: SessionKind
        if kindOf != nil || rel?.hasPrefix("mashups/") == true {
            kind = .mashup
        } else if madeHere {
            kind = .sesion
        } else if sv != nil {
            // `grid_mashup.py` también saca « (vN)», pero con columnas «<canción> Batería».
            let base = tracks.map { $0.split(separator: "(")[0].trimmingCharacters(in: .whitespaces).lowercased() }
            let looksSong = tracks.isEmpty || base.first == "batería" || Set(base).isSubset(of: songColumns.union(["resto / pads"]))
            kind = looksSong ? .tema : .mashup
        } else {
            kind = .sesion
        }
        let origin = idx.made[name] != nil ? "este \(Device.name)" : rel?.hasPrefix("ipad/") == true ? "otro aparato" : rel != nil ? "hub" : "Mac"
        return SessionInfo(name: name, kind: kind, song: kind == .tema ? sv?.0 ?? name : name, version: sv?.1 ?? [0],
                           date: idx.made[name] != nil ? date : rawDate ?? date, bpm: p?.bpm, key: p?.key, tracks: tracks,
                           mashupKind: kind == .mashup ? kindOf ?? "columnas" : nil, hubRel: rel, origin: origin,
                           isSessionFile: isFile)
    }

    /// Un tema por canción (la última versión) y las anteriores, de la más nueva a la más vieja.
    struct Song: Identifiable {
        var id: String { song }
        let song: String
        let latest: SessionInfo
        let older: [SessionInfo]
        var date: Date { ([latest] + older).map(\.date).max() ?? .distantPast }
    }

    static func songs(_ temas: [SessionInfo]) -> [Song] {
        Dictionary(grouping: temas, by: \.song).map { song, all in
            let sorted = all.sorted { $0.version.lexicographicallyPrecedes($1.version) }.reversed()
            return Song(song: song, latest: sorted.first!, older: Array(sorted.dropFirst()))
        }
        .sorted { $0.date > $1.date || $0.date == $1.date && $0.song < $1.song }
    }

    /// «la-ultima-vez-que…» → «La ultima»: corto, para poner delante del nombre de cada columna.
    static func shortName(_ name: String) -> String {
        let base = songVersion(name)?.0 ?? HubLocal.splitVersion(name).0
        let words = base.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == "_" }).map(String.init)
        guard var out = words.first else { return base }
        if out.count <= 3, words.count > 1 { out += " " + words[1] }
        return out.prefix(1).uppercased() + out.dropFirst()
    }
}

// MARK: - Mezclar columnas de dos temas

/// Qué instrumento es una columna (por su nombre, el de `song_grid.py`).
enum Instrument: String {
    case drums, bass, guitar, keys, pads, voice, phrases, full, other

    static func of(_ track: String) -> Instrument {
        let n = track.lowercased()
        if n.contains("voz frases") || n.contains("frases") { return .phrases }
        if n.contains("voz") || n.contains("vocal") { return .voice }
        if n.contains("bater") || n.contains("drum") || n.contains("perc") { return .drums }
        if n.contains("bajo") || n.contains("bass") { return .bass }
        if n.contains("instrumental") { return .full }
        if n.contains("guitar") { return .guitar }
        if n.contains("tecla") || n.contains("keys") || n.contains("piano") || n.contains("synth") { return .keys }
        if n.contains("resto") || n.contains("pad") || n.contains("atmos") { return .pads }
        return .other
    }

    var label: String {
        switch self {
        case .drums: return "batería"
        case .bass: return "bajo"
        case .guitar: return "guitarra"
        case .keys: return "teclas"
        case .pads: return "pads"
        case .voice: return "voz"
        case .phrases: return "voz (frases)"
        case .full: return "todo menos voz"
        case .other: return "otro"
        }
    }

    var symbol: String {
        switch self {
        case .drums: return "circle.grid.cross"
        case .bass: return "waveform.path"
        case .guitar: return "guitars"
        case .keys: return "pianokeys"
        case .pads: return "cloud"
        case .voice, .phrases: return "music.mic"
        case .full: return "square.stack.3d.up"
        case .other: return "music.note"
        }
    }
}

/// Una columna de la parrilla nueva: de qué tema (0 = A, 1 = B) y qué columna suya.
struct MashupColumn: Hashable {
    var from: Int
    var track: Int
}

/// Un tema leído para mezclar: lo que sale en el editor y sus dos formas (la del hub, con rutas
/// del hub y `hub.origen`, y la de aquí, con rutas del aparato).
struct MashupSource {
    let name: String
    let bpm: Double
    let key: String
    let tracks: [String]
    /// Loops por columna.
    let loops: [Int]
    let local: [String: Any]
    let hub: [String: Any]?
    let hubRel: String?
    let hubSha: String?
    var prefix: String { SessionCatalog.shortName(name) }

    func instrument(_ t: Int) -> Instrument { t < tracks.count ? .of(tracks[t]) : .other }
    func label(_ t: Int) -> String { t < tracks.count ? tracks[t] : "—" }
    /// Columna de relleno de la librería, no de la canción.
    func fromLibrary(_ t: Int) -> Bool { label(t).contains("librería") }
}

struct MashupError: LocalizedError {
    var errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

enum MashupColumns {
    static func source(_ name: String) -> MashupSource? {
        guard let data = try? Data(contentsOf: LocalStore.sessionURL(name)),
              let local = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let idx = HubLocal.load()
        let rel = idx.files.keys.first { HubWorker.isSession($0) && HubWorker.sessionName($0) == name && idx.made[name] == nil }
        var hub: [String: Any]?
        var sha: String?
        if let rel, let raw = try? Data(contentsOf: HubLocal.hubDir.appendingPathComponent(rel)) {
            hub = try? JSONSerialization.jsonObject(with: raw) as? [String: Any]
            sha = HubLocal.sha256(raw)
        }
        let tracks = (local["tracks"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "" }
        var loops = Array(repeating: 0, count: tracks.count)
        for s in local["slots"] as? [[String: Any]] ?? [] {
            if let t = s["track"] as? Int, t < loops.count { loops[t] += 1 }
        }
        return MashupSource(name: name, bpm: (local["bpm"] as? NSNumber)?.doubleValue ?? 120, key: local["key"] as? String ?? "C",
                            tracks: tracks, loops: loops, local: local, hub: hub, hubRel: hub != nil ? rel : nil, hubSha: sha)
    }

    /// Propuesta: A pone el ritmo (batería y el único bajo), B la voz; el resto, lo mejor de
    /// cada uno (antes lo de la canción que lo de la librería). Nada de «Instrumental»: trae
    /// otro bajo y otra batería debajo.
    static func propose(_ a: MashupSource, _ b: MashupSource) -> [MashupColumn] {
        let src = [a, b]
        var used = Set<MashupColumn>()
        func find(_ from: Int, _ kinds: [Instrument], song: Bool = false) -> MashupColumn? {
            let s = src[from]
            let c = s.tracks.indices.filter { kinds.contains(s.instrument($0)) && s.loops[$0] > 0 && !used.contains(MashupColumn(from: from, track: $0)) }
                .sorted { (s.fromLibrary($0) ? 1 : 0, kinds.firstIndex(of: s.instrument($0)) ?? 9) < (s.fromLibrary($1) ? 1 : 0, kinds.firstIndex(of: s.instrument($1)) ?? 9) }
                .first { !song || !s.fromLibrary($0) }
            return c.map { MashupColumn(from: from, track: $0) }
        }
        var cols: [MashupColumn] = []
        func add(_ c: MashupColumn?) { if let c, cols.count < 8, used.insert(c).inserted { cols.append(c) } }
        let melodic: [Instrument] = [.guitar, .keys, .pads, .other]
        add(find(0, [.drums]))
        add(find(1, [.drums]))
        add(find(0, [.bass]))
        add(find(0, melodic, song: true) ?? find(0, melodic))
        add(find(1, melodic, song: true) ?? find(1, melodic))
        add(find(0, melodic, song: true) ?? find(1, melodic, song: true))
        add(find(1, [.voice]) ?? find(0, [.voice]))
        add(find(1, [.phrases]) ?? find(1, [.voice]) ?? find(0, [.phrases]))
        // Si algún tema no tenía de algo: lo que quede, sin bajos ni «Instrumental».
        for from in [1, 0] where cols.count < 8 {
            while cols.count < 8, let c = find(from, melodic + [.voice, .phrases, .drums]) { add(c) }
        }
        while cols.count < 8 { cols.append(MashupColumn(from: 0, track: min(cols.count, max(a.tracks.count - 1, 0)))) }
        // Como en las parrillas de canción: batería, bajo, lo melódico y la voz al final.
        let order: [Instrument] = [.drums, .bass, .guitar, .keys, .pads, .other, .full, .voice, .phrases]
        return cols.enumerated().sorted {
            (order.firstIndex(of: src[$0.element.from].instrument($0.element.track)) ?? 9, $0.offset)
                < (order.firstIndex(of: src[$1.element.from].instrument($1.element.track)) ?? 9, $1.offset)
        }.map(\.element)
    }

    /// El tempo intermedio (los dos se estiran poco). Si uno va al doble que el otro, se compara
    /// con la mitad o el doble: 70 y 140 dan 140, no 105.
    static func middleBpm(_ a: Double, _ b: Double) -> Double {
        var x = a, y = b
        while max(x, y) / min(x, y) > 1.45 { if x < y { x *= 2 } else { y *= 2 } }
        return ((x + y) / 2).rounded()
    }

    /// La tonalidad del tema que pone la voz.
    static func voiceKey(_ cols: [MashupColumn], _ src: [MashupSource]) -> String {
        let voice = cols.first { [.voice, .phrases].contains(src[$0.from].instrument($0.track)) }
        return src[voice?.from ?? 1].key
    }

    static func bassCount(_ cols: [MashupColumn], _ src: [MashupSource]) -> Int {
        cols.filter { src[$0.from].instrument($0.track) == .bass }.count
    }

    /// Lo mismo que `grid_mashup.py`: cada columna entera (sus loops, volumen y efectos), con
    /// el nombre de su canción delante; tempo y tonalidad fijos (LoopGrid estira y transpone).
    static func combine(_ src: [[String: Any]], cols: [MashupColumn], prefixes: [String], bpm: Double, key: String) -> [String: Any] {
        var tracks: [[String: Any]] = [], effects: [Any] = [], slots: [[String: Any]] = []
        var allFx = true
        for (t, c) in cols.enumerated() {
            let s = src[c.from]
            let st = s["tracks"] as? [[String: Any]] ?? []
            guard c.track < st.count else {
                tracks.append(["name": "—", "volumeDb": -3.0, "mute": false, "solo": false])
                allFx = false
                continue
            }
            var tr = st[c.track]
            tr["name"] = "\(prefixes[c.from]) \(tr["name"] as? String ?? "")"
            tracks.append(tr)
            if let fx = s["effects"] as? [Any], c.track < fx.count { effects.append(fx[c.track]) } else { allFx = false }
            for slot in s["slots"] as? [[String: Any]] ?? [] where (slot["track"] as? NSNumber)?.intValue == c.track {
                var e = slot
                e["track"] = t
                slots.append(e)
            }
        }
        var out: [String: Any] = ["bpm": bpm, "key": key, "quantum": 4, "masterDb": -3.0, "autoSort": true, "tracks": tracks, "slots": slots]
        if allFx, effects.count == tracks.count { out["effects"] = effects }
        return out
    }

    /// La ficha que distingue el mashup y dice de dónde sale.
    static func meta(_ src: [MashupSource], cols: [MashupColumn], bpm: Double, key: String) -> [String: Any] {
        func ref(_ s: MashupSource) -> [String: Any] {
            var r: [String: Any] = ["name": s.name, "bpm": s.bpm, "key": s.key]
            if let rel = s.hubRel { r["rel"] = rel }
            if let sha = s.hubSha { r["sha256"] = sha }
            return r
        }
        return ["kind": "columnas", "version": 1, "a": ref(src[0]), "b": ref(src[1]),
                "cols": cols.map { ["from": $0.from == 0 ? "a" : "b", "track": $0.track, "name": src[$0.from].label($0.track)] as [String: Any] },
                "bpm": bpm, "key": key, "aparato": Device.name, "fecha": ISO8601DateFormatter().string(from: Date())]
    }

    static func encode(_ obj: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
    }

    struct Created {
        var name: String
        /// Subido ya a mashups/ (si no, sube en la próxima sincronización).
        var uploaded: Bool
        var rel: String
    }

    /// Crea el mashup, lo sube a `mashups/<nombre>.json` (con _vN si el nombre ya está) y lo deja
    /// listo para abrir: al abrirlo bajan del hub los samples de los dos temas que falten. Sin
    /// red se guarda aquí y sube en la próxima sincronización.
    static func create(_ src: [MashupSource], cols: [MashupColumn], bpm: Double, key: String, label: String) async throws -> Created {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !label.isEmpty else { throw MashupError("Ponle un nombre") }
        let prefixes = src.map(\.prefix)
        let info = meta(src, cols: cols, bpm: bpm, key: key)
        let localObj = combine(src.map(\.local), cols: cols, prefixes: prefixes, bpm: bpm, key: key)
        var taken = HubLocal.takenNames()

        // Con los dos temas del hub y red: directo a mashups/.
        if let api = HubConfig.api(), let ha = src[0].hub, let hb = src[1].hub {
            var obj = combine([ha, hb], cols: cols, prefixes: prefixes, bpm: bpm, key: key)
            var origen: [String: Any] = [:]
            for h in [ha, hb] {
                for (k, v) in ((h["hub"] as? [String: Any])?["origen"] as? [String: Any]) ?? [:] { origen[k] = v }
            }
            let used = Set((obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String })
            obj["hub"] = ["version": 1, "origen": origen.filter { used.contains($0.key) }, "aparato": Device.name] as [String: Any]
            obj["mashup"] = info
            let data = try encode(obj)
            let sha = HubLocal.sha256(data)
            do {
                let manifest = try await api.manifest()
                taken.formUnion(manifest.keys.filter(HubWorker.isSession).map(HubWorker.sessionName))
                var name = taken.contains(label) ? HubLocal.nextVersion(of: label, taken: taken) : label
                for _ in 0..<20 {
                    let rel = "mashups/\(name).json".precomposedStringWithCanonicalMapping
                    let code = try await api.put(rel, data: data)
                    if code == 409 { taken.insert(name); name = HubLocal.nextVersion(of: name, taken: taken); continue }
                    // Copia tal cual en Hub/ (la pasada no la vuelve a bajar) y la de aquí, ya con rutas del aparato.
                    let raw = HubLocal.hubDir.appendingPathComponent(rel)
                    try? FileManager.default.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: raw, options: .atomic)
                    try encode(localObj).write(to: LocalStore.sessionURL(name), options: .atomic)
                    let finalName = name
                    HubLocal.update { idx in
                        idx.files[rel] = .init(sha: sha, size: data.count, local: HubLocal.relative(raw))
                        idx.sessions[finalName] = sha
                    }
                    SessionCatalog.invalidate()
                    trace("hub", "mashup de columnas subido", ["name": name, "rel": rel])
                    return Created(name: name, uploaded: true, rel: rel)
                }
                throw MashupError("no hay nombre libre para «\(label)» en el hub")
            } catch let e as MashupError {
                throw e
            } catch {
                trace("error", "mashup: sin hub, se guarda aquí", ["error": "\(error)"])
            }
        }

        // Sin red (o un tema que no está en el hub): aquí, y sube con la próxima sincronización.
        let name = taken.contains(label) ? HubLocal.nextVersion(of: label, taken: taken) : label
        try encode(localObj).write(to: LocalStore.sessionURL(name), options: .atomic)
        let metaJSON = String(decoding: try encode(info), as: UTF8.self)
        HubLocal.update { idx in
            idx.made[name] = ""
            idx.mashups = (idx.mashups ?? [:]).merging([name: metaJSON]) { _, new in new }
        }
        SessionCatalog.invalidate()
        HubSync.shared.uploadSoon()
        return Created(name: name, uploaded: false, rel: "mashups/\(name).json")
    }

    /// Ficha «mashup» de una sesión: la guardada aquí o la de su copia del hub.
    static func meta(of name: String) -> [String: Any]? {
        let idx = HubLocal.load()
        if let s = idx.mashups?[name], let m = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] { return m }
        let rel = idx.uploadedAs[name] ?? idx.files.keys.first { $0.hasPrefix("mashups/") && HubWorker.sessionName($0) == name }
        guard let rel, let raw = try? Data(contentsOf: HubLocal.hubDir.appendingPathComponent(rel)),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return nil }
        return obj["mashup"] as? [String: Any] ?? (rel.hasPrefix("mashups/") ? ["kind": "columnas"] : nil)
    }

    /// Al guardar un mashup con otro nombre (_vN): el nuevo también es mashup y sube a mashups/.
    static func carryOver(from old: String, to new: String) {
        guard old != new, var m = meta(of: old) else { return }
        m["de"] = old
        m["fecha"] = ISO8601DateFormatter().string(from: Date())
        guard let data = try? encode(m) else { return }
        let s = String(decoding: data, as: UTF8.self)
        HubLocal.update { idx in idx.mashups = (idx.mashups ?? [:]).merging([new: s]) { _, n in n } }
        SessionCatalog.invalidate()
    }
}

// MARK: - Rutas del hub de lo que aún no ha bajado

extension HubLocal {
    struct Paired {
        var rel: String
        var origen: [String: Any]?
    }

    /// Ruta del aparato → ruta del hub de cada sample de las sesiones bajadas del hub, haya
    /// bajado o no (casilla a casilla, la copia tal cual frente a la de aquí). Así una sesión
    /// guardada aquí antes de que acaben de bajar sus samples sube con las rutas buenas.
    static func pairedSamples() -> [String: Paired] {
        let idx = load()
        var out: [String: Paired] = [:]
        func cells(_ o: [String: Any]) -> [String: String] {
            var m: [String: String] = [:]
            for s in o["slots"] as? [[String: Any]] ?? [] {
                if let t = s["track"] as? Int, let sc = s["scene"] as? Int, let p = s["path"] as? String { m["\(t)-\(sc)"] = p }
            }
            return m
        }
        for rel in idx.files.keys where HubWorker.isSession(rel) {
            let name = HubWorker.sessionName(rel)
            guard idx.made[name] == nil,
                  let raw = try? Data(contentsOf: hubDir.appendingPathComponent(rel)),
                  let hub = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let here = try? Data(contentsOf: LocalStore.sessionURL(name)),
                  let local = try? JSONSerialization.jsonObject(with: here) as? [String: Any] else { continue }
            let origen = (hub["hub"] as? [String: Any])?["origen"] as? [String: Any] ?? [:]
            let h = cells(hub)
            for (cell, lp) in cells(local) {
                guard let hp = h[cell], !hp.hasPrefix("/") else { continue }
                out[URL(fileURLWithPath: lp).standardizedFileURL.path] = Paired(rel: hp, origen: origen[hp] as? [String: Any])
            }
        }
        return out
    }
}
