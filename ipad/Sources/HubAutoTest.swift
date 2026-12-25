import Foundation
import LoopGridCore
import LoopGridRemote

/// `-autotest-hub -hub URL -hubtoken T`: modo Autónomo contra un hub de prueba (con la
/// librería subida por `hub_push.py`). Baja, comprueba huellas y que no duplica, reanuda una
/// descarga cortada, abre una sesión sin red, guarda con _vN y la sube sin pisar; y crea un
/// mashup de columnas con dos temas del hub (mashups/, se abre, se sincroniza y guarda _v2).
/// Escribe PASS/FAIL por la consola y al final «AUTOTEST n/m».
extension AutoTest {
    static func runHub(_ model: PadModel) {
        Task { @MainActor in await hubSteps(model) }
    }

    @MainActor
    private static func hubSteps(_ model: PadModel) async {
        var results: [String] = []
        var passed = 0
        let t0 = Date()
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1 }
            let line = "\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)") (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)"
            results.append(line)
            print(line)
        }
        func waitUntil(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if cond() { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return cond()
        }
        func finish() {
            print("AUTOTEST \(passed)/\(results.count)\n" + results.joined(separator: "\n"))
        }

        let url = HubConfig.overrideURL ?? HubConfig.urlString
        guard let api = HubConfig.api() else {
            check("hub: hace falta -hub URL -hubtoken T", false)
            return finish()
        }
        HubSync.shared.refreshToken()
        _ = await waitUntil(10) { LocalStore.isReady }

        // 1. Permisos.
        let health = try? await api.health()
        check("hub: health con el token", health?.ok == true, health.map { "\($0.files) ficheros" } ?? "")
        var unauthorized = false
        do { _ = try await HubAPI(base: api.base, token: "token-que-no-vale-0000").health() } catch let e as HubError {
            unauthorized = e.status == 401
        } catch {}
        check("hub: un token malo da 401", unauthorized)

        // 2. Primera pasada.
        guard let manifest = try? await api.manifest() else {
            check("hub: manifiesto", false)
            return finish()
        }
        let hubSessions = manifest.keys.filter(HubWorker.isSession).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        let r1 = await HubSync.shared.sync()
        check("hub: primera pasada", r1.error == nil && r1.sessions == hubSessions.count,
              "\(r1.sessions) sesiones, \(r1.downloaded) samples (\(r1.bytes / 1_000_000) MB), \(r1.adopted) ya estaban, error \(r1.error ?? "-")")
        check("hub: la pasada no baja samples (poco sitio en el iPad)", r1.downloaded == 0 || HubConfig.wholeLibrary,
              "\(r1.downloaded) bajados")
        let names = Set(LocalStore.sessionNames)
        // Al abrir una sesión bajan solo sus samples.
        guard let opened = hubSessions.sorted().first else { return finish() }
        let rf = await HubSync.shared.fetch(opened)
        check("hub: abrir «\(opened)» baja solo sus samples", rf.error == nil && rf.downloaded + rf.adopted > 0,
              "\(rf.downloaded) bajados (\(rf.bytes / 1_000_000) MB), \(rf.adopted) ya estaban")
        check("hub: sus sesiones en la lista del \(Device.name)", Set(hubSessions).isSubset(of: names) && Set(model.localSessions) == names)

        var slotFiles = 0, slotMissing = 0
        for n in [opened] {
            guard let d = try? Data(contentsOf: LocalStore.sessionURL(n)),
                  let f = try? JSONDecoder().decode(SessionController.File.self, from: d) else { slotMissing += 1; continue }
            for e in f.slots {
                slotFiles += 1
                if !FileManager.default.fileExists(atPath: e.path) { slotMissing += 1 }
            }
        }
        check("hub: los samples de esa sesión están en el \(Device.name)", slotMissing == rf.missing && slotFiles > 0,
              "\(slotFiles) casillas, faltan \(slotMissing) (en el hub no estaban \(rf.missing))")

        let idx = HubLocal.load()
        let sample = idx.files.filter { !$0.key.hasSuffix(".json") }.sorted { $0.key < $1.key }.prefix(20)
        func want(_ rel: String, _ e: HubLocal.Entry) -> String? {
            e.local.hasSuffix(".flac") ? manifest[rel]?.flac?.sha256 : manifest[rel]?.sha256
        }
        let shaOK = sample.allSatisfy { rel, e in HubLocal.sha256(file: HubLocal.absolute(e.local)) == want(rel, e) }
        check("hub: huellas iguales que en el hub", !sample.isEmpty && shaOK, "\(sample.count) comprobados")
        let flacs = idx.files.values.filter { $0.local.hasSuffix(".flac") }
        let withFlac = manifest.values.filter { $0.flac != nil }.count
        check("hub: baja la copia FLAC cuando la hay", withFlac == 0 || !flacs.isEmpty,
              "\(flacs.count) en FLAC (el hub tiene \(withFlac) copias)")

        // Lo que tiene ruta del Mac vive donde lo pondría la copia del Mac, no también en Hub/.
        let fm = FileManager.default
        let outside = idx.files.filter { !$0.value.local.hasPrefix("Hub/") && !$0.value.local.hasSuffix(".flac") }
        let dup = outside.keys.filter { fm.fileExists(atPath: HubLocal.hubDir.appendingPathComponent($0).path) }
        let copied = LocalStore.index()
        let shared = outside.values.filter { e in copied.keys.contains { LocalStore.localURL(forMacPath: $0).path == HubLocal.absolute(e.local).path } }
        check("hub: sin duplicados y compartido con la copia del Mac", dup.isEmpty && shared.count == outside.count,
              "\(outside.count) en Samples, \(dup.count) repetidos en Hub/")

        // 3. Segunda pasada: nada que hacer.
        let r2 = await HubSync.shared.sync()
        let r2b = await HubSync.shared.fetch(opened)
        check("hub: segunda pasada y volver a abrir no bajan ni suben nada", r2.error == nil && r2.downloaded == 0 && r2.uploaded == 0 && r2b.downloaded == 0,
              "\(r2.downloaded) bajados, \(r2.uploaded) subidos")

        // 4. Descarga cortada a la mitad: sigue donde iba.
        if let (rel, e) = HubLocal.load().files.filter({ !$0.key.hasSuffix(".json") }).max(by: { $0.value.size < $1.value.size }),
           let data = try? Data(contentsOf: HubLocal.absolute(e.local)) {
            let half = data.count / 2
            try? fm.createDirectory(at: HubLocal.partialsDir, withIntermediateDirectories: true)
            let partialSha = e.local.hasSuffix(".flac") ? (manifest[rel]?.flac?.sha256 ?? e.sha) : e.sha
            try? data.prefix(half).write(to: HubLocal.partialsDir.appendingPathComponent("\(partialSha).parcial"))
            try? fm.removeItem(at: HubLocal.absolute(e.local))
            HubLocal.update { $0.files[rel] = nil }
            let r3 = await HubSync.shared.fetch(opened)
            let back = HubLocal.load().files[rel]
            check("hub: descarga reanudada a la mitad", r3.error == nil && r3.downloaded == 1 && r3.resumedBytes == half
                  && back.flatMap { HubLocal.sha256(file: HubLocal.absolute($0.local)) } == partialSha,
                  "\(rel): \(half) de \(data.count) bytes ya estaban")
        } else {
            check("hub: descarga reanudada a la mitad", false, "no hay samples")
        }

        // 5. Sin red: la pasada falla con aviso y lo bajado sirve igual.
        HubConfig.overrideURL = "http://127.0.0.1:9"
        let r4 = await HubSync.shared.sync()
        check("hub: sin red avisa y no borra nada", r4.error != nil && Set(LocalStore.sessionNames) == names, r4.error ?? "")
        guard let first = hubSessions.sorted().first else { return finish() }
        let t1 = Date()
        model.playLocal(first, silent: true)
        let loaded = await waitUntil(120) {
            model.connected && model.state?.slots.flatMap { $0 }.contains { $0.status == "loading" } == false
        }
        let ready = model.state?.slots.flatMap { $0 }.filter { $0.status == "ready" }.count ?? 0
        check("hub: sin red abre «\(first)» y carga", loaded && ready > 0,
              "\(ready) clips en \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
        HubConfig.overrideURL = url

        // 6. Guardar en el iPad: _vN nueva, sube a ipad/sesiones/ y no se pisa.
        let before = model.state?.title ?? ""
        model.send(.setVolume(track: 0, db: -7))
        _ = await waitUntil(5) { model.state?.dirty == true }
        model.send(.saveSession)
        let saved = await waitUntil(5) { (model.state?.title ?? before) != before }
        let v1 = model.state?.title ?? ""
        check("hub: guardar en el \(Device.name) da _vN", saved && v1.range(of: #"_v\d+$"#, options: .regularExpression) != nil
              && LocalStore.sessionNames.contains(v1), "«\(before)» → «\(v1)»")
        try? await Task.sleep(nanoseconds: 1_500_000_000) // deja correr la subida automática
        let r5 = await HubSync.shared.sync()
        let m5 = (try? await api.manifest()) ?? [:]
        let rel1 = "ipad/sesiones/\(v1).json".precomposedStringWithCanonicalMapping
        var relOK = false
        if let d = try? await api.data(rel1), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let paths = (obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            relOK = !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/") && m5[$0] != nil } && (obj["hub"] as? [String: Any])?["aparato"] != nil
        }
        check("hub: la sesión sube a ipad/sesiones con rutas del hub", r5.error == nil && m5[rel1] != nil && relOK,
              "subidas \(r5.uploaded), samples subidos \(r5.uploadedSamples)")
        let r6 = await HubSync.shared.sync()
        check("hub: no la vuelve a subir", r6.error == nil && r6.uploaded == 0)

        model.send(.setVolume(track: 0, db: -8))
        _ = await waitUntil(5) { model.state?.dirty == true }
        model.send(.saveSession)
        _ = await waitUntil(5) { (model.state?.title ?? v1) != v1 }
        let v2 = model.state?.title ?? ""
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        _ = await HubSync.shared.sync()
        let m7 = (try? await api.manifest()) ?? [:]
        check("hub: guardar otra vez da otra _vN y no pisa la subida", v2 != v1 && m7[rel1]?.sha256 == m5[rel1]?.sha256
              && m7["ipad/sesiones/\(v2).json".precomposedStringWithCanonicalMapping] != nil, "«\(v1)» → «\(v2)»")

        // 6b. ● REC: la grabación sube sola a grabaciones/<aparato>/ y no se vuelve a subir.
        model.send(.launchScene(scene: 0))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let recStarted = Recorder.shared.start()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let recURL = Recorder.shared.stop()
        let recName = recURL?.lastPathComponent ?? ""
        let recSha = recURL.flatMap { HubLocal.sha256(file: $0) }
        let recLen = recURL.flatMap { Recordings.measure($0, rms: true) }
        check("hub: grabar 2 s deja un WAV con sonido", recStarted && recURL != nil && abs((recLen?.seconds ?? 0) - 2) < 0.35 && (recLen?.rms ?? 0) > 0.003,
              "\(recName): \(String(format: "%.2f s, RMS %.4f", recLen?.seconds ?? 0, recLen?.rms ?? 0))")
        let recPending = HubLocal.load().recordings[recName] == ""
        try? await Task.sleep(nanoseconds: 1_500_000_000) // deja correr la subida automática
        _ = await HubSync.shared.sync()
        let m8 = (try? await api.manifest()) ?? [:]
        let recRel = HubLocal.load().recordingsAs[recName] ?? Recordings.hubPath(recName)
        check("hub: la grabación sube a grabaciones/\(Device.name)/", recPending && recRel.hasPrefix("grabaciones/\(Device.name)/")
              && m8[recRel]?.sha256 == recSha && HubLocal.load().recordings[recName] == recSha
              && Recordings.list().first { $0.name == recName }?.uploadedAs == recRel, recRel)
        let rRec = await HubSync.shared.sync()
        check("hub: no vuelve a subir la grabación", rRec.error == nil && rRec.uploadedRecordings == 0 && HubLocal.load().recordings[recName] == recSha)
        // Borrada aquí, se queda en el hub.
        Recordings.delete(recName)
        let mRec = (try? await api.manifest()) ?? [:]
        check("hub: borrar la copia local no la quita del hub", recURL.map { !FileManager.default.fileExists(atPath: $0.path) } == true && mRec[recRel] != nil)

        model.send(.stopAll)

        // 7. Liberar espacio: lo de la sesión abierta se queda; el resto se borra y vuelve al abrir.
        let keep = HubSync.shared.keepPaths?() ?? []
        let kept = HubSync.freeSpace(keeping: keep)
        check("hub: liberar espacio respeta la sesión abierta", kept.files == 0 || !keep.isEmpty, "\(kept.files) borrados")
        let freedAll = HubSync.freeSpace(keeping: [])
        check("hub: liberar todo deja 0 MB del hub", freedAll.files > 0 && HubSync.downloadedBytes() == 0, "\(freedAll.files) borrados (\(freedAll.bytes / 1_000_000) MB)")
        // 8. Abrir sin esperar: la sesión se abre antes de que acaben de bajar y los clips entran
        // según llegan, primero la escena 1.
        let t2 = Date()
        model.playLocal(opened, silent: true)
        let early = await waitUntil(60) { model.connected && model.state?.title == opened }
        let openMs = Int(Date().timeIntervalSince(t2) * 1000)
        let downloading = HubSync.shared.running
        check("hub: la sesión se abre sin esperar a los samples", early && downloading, "abierta en \(openMs) ms, bajando aún: \(downloading)")
        let all = await waitUntil(180) {
            !HubSync.shared.running && model.state?.slots.flatMap { $0 }.contains { $0.status == "loading" } == false
        }
        let readyNow = model.state?.slots.flatMap { $0 }.filter { $0.status == "ready" }.count ?? 0
        check("hub: los clips entran según llegan y acaban todos", all && readyNow >= ready,
              "\(readyNow) listos (antes \(ready)) en \(Int(Date().timeIntervalSince(t2) * 1000)) ms")
        check("hub: el nombre del clip FLAC no lleva «.wav»", model.state?.slots.flatMap { $0 }.allSatisfy { !$0.name.hasSuffix(".wav") } == true)

        // 9. Mashup de columnas (`MashupColumns.swift`): dos temas del hub → una parrilla en mashups/.
        model.send(.stopAll)
        let temas = manifest.keys.filter { $0.hasPrefix("sesiones/") && HubWorker.isSession($0) }.map(HubWorker.sessionName).sorted()
        guard temas.count >= 2, let sa = MashupColumns.source(temas[0]), let sb = MashupColumns.source(temas[1]) else {
            check("mashup: hacen falta dos temas en el hub", false, "\(temas)")
            return finish()
        }
        let src = [sa, sb]
        let cols = MashupColumns.propose(sa, sb)
        let kinds = cols.map { src[$0.from].instrument($0.track) }
        let desc = cols.map { "\($0.from == 0 ? "A" : "B"):\(src[$0.from].label($0.track))" }.joined(separator: " ")
        check("mashup: propuesta con batería y bajo de A, voz de B y un solo bajo",
              cols.count == 8 && Set(cols).count == 8 && MashupColumns.bassCount(cols, src) == 1
              && zip(cols, kinds).contains { $0.0.from == 0 && $0.1 == .drums } && zip(cols, kinds).contains { $0.0.from == 0 && $0.1 == .bass }
              && zip(cols, kinds).contains { $0.0.from == 1 && $0.1 == .voice } && !kinds.contains(.full), desc)
        let mBpm = MashupColumns.middleBpm(sa.bpm, sb.bpm)
        let mKey = MashupColumns.voiceKey(cols, src)
        check("mashup: tempo intermedio y tonalidad de la voz", mBpm >= min(sa.bpm, sb.bpm).rounded(.down) && mBpm <= max(sa.bpm, sb.bpm).rounded(.up) && mKey == sb.key,
              "\(sa.bpm) y \(sb.bpm) → \(mBpm); \(mKey)")
        let label = "Prueba \(sa.prefix) x \(sb.prefix)"
        let made: MashupColumns.Created
        do { made = try await MashupColumns.create(src, cols: cols, bpm: mBpm, key: mKey, label: label) } catch {
            check("mashup: crear", false, error.localizedDescription)
            return finish()
        }
        let relM = "mashups/\(made.name).json".precomposedStringWithCanonicalMapping
        let mm = (try? await api.manifest()) ?? [:]
        var metaOK = false, pathsOK = false
        if let d = try? await api.data(relM), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let meta = obj["mashup"] as? [String: Any]
            metaOK = meta?["kind"] as? String == "columnas"
                && (meta?["a"] as? [String: Any])?["rel"] as? String == "sesiones/\(temas[0]).json"
                && (meta?["b"] as? [String: Any])?["rel"] as? String == "sesiones/\(temas[1]).json"
                && (obj["tracks"] as? [Any])?.count == 8 && (obj["bpm"] as? NSNumber)?.doubleValue == mBpm
            let paths = (obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            pathsOK = !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/") && mm[$0] != nil }
        }
        check("mashup: sube a mashups/ con «kind: columnas» y los dos temas", made.uploaded && mm[relM] != nil && metaOK && pathsOK,
              "«\(made.name)», rutas del hub \(pathsOK)")
        let t3 = Date()
        model.playLocal(made.name, silent: true)
        let mOpen = await waitUntil(180) {
            model.connected && model.state?.title == made.name && !HubSync.shared.running
                && model.state?.slots.flatMap { $0 }.contains { $0.status == "loading" } == false
        }
        let mReady = model.state?.slots.flatMap { $0 }.filter { $0.status == "ready" }.count ?? 0
        let names8 = model.state?.tracks.map(\.name) ?? []
        check("mashup: se abre al momento y carga los samples de los dos temas", mOpen && mReady > 0
              && names8.contains { $0.hasPrefix(sa.prefix) } && names8.contains { $0.hasPrefix(sb.prefix) },
              "\(mReady) clips en \(Int(Date().timeIntervalSince(t3) * 1000)) ms; \(names8.joined(separator: ", "))")
        model.send(.stopAll)

        // Otro aparato: sin la copia de aquí, la pasada lo trae y sale en MASHUPS.
        try? fm.removeItem(at: LocalStore.sessionURL(made.name))
        try? fm.removeItem(at: HubLocal.hubDir.appendingPathComponent(relM))
        HubLocal.update { $0.files[relM] = nil; $0.sessions[made.name] = nil }
        SessionCatalog.invalidate()
        let r8 = await HubSync.shared.sync()
        let cat = SessionCatalog.list(LocalStore.sessionNames, fresh: true)
        let entry = cat.first { $0.name == made.name }
        check("mashup: tras sincronizar aparece en MASHUPS", r8.error == nil && entry?.kind == .mashup && entry?.mashupKind == "columnas"
              && cat.first { $0.name == temas[0] }?.kind == .tema && model.localSessions.contains(made.name),
              "\(entry.map { "\($0.kind)" } ?? "no está"); temas \(cat.filter { $0.kind == .tema }.count), sesiones \(cat.filter { $0.kind == .sesion }.count), mashups \(cat.filter { $0.kind == .mashup }.count)")

        // Guardar cambios: otra _vN, también en mashups/ (no en ipad/sesiones), sin pisar la primera.
        let shaM = mm[relM]?.sha256
        model.send(.setVolume(track: 0, db: -9))
        _ = await waitUntil(5) { model.state?.dirty == true }
        model.send(.saveSession)
        _ = await waitUntil(5) { (model.state?.title ?? made.name) != made.name }
        let mv2 = model.state?.title ?? ""
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let r9 = await HubSync.shared.sync()
        let m9 = (try? await api.manifest()) ?? [:]
        let relV2 = "mashups/\(mv2).json".precomposedStringWithCanonicalMapping
        var v2OK = false
        if let d = try? await api.data(relV2), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let meta = obj["mashup"] as? [String: Any]
            let paths = (obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            v2OK = meta?["kind"] as? String == "columnas" && meta?["de"] as? String == made.name
                && !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/") && m9[$0] != nil }
        }
        check("mashup: guardar otra vez da _v2 en mashups/ y no pisa", r9.error == nil && mv2 == "\(made.name)_v2" && v2OK
              && m9["ipad/sesiones/\(mv2).json".precomposedStringWithCanonicalMapping] == nil && m9[relM]?.sha256 == shaM,
              "«\(made.name)» → «\(mv2)»")
        let again = try? await MashupColumns.create(src, cols: cols, bpm: mBpm, key: mKey, label: label)
        let m10 = (try? await api.manifest()) ?? [:]
        check("mashup: el mismo nombre otra vez sale con otra _vN", again != nil && again?.name != made.name && again?.name != mv2
              && m10["mashups/\(again?.name ?? "").json".precomposedStringWithCanonicalMapping] != nil && m10[relM]?.sha256 == shaM,
              "«\(again?.name ?? "-")»")

        model.send(.stopAll)
        // 9. Dos platos: cargar B, guardar el mashup en el hub y volver a abrirlo (`PlatosAutoTest.swift`).
        await platosSteps(model, check: check)
        finish()
    }
}
