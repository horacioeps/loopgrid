import Foundation
import LoopGridCore
import LoopGridRemote

/// Dos platos contra un hub de prueba con dos sesiones: abrir A, cargar B con A sonando, lanzar
/// en B (mismo reloj), crossfader y tonalidad, guardar el mashup en el hub (y otra vez: _v2),
/// quitar el B y volver a abrirlo desde su JSON. Va al final de `-autotest-hub` y solo con
/// `-autotest-platos -hub URL -hubtoken T` (con `-shots`, para un poco en cada captura y escribe
/// «SHOT <nombre>» por la consola).
extension AutoTest {
    static func runPlatos(_ model: PadModel) {
        Task { @MainActor in
            var results: [String] = []
            var passed = 0
            let t0 = Date()
            func check(_ name: String, _ ok: Bool, _ detail: String) {
                if ok { passed += 1 }
                let line = "\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)") (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)"
                results.append(line)
                print(line)
            }
            HubSync.shared.refreshToken()
            _ = await wait(10) { LocalStore.isReady }
            await platosSteps(model, check: check)
            print("AUTOTEST \(passed)/\(results.count)\n" + results.joined(separator: "\n"))
        }
    }

    @MainActor
    static func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return cond()
    }

    @MainActor
    static func platosSteps(_ model: PadModel, check: (String, Bool, String) -> Void) async {
        let shots = ProcessInfo.processInfo.arguments.contains("-shots")
        func shot(_ name: String) async {
            guard shots else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            print("SHOT \(name)")
            try? await Task.sleep(nanoseconds: 3_500_000_000)
        }
        guard let api = HubConfig.api() else { return check("platos: hace falta -hub URL -hubtoken T", false, "") }
        let r0 = await HubSync.shared.sync()
        // Las del Mac (sesiones/), no las que este aparato haya subido de otras pruebas (ipad/sesiones/).
        let names = ((try? await api.manifest()) ?? [:]).keys.filter { HubWorker.isSession($0) && $0.hasPrefix("sesiones/") }
            .map(HubWorker.sessionName).sorted()
        guard names.count >= 2 else { return check("platos: dos sesiones en el hub", false, "hay \(names.count), error \(r0.error ?? "-")") }
        let (nameA, nameB) = (names[0], names[1])
        // Cargando: algún clip cargándose o aún bajando del hub (en un aparato recién instalado).
        func loading(_ s: RemoteState?) -> Bool {
            s?.slots.flatMap { $0 }.contains { $0.status == "loading" } != false
                || model.localEngine?.decks.contains { !$0.hubPending.isEmpty } == true
        }

        // 1. A sonando.
        model.playLocal(nameA, silent: true)
        let openA = await wait(180) { model.connected && model.state?.title == nameA && !loading(model.state) }
        model.send(.launchScene(scene: 0))
        let playA = await wait(20) { model.state?.playing == true && model.state?.tracks.contains { $0.playingSlot != nil } == true }
        check("platos: A abierto y sonando", openA && playA, "«\(nameA)» a \(model.state.map { "\($0.bpm)" } ?? "-") BPM")
        await shot("platos_A")

        // 2. Página del B vacía: «Cargar tema en B».
        model.showPage(1)
        let emptyB = await wait(3) { model.page == 1 && model.otherState == nil && model.state?.title == nameA }
        check("platos: B vacío ofrece cargar un tema (A sigue mandando)", emptyB && model.decks.titleB == nil, "")
        await shot("platos_B_vacio")

        // 3. Cargar B con el A sonando.
        let bpmA = model.state?.bpm ?? 0
        model.loadInB(nameB)
        let loadedB = await wait(240) {
            model.decks.titleB == nameB && model.decks.visible == 1 && model.state?.title == nameB && !loading(model.state)
        }
        let stB = model.state
        check("platos: B cargado con A sonando, al tempo de A", loadedB && stB?.bpm == bpmA && model.otherState?.playing == true,
              "«\(nameB)» a \(stB.map { "\($0.bpm)" } ?? "-") BPM (A \(bpmA)); A sigue: \(model.otherState?.playing == true)")
        let d = model.decks
        let pcA = DeckPair.majorPc(MusicalKey.parse(d.keyA) ?? MusicalKey(tonic: 0, mode: .major))
        let pcB = DeckPair.majorPc(MusicalKey.parse(d.keyB ?? "") ?? MusicalKey(tonic: 1, mode: .major))
        check("platos: B en el tono de A", d.keyChoice == .a && pcA == pcB, "A \(d.keyA), B \(d.homeKeyB ?? "-") → \(d.keyB ?? "-")")

        // 4. Lanzar en B: cae en el compás de A, con un solo reloj.
        model.send(.launchScene(scene: 0))
        let playB = await wait(20) { model.state?.tracks.contains { $0.playingSlot != nil } == true }
        var beatDiff = 1.0
        if let e = model.localEngine, let b = e.pair.b {
            let now = HostTime.now
            beatDiff = abs(e.pair.a.mixer.clock.snapshot().beat(at: now) - b.mixer.clock.snapshot().beat(at: now))
        }
        check("platos: lanzar en B suena con el mismo reloj que A", playB && beatDiff < 0.002,
              "diferencia \(String(format: "%.4f", beatDiff * 60 / max(bpmA, 1) * 1000)) ms")
        await shot("platos_B")

        // 5. Crossfader, tonalidad y mezcla de cada plato.
        model.setCrossfader(0.3)
        model.setKeyChoice(.middle)
        model.send(.setMute(track: 0, on: true), deck: 0)
        model.send(.setVolume(track: 1, db: -4), deck: 1)
        let mixed = await wait(5) {
            model.decks.crossfader == 0.3 && model.decks.keyChoice == .middle && model.otherState?.tracks[0].mute == true
                && model.state?.tracks[1].volumeDb == -4
        }
        check("platos: crossfader, tono intermedio y mezcla por plato", mixed,
              "A \(model.decks.keyA), B \(model.decks.keyB ?? "-")")
        model.showPage(0)
        model.deckPeek = true
        await shot("platos_desliza")
        model.deckPeek = false
        model.showPage(1)
        model.showDeckMix = true
        await shot("platos_mezcla")
        model.showDeckMix = false
        try? await Task.sleep(nanoseconds: 600_000_000)

        // 6. Guardar en el hub: mashups/<nombre>.json, y otra vez sin pisar (_v2).
        let name = "prueba platos \(Int(Date().timeIntervalSince1970) % 100000)"
        model.savePlatos(name: name)
        let saved = await wait(30) { model.platosMessage?.hasPrefix("Guardado") == true }
        let rel = "mashups/\(name).json".precomposedStringWithCanonicalMapping
        let manifest = (try? await api.manifest()) ?? [:]
        var json: Data?
        var fileOK = false
        var detail = model.platosMessage ?? "-"
        if let data = try? await api.data(rel), let m = try? JSONDecoder().decode(PlatosMashup.self, from: data) {
            json = data
            let refsOK = [m.a.session, m.b.session].allSatisfy { manifest[$0.hub]?.sha256 == $0.sha256 }
            fileOK = PlatosMashup.isPlatos(data) && refsOK && m.a.session.name == nameA && m.b.session.name == nameB
                && m.crossfader == 0.3 && m.keyChoice == .middle && m.a.tracks[0].mute && m.b.tracks[1].volumeDb == -4
                && !m.a.playing.isEmpty && !m.b.playing.isEmpty && m.bpm == bpmA
            detail = "\(rel): A \(m.a.session.hub), B \(m.b.session.hub), sonaban \(m.a.playing.count)+\(m.b.playing.count), huellas \(refsOK ? "bien" : "MAL")"
        }
        check("platos: mashup guardado en el hub", saved && fileOK, detail)
        model.savePlatos(name: name)
        let saved2 = await wait(30) { model.platosMessage?.contains("_v2") == true }
        let m2 = (try? await api.manifest()) ?? [:]
        check("platos: guardar otra vez no pisa (_v2)", saved2 && m2[rel]?.sha256 == manifest[rel]?.sha256
              && m2["mashups/\(name)_v2.json".precomposedStringWithCanonicalMapping] != nil, model.platosMessage ?? "-")
        let listed = (try? await PlatosHub.list(api: api)) ?? []
        check("platos: la lista de mashups de platos del hub los trae", listed.contains { $0.rel == rel }, "\(listed.count) en el hub")

        // 7. Quitar el B y parar; volver a abrir el mashup desde su JSON.
        model.removeB()
        model.send(.stopAll)
        model.send(.setMute(track: 0, on: false))
        let removed = await wait(5) { model.decks.titleB == nil && model.otherState == nil && model.state?.title == nameA && model.state?.playing == false }
        check("platos: quitar el B", removed, "")
        model.setCrossfader(0.5)
        model.setKeyChoice(.a)
        let opened = json.map { model.openPlatos(json: $0) } ?? false
        let back = await wait(240) {
            model.decks.titleA == nameA && model.decks.titleB == nameB && model.decks.crossfader == 0.3 && model.decks.keyChoice == .middle
        }
        let sounding = await wait(120) {
            guard let a = model.deckState(0), let b = model.deckState(1) else { return false }
            return a.playing && a.tracks.contains { $0.playingSlot != nil } && b.tracks.contains { $0.playingSlot != nil }
        }
        let a = model.deckState(0), b = model.deckState(1)
        check("platos: abrir el mashup carga los dos platos y vuelve a sonar", opened && back && sounding
              && a?.tracks[0].mute == true && b?.tracks[1].volumeDb == -4 && a?.bpm == b?.bpm,
              "A «\(a?.title ?? "-")» \(a?.bpm ?? 0) BPM, B «\(b?.title ?? "-")» \(b?.bpm ?? 0) BPM; cargados \(back), suenan \(sounding), mute A1 \(a?.tracks[0].mute == true), B2 \(b?.tracks[1].volumeDb ?? 0) dB; \(model.platosMessage ?? "")")
        model.send(.stopAll)
    }
}
