import Foundation
import LoopGridCore
import LoopGridRemote

/// Two decks against a test hub with two sessions: open A, load B with A playing, launch
/// on B (same clock), crossfader and key, save the mashup to the hub (and again: _v2),
/// remove B and reopen it from its JSON. It runs at the end of `-autotest-hub` and only with
/// `-autotest-platos -hub URL -hubtoken T` (with `-shots`, it pauses on each screenshot and writes
/// "SHOT <nombre>" to the console).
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
        guard let api = HubConfig.api() else { return check("decks: -hub URL -hubtoken T are needed", false, "") }
        let r0 = await HubSync.shared.sync()
        // The Mac's (sesiones/), not those this device may have uploaded in other tests (ipad/sesiones/).
        let names = ((try? await api.manifest()) ?? [:]).keys.filter { HubWorker.isSession($0) && $0.hasPrefix("sesiones/") }
            .map(HubWorker.sessionName).sorted()
        guard names.count >= 2 else { return check("decks: two sessions on the hub", false, "there are \(names.count), error \(r0.error ?? "-")") }
        let (nameA, nameB) = (names[0], names[1])
        // Loading: some clip loading or still downloading from the hub (on a freshly installed device).
        func loading(_ s: RemoteState?) -> Bool {
            s?.slots.flatMap { $0 }.contains { $0.status == "loading" } != false
                || model.localEngine?.decks.contains { !$0.hubPending.isEmpty } == true
        }

        // 1. A sonando.
        model.playLocal(nameA, silent: true)
        let openA = await wait(180) { model.connected && model.state?.title == nameA && !loading(model.state) }
        model.send(.launchScene(scene: 0))
        let playA = await wait(20) { model.state?.playing == true && model.state?.tracks.contains { $0.playingSlot != nil } == true }
        check("decks: A open and playing", openA && playA, "“\(nameA)” at \(model.state.map { "\($0.bpm)" } ?? "-") BPM")
        await shot("decks_A")

        // 2. Empty B page: "Load song in B".
        model.showPage(1)
        let emptyB = await wait(3) { model.page == 1 && model.otherState == nil && model.state?.title == nameA }
        check("decks: empty B offers to load a song (A stays in control)", emptyB && model.decks.titleB == nil, "")
        await shot("decks_B_empty")

        // 3. Load B with A playing.
        let bpmA = model.state?.bpm ?? 0
        model.loadInB(nameB)
        let loadedB = await wait(240) {
            model.decks.titleB == nameB && model.decks.visible == 1 && model.state?.title == nameB && !loading(model.state)
        }
        let stB = model.state
        check("decks: B loaded with A playing, at A's tempo", loadedB && stB?.bpm == bpmA && model.otherState?.playing == true,
              "“\(nameB)” at \(stB.map { "\($0.bpm)" } ?? "-") BPM (A \(bpmA)); A still playing: \(model.otherState?.playing == true)")
        let d = model.decks
        let pcA = DeckPair.majorPc(MusicalKey.parse(d.keyA) ?? MusicalKey(tonic: 0, mode: .major))
        let pcB = DeckPair.majorPc(MusicalKey.parse(d.keyB ?? "") ?? MusicalKey(tonic: 1, mode: .major))
        check("decks: B in A's key", d.keyChoice == .a && pcA == pcB, "A \(d.keyA), B \(d.homeKeyB ?? "-") → \(d.keyB ?? "-")")

        // 4. Launch on B: it lands on A's bar, with a single clock.
        model.send(.launchScene(scene: 0))
        let playB = await wait(20) { model.state?.tracks.contains { $0.playingSlot != nil } == true }
        var beatDiff = 1.0
        if let e = model.localEngine, let b = e.pair.b {
            let now = HostTime.now
            beatDiff = abs(e.pair.a.mixer.clock.snapshot().beat(at: now) - b.mixer.clock.snapshot().beat(at: now))
        }
        check("decks: launching on B plays with the same clock as A", playB && beatDiff < 0.002,
              "difference \(String(format: "%.4f", beatDiff * 60 / max(bpmA, 1) * 1000)) ms")
        await shot("decks_B")

        // 5. Crossfader, key and mix of each deck.
        model.setCrossfader(0.3)
        model.setKeyChoice(.middle)
        model.send(.setMute(track: 0, on: true), deck: 0)
        model.send(.setVolume(track: 1, db: -4), deck: 1)
        let mixed = await wait(5) {
            model.decks.crossfader == 0.3 && model.decks.keyChoice == .middle && model.otherState?.tracks[0].mute == true
                && model.state?.tracks[1].volumeDb == -4
        }
        check("decks: crossfader, in-between key and a mix per deck", mixed,
              "A \(model.decks.keyA), B \(model.decks.keyB ?? "-")")
        model.showPage(0)
        model.deckPeek = true
        await shot("decks_slide")
        model.deckPeek = false
        model.showPage(1)
        model.showDeckMix = true
        await shot("decks_mix")
        model.showDeckMix = false
        try? await Task.sleep(nanoseconds: 600_000_000)

        // Automatic crossfader: it moves by itself and stops when switched off.
        if let auto = model.autoFader {
            auto.remember = false
            auto.setMode(.wave)
            auto.setBars(1)
            auto.setOn(true)
            let moved = await wait(15) { model.decks.autoOn && model.decks.crossfader > 0.6 && !model.decks.autoWhy.isEmpty }
            let why = model.decks.autoWhy
            await shot("decks_auto")
            auto.setOn(false)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let x = model.decks.crossfader
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            check("decks: the automatic crossfader moves and stops when switched off", moved && !model.decks.autoOn && model.decks.crossfader == x, "“\(why)”, stopped at \(String(format: "%.2f", x))")
            model.setCrossfader(0.3)
            _ = await wait(3) { model.decks.crossfader == 0.3 }
        }

        // 6. Save to the hub: mashups/<nombre>.json, and again without overwriting (_v2).
        let name = "decks test \(Int(Date().timeIntervalSince1970) % 100000)"
        model.savePlatos(name: name)
        let saved = await wait(30) { model.platosMessage?.hasPrefix("Saved") == true }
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
            detail = "\(rel): A \(m.a.session.hub), B \(m.b.session.hub), were playing \(m.a.playing.count)+\(m.b.playing.count), fingerprints \(refsOK ? "fine" : "WRONG")"
        }
        check("decks: mashup saved on the hub", saved && fileOK, detail)
        model.savePlatos(name: name)
        let saved2 = await wait(30) { model.platosMessage?.contains("_v2") == true }
        let m2 = (try? await api.manifest()) ?? [:]
        check("decks: saving again does not overwrite (_v2)", saved2 && m2[rel]?.sha256 == manifest[rel]?.sha256
              && m2["mashups/\(name)_v2.json".precomposedStringWithCanonicalMapping] != nil, model.platosMessage ?? "-")
        let listed = (try? await PlatosHub.list(api: api)) ?? []
        check("decks: the hub's list of deck mashups includes them", listed.contains { $0.rel == rel }, "\(listed.count) on the hub")

        // 7. Remove B and stop; reopen the mashup from its JSON.
        model.removeB()
        model.send(.stopAll)
        model.send(.setMute(track: 0, on: false))
        let removed = await wait(5) { model.decks.titleB == nil && model.otherState == nil && model.state?.title == nameA && model.state?.playing == false }
        check("decks: remove B", removed, "")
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
        check("decks: opening the mashup loads both decks and it plays again", opened && back && sounding
              && a?.tracks[0].mute == true && b?.tracks[1].volumeDb == -4 && a?.bpm == b?.bpm,
              "A “\(a?.title ?? "-")” \(a?.bpm ?? 0) BPM, B “\(b?.title ?? "-")” \(b?.bpm ?? 0) BPM; loaded \(back), playing \(sounding), mute A1 \(a?.tracks[0].mute == true), B2 \(b?.tracks[1].volumeDb ?? 0) dB; \(model.platosMessage ?? "")")
        model.send(.stopAll)
    }
}
