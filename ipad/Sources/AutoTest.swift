import AVFoundation
import Foundation
import LoopGridPadsUI
import LoopGridRemote
import Network

/// `-autotest`: pulsa con las mismas órdenes que los pads y los faders y comprueba que el
/// Mac responde. Escribe PASS/FAIL por la consola (`simctl launch --console`).
enum AutoTest {
    static func run(_ model: PadModel) {
        var steps: [(String, () -> Void, (RemoteState) -> Bool)] = []
        var results: [String] = []
        /// Segundos que puede tardar cada paso; los que esperan a la música (compases) van con más.
        var limit: [String: Double] = [:]
        func step(_ name: String, timeout: Double = 6, _ action: @escaping () -> Void, _ check: @escaping (RemoteState) -> Bool) {
            steps.append((name, action, check))
            if timeout != 6 { limit[name] = timeout }
        }
        step("volumen pista 1", { model.send(.setVolume(track: 0, db: -9)) }) { $0.tracks[0].volumeDb == -9 }
        step("mute pista 2", { model.send(.setMute(track: 1, on: true)) }) { $0.tracks[1].mute }
        step("quitar mute", { model.send(.setMute(track: 1, on: false)) }) { !$0.tracks[1].mute }
        step("lanzar escena 4", { model.send(.launchScene(scene: 3)) }) { s in
            s.playing && (0..<8).allSatisfy { t in s.slots[t][3].status != "ready" || s.tracks[t].playingSlot == 3 }
        }
        step("suena: medidores en marcha", {}) { _ in (model.metersModel.meters.peaksDb.max() ?? -60) > -50 }
        step("parar todo", { model.send(.stopAll) }) { !$0.playing }
        step("efecto: distorsión en el hueco 1 de la pista 2", { model.send(.param(target: "fx/1/0/kind", value: 4)) }) {
            $0.effects?[1][0].kind == 4
        }
        step("efecto: mando al 60 %", { model.send(.param(target: "fx/1/0/amount", value: 0.6)) }) {
            abs(($0.effects?[1][0].amount ?? 0) - 0.6) < 1e-9
        }
        step("efecto: de vuelta a filtro a cero", {
            model.send(.param(target: "fx/1/0/kind", value: 1)); model.send(.param(target: "fx/1/0/amount", value: 0))
        }) { $0.effects?[1][0].kind == 1 && $0.effects?[1][0].amount == 0 }
        step("volumen de vuelta", { model.send(.setVolume(track: 0, db: -6)) }) { $0.tracks[0].volumeDb == -6 }
        step("forma de onda en los clips", {}) { s in
            s.slots.flatMap { $0 }.filter { $0.status == "ready" }.allSatisfy { $0.waveBytes.count == 48 }
        }
        step("efecto: apagar sin perder el mando", {
            model.send(.param(target: "fx/2/1/amount", value: 0.4)); model.send(.param(target: "fx/2/1/on", value: 0))
        }) { $0.effects?[2][1].isOn == false && $0.effects?[2][1].amount == 0.4 }
        step("efecto: encender", { model.send(.param(target: "fx/2/1/on", value: 1)) }) { $0.effects?[2][1].isOn == true }
        step("efecto: de vuelta a cero", { model.send(.param(target: "fx/2/1/amount", value: 0)) }) { $0.effects?[2][1].amount == 0 }
        step("stutter: división 1/8", { model.send(.param(target: "stutter/div", value: 0.5)) }) { $0.stutterDivision == 0.5 }
        // Espera a soltar y parar de verdad: sin la marca, `!playing` se cumplía antes de arrancar
        // y el «parar todo» retrasado caía en los pasos siguientes (SELEC fallaba a ratos).
        var stutterReleased = false
        step("stutter: pulsar y soltar un pad", {
            model.send(.launchScene(scene: 0))
            model.send(.stutter(track: 0, scene: 0, on: true))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                model.send(.stutter(track: 0, scene: 0, on: false)); model.send(.stopAll)
                stutterReleased = true
            }
        }) { stutterReleased && !$0.playing }
        step("modo: reverse", { model.send(.param(target: "perform/mode", value: 1)) }) { $0.performMode == 1 }
        step("modo: reordenar 1-1-3-4", { model.send(.param(target: "perform/mode", value: 7)) }) { $0.performMode == 7 }
        step("modo: de vuelta a stutter", { model.send(.param(target: "perform/mode", value: 0)) }) { $0.performMode == 0 }
        step("stutter: de vuelta a 1/16", { model.send(.param(target: "stutter/div", value: 0.25)) }) { $0.stutterDivision == 0.25 }
        step("ordenar siempre por densidad", { model.send(.param(target: "session/autosort", value: 1)) }) { $0.autoSort == true }
        step("dejar de ordenar solo", { model.send(.param(target: "session/autosort", value: 0)) }) { $0.autoSort == false }
        // Casi iguales (≈): marcas coherentes y «cambiar por uno distinto» contesta (pone otro o dice por qué).
        step("casi iguales: marcas coherentes", {}) { s in
            s.slots.allSatisfy { col in col.enumerated().allSatisfy { i, c in
                c.nearDuplicateOf.map { $0 < i && c.status == "ready" && (c.nearDuplicatePct ?? 0) >= 50 } ?? true } }
        }
        step("casi iguales: cambiar por uno distinto contesta", timeout: 20, {
            guard let st = model.state else { return }
            var target: (Int, Int)?
            for (t, col) in st.slots.enumerated() {
                for (sc, c) in col.enumerated() where target == nil && c.status == "ready" && c.nearDuplicateOf != nil { target = (t, sc) }
            }
            if target == nil, let t = st.slots.firstIndex(where: { $0.contains { $0.status == "ready" } }),
               let sc = st.slots[t].firstIndex(where: { $0.status == "ready" }) { target = (t, sc) }
            if let (t, sc) = target { model.send(.param(target: "dupes/replace/\(t)/\(sc)", value: 1)) }
        }) { s in (s.dupesNotice ?? "").hasPrefix("Escena") || (s.dupesNotice ?? "").hasPrefix("No lo cambio") }
        steps += selectSteps(model)
        // Buscar en la librería y mapa por columna: solo en Autónomo (`LibraryViews.swift`).
        if model.localSession != nil {
            steps += librarySteps(model)
            // Preescuchar y poner un sample nuevo lo carga y lo estira: con la caché fría tarda más.
            limit["buscar: preescucha arranca"] = 15
            limit["buscar: poner el primero en una casilla vacía"] = 20
        }

        // SCRATCH: abrir la superficie con un clip, un gesto de dedo sintético y cerrar.
        var gestureDone = false
        step("scratch: elegir un clip", {
            let s = model.state
            let t = (0..<8).first { t in (0..<8).contains { s?.slots[t][$0].status == "ready" } } ?? 0
            let e = (0..<8).first { s?.slots[t][$0].status == "ready" } ?? 0
            model.openScratch(track: t, scene: e)
        }) { $0.scratch?.waveBytes.count == ScratchWave.points }
        step("scratch: un gesto de ida y vuelta", {
            let t0 = Date().timeIntervalSince1970
            for k in 0...24 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) / 60) {
                    let x = 300 + 200 * sin(Double(k) / 24 * 2 * .pi)
                    model.scratchPad.touch(x: x, y: 0.6, time: t0 + Double(k) / 60, perPoint: 0.0005, loop: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                model.scratchPad.lift(time: Date().timeIntervalSince1970)
                gestureDone = true
            }
        }) { $0.scratch != nil && gestureDone && !model.scratchPad.touching }
        step("scratch: cerrar", { model.closeScratch() }) { $0.scratch == nil && !model.showScratch }

        // AUTO (en Mando lo hace el Mac; en Autónomo, el iPad).
        step("AUTO: encender arranca", { model.send(.param(target: "auto/on", value: 1)) }) { $0.auto?.on == true && $0.playing }
        step("AUTO: más intensidad", { model.send(.param(target: "auto/nudge", value: 1)) }) { ($0.auto?.bias ?? 0) > 0 }
        step("AUTO: 5 estrellas", { model.send(.param(target: "auto/rate", value: 5)) }) { $0.auto?.stars == 5 }
        step("AUTO: apagar y parar", {
            model.send(.param(target: "auto/on", value: 0)); model.send(.stopAll)
        }) { $0.auto?.on == false && !$0.playing }

        // Página PADS.
        step("pads: el Mac manda los pads", { model.send(.param(target: "drums/open", value: 1)) }) {
            ($0.drums?.pads.count ?? 0) == 16 && $0.drums?.loading == false
        }
        step("pads: banco 808 Core Kit (o Sintético)", {
            let kits = model.state?.drums?.kits ?? []
            let i = kits.firstIndex(of: "808 Core Kit") ?? 0
            model.send(.param(target: "drums/kit", value: Double(i)))
        }) { s in
            let want = (s.drums?.kits.contains("808 Core Kit") ?? false) ? "808 Core Kit" : "Sintético"
            return s.drums?.kit == want && s.drums?.loading == false && (s.drums?.pads.filter { !$0.isEmpty }.count ?? 0) >= 8
        }
        step("pads: poner un paso", { model.send(.param(target: "drums/clear", value: 1)); model.send(.param(target: "drums/step/4/2", value: 1)) }) {
            $0.drums?.noteCount == 1 && (($0.drums?.steps[4] ?? 0) & 4) != 0
        }
        step("pads: grabar dos golpes", {
            // Después del stopAll que deja en cola la prueba del stutter (a los 0,5 s).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                model.send(.param(target: "drums/record", value: 1))
                model.send(.drumHit(pad: 0, velocity: 0.9, semis: 0))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { model.send(.drumHit(pad: 6, velocity: 0.9, semis: 0)) }
        }) { $0.drums?.recording == true && ($0.drums?.noteCount ?? 0) >= 3 }
        step("pads: parar de grabar y deshacer", {
            model.send(.param(target: "drums/record", value: 0)); model.send(.param(target: "drums/undo", value: 1))
        }) { $0.drums?.recording == false && $0.drums?.noteCount == 1 }
        step("pads: cuantizar 1/8 y swing 50 %", {
            model.send(.param(target: "drums/quantize", value: 0.5)); model.send(.param(target: "drums/swing", value: 0.5))
        }) { $0.drums?.quantize == 0.5 && $0.drums?.swing == 0.5 }
        // Lección 3 al tempo de la lección y sin subida (v33: de serie va al de la sesión y empieza al 65 %).
        step("pads: lección 3 a su tempo", {
            model.send(.param(target: "drums/tempo", value: 1)); model.send(.param(target: "drums/ramp", value: 0))
            model.send(.param(target: "drums/lesson", value: 3))
        }) { $0.drums?.lesson == 3 && $0.drums?.stats != nil && $0.bpm == 100 && $0.drums?.coach?.ramp == false }
        step("pads: con subida empieza al 65 %", { model.send(.param(target: "drums/ramp", value: 1)) }) {
            $0.drums?.lesson == 3 && $0.bpm == 65 && $0.drums?.coach?.target == 100 && $0.drums?.coach?.bpm == 65
        }
        step("pads: lecciones por niveles con dedos", {}) { s in
            guard let d = s.drums, let l = d.currentLesson else { return false }
            let f = DrumCatalog.fingering(l, names: d.pads)
            return DrumCatalog.lessons.count >= 25 && !f.isEmpty && Set(l.notes.map { $0.pad(names: d.pads) }).allSatisfy { f[$0] != nil }
        }
        step("pads: escuchar la lección", { model.send(.param(target: "drums/listen", value: 1)) }) { $0.drums?.lessonListen == true }
        step("pads: suenan (luces de los pads)", {}) { _ in model.padsLive.lights.contains { $0.count > 0 } }
        step("pads: fuera lección, borrar y parar", {
            model.send(.param(target: "drums/lesson", value: 0)); model.send(.param(target: "drums/clear", value: 1))
            model.send(.param(target: "drums/swing", value: 0)); model.send(.param(target: "drums/quantize", value: 0.25))
            model.send(.param(target: "drums/metronome", value: 0)); model.send(.stopAll)
        }) { $0.drums?.lesson == nil && $0.drums?.noteCount == 0 && !$0.playing }

        // «¿Y ahora?»: las sugerencias las calcula quien suena (el Mac o el iPad).
        var shown: [Int] = []
        var applied: RemoteSuggestions.Card?
        step("sugerencias: llegan 2 o 3", {}) { s in
            shown = s.suggestions?.cards.map(\.id) ?? []
            return (2...3).contains(shown.count)
        }
        step("sugerencias: «¿y ahora?» trae otras", { model.send(RemoteSuggestions.more) }) { s in
            let ids = s.suggestions?.cards.map(\.id) ?? []
            return !ids.isEmpty && Set(ids).isDisjoint(with: shown)
        }
        step("sugerencias: un toque aplica la primera", {
            applied = model.state?.suggestions?.cards.first
            if let c = applied { model.send(RemoteSuggestions.apply(c.id)) }
        }) { s in
            guard let c = applied else { return false }
            let t = s.tracks[c.track]
            return c.kind == "quita" ? (t.playingSlot == nil || t.queuedSlot == -1) : (t.playingSlot != nil || (t.queuedSlot ?? -1) >= 0)
        }
        step("sugerencias: parar", { model.send(.stopAll) }) { !$0.playing }
        // PAISAJES: llegan en el estado; aplicar una sugerencia con algo sonando guarda lo de antes
        // y lo que sale; lanzar uno deja sonando justo sus clips; estrella a mano; la página se abre.
        // En Autónomo los paisajes se guardan en el iPad entre ejecuciones: la prueba empieza de cero,
        // si no el primero es de una pasada anterior y el camino puede salir vacío.
        if let local = model.localSession { DispatchQueue.main.async { local.scapes.replaceForTesting(scapes: [], moves: []) } }
        var scapesBefore = 0
        step("paisajes: llegan en el estado y las sugerencias traen su porqué", {}) { s in
            scapesBefore = s.landscapes?.scapes.count ?? 0
            return s.landscapes != nil && (s.suggestions?.cards ?? []).contains { !($0.detail ?? []).isEmpty }
        }
        step("paisajes: aplicar una sugerencia guarda lo de antes y lo que sale", timeout: 25, {
            model.send(.launchScene(scene: 0))
            // Más de un compás sonando antes de aplicar.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) {
                if let c = model.state?.suggestions?.cards.first { model.send(RemoteSuggestions.apply(c.id)) }
            }
        }) { ($0.landscapes?.scapes.count ?? 0) >= scapesBefore + 2 && $0.landscapes?.sounding == true }
        var firstScape: RemoteLandscapes.Scape?
        step("paisajes: lanzar el primero deja sonando justo sus clips", {
            firstScape = model.state?.landscapes?.scapes.first
            if let f = firstScape { model.send(RemoteLandscapes.launch(f.id)) }
        }) { s in
            guard let f = firstScape else { return false }
            return s.landscapes?.current == f.id && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (f.scenes[$0] >= 0 ? f.scenes[$0] : nil) }
        }
        step("paisajes: estrella a mano", { if let f = firstScape { model.send(RemoteLandscapes.star(f.id)) } }) { s in
            firstScape.flatMap { s.landscapes?.scape($0.id)?.isFavorite } == true
        }
        // TRAVESÍA: del primer paisaje al último, a 1 compás por paso, con fundido. El camino lo busca
        // y lo toca el motor (el iPad en Autónomo, el Mac en Mando).
        var travelTo: Int?
        step("travesía: elegir origen y destino trae el camino con su ‡", {
            let list = model.state?.landscapes?.scapes ?? []
            travelTo = list.last?.id
            if let a = list.first, let b = list.last {
                model.send(RemoteTravel.bars(1))
                model.send(RemoteTravel.interp(.fade))
                model.send(RemoteTravel.intensity(0))
                model.send(RemoteTravel.from(a.id))
                model.send(RemoteTravel.to(b.id))
            }
        }) { s in
            guard let t = s.landscapes?.travel, let to = travelTo else { return false }
            return t.to == to && t.steps.count >= 2 && t.barrier != nil && t.searching != true
                && (t.barrierScore ?? -1) >= (t.direct ?? 101)
        }
        step("travesía: arranca", { model.send(RemoteTravel.start) }) { $0.landscapes?.travel?.playing == true && $0.playing }
        step("travesía: avanza", timeout: 15, {}) { s in
            guard let t = s.landscapes?.travel else { return false }
            return t.progress > 0.2 || !t.playing
        }
        step("travesía: llega y deja sonando justo B", timeout: 30, {}) { s in
            guard let t = s.landscapes?.travel, !t.playing, let to = travelTo, let b = s.landscapes?.scape(to) else { return false }
            return s.landscapes?.current == to && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (b.scenes[$0] >= 0 ? b.scenes[$0] : nil) }
        }
        var stopSent = false
        step("travesía: arrancar y parar a mitad", {
            if let a = model.state?.landscapes?.scapes.first { model.send(RemoteTravel.to(a.id)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.send(RemoteTravel.start) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.send(RemoteTravel.stop); stopSent = true }
        }) { s in
            guard stopSent, let t = s.landscapes?.travel else { return false }
            return !t.playing && t.to == model.state?.landscapes?.scapes.first?.id
        }
        // MORPHING: del primero al último con fundido cruzado (el motor decide si es un solo fundido o
        // una travesía); el crossfader a mano a la mitad y, soltado en A, vuelve a A; luego hasta B solo.
        var morphFrom: Int?, morphTo: Int?
        step("morphing: el motor lo sabe hacer y arranca con el crossfader", timeout: 15, {
            let list = model.state?.landscapes?.scapes ?? []
            morphFrom = list.first?.id
            morphTo = list.last?.id
            if let a = morphFrom { model.send(RemoteLandscapes.launch(a)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if let b = morphTo { model.send(RemoteLandscapes.morph(b)) } }
        }) { s in
            guard let t = s.landscapes?.travel, s.landscapes?.canMorph == true else { return false }
            return t.playing && t.fader != nil && t.to == morphTo
        }
        step("morphing: la posición llega en los medidores", timeout: 8, {}) { _ in model.metersModel.meters.morph != nil }
        step("morphing: crossfader a mano", {
            model.send(RemoteTravel.fader(0.5))
        }) { $0.landscapes?.travel?.hand == true }
        step("morphing: soltado en A, vuelve a A", timeout: 10, {
            model.send(RemoteTravel.fader(0)); model.send(RemoteTravel.release)
        }) { s in
            guard let a = morphFrom, let sa = s.landscapes?.scape(a), s.landscapes?.travel?.playing != true else { return false }
            return s.landscapes?.current == a && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (sa.scenes[$0] >= 0 ? sa.scenes[$0] : nil) }
        }
        step("morphing: solo, llega a B", timeout: 40, { if let b = morphTo { model.send(RemoteLandscapes.morph(b)) } }) { s in
            guard let b = morphTo, let sb = s.landscapes?.scape(b), s.landscapes?.travel?.playing != true else { return false }
            return s.landscapes?.current == b && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (sb.scenes[$0] >= 0 ? sb.scenes[$0] : nil) }
        }
        step("paisajes: la página se abre y se cierra", { model.scapesPage = true }) { _ in model.scapesPage && !model.drumsPage }
        step("paisajes: parar y volver a CLIPS", { model.scapesPage = false; model.send(.stopAll) }) { !$0.playing && model.gridPage }
        // Trozos por ataques (v33): armar un clip de la parrilla, activar y reconstruirlo.
        func firstReady(_ s: RemoteState) -> (Int, Int)? {
            for t in 0..<8 { for sc in 0..<8 where s.slots[t][sc].status == "ready" { return (t, sc) } }
            return nil
        }
        step("trozos: armar un clip", {
            if let s = model.state, let (t, sc) = firstReady(s) { model.send(.param(target: "drums/arm/\(t)/\(sc)", value: 1)) }
        }) { s in
            guard let (t, sc) = firstReady(s) else { return false }
            return s.drums?.slices?.armed == [t, sc] && s.drums?.slices?.armedName != nil
        }
        step("trozos: TROCEAR lleva sus trozos a los pads", { model.send(.param(target: "drums/slicearmed", value: 1)) }) { s in
            guard let d = s.drums, let sl = d.slices, let (t, sc) = firstReady(s) else { return false }
            return d.kit.hasPrefix("Trozos: ") && !d.loading && sl.armed == nil && sl.source == [t, sc]
                && sl.waves.filter { !$0.isEmpty }.count >= 2 && sl.starts.filter { $0 >= 0 }.count >= 2
        }
        step("trozos: lección de reconstruir", { model.send(.param(target: "drums/lesson", value: 100)) }) {
            $0.drums?.lesson == 100 && $0.drums?.currentLesson?.padNotes.isEmpty == false
        }
        step("trozos: fuera lección, banco de antes y tempo de serie", {
            model.send(.param(target: "drums/lesson", value: 0)); model.send(.stopAll)
            model.send(.param(target: "drums/tempo", value: 0))
            let kits = model.state?.drums?.kits ?? []
            model.send(.param(target: "drums/kit", value: Double(kits.firstIndex(of: "808 Core Kit") ?? 0)))
        }) { $0.drums?.lesson == nil && $0.drums?.kit.hasPrefix("Trozos") == false && $0.drums?.coach?.tempoMode == 0 && !$0.playing }

        // SEGUIR (solo Autónomo): audio sintético a 123 BPM en lugar del micro.
        if model.mode == .standalone {
            var bpmBefore = 120.0
            step("seguir: escucha (audio inyectado a 123 BPM)", {
                bpmBefore = model.state?.bpm ?? 120
                model.follow.startInjected(LocalEngine.testBeat(bpm: 123, seconds: 30), rate: 48000, mode: .tempo)
            }) { _ in model.follow.mode == .tempo }
            step("seguir: oye un tempo", {}) { _ in model.follow.status.bpm > 0 }
            step("seguir: engancha 123", {}) { _ in
                let s = model.follow.status
                return !s.lost && s.confidence >= 0.5 && abs(s.bpm - 123) < 1
            }
            step("seguir: la sesión pasa a 123", {}) { abs($0.bpm - 123) < 0.6 }
            step("seguir: apagar y tempo de antes", {
                model.follow.set(.off)
                model.send(.setBpm(bpmBefore))
            }) { model.follow.mode == .off && $0.bpm == bpmBefore }

            // ● REC (`Recordings.swift`): 4 s con la escena 1 sonando (la salida está muda en la
            // prueba, pero se graba antes del volumen de salida). WAV de ~4 s, no silencio.
            var recURL: URL?
            var recInfo: (seconds: Double, rms: Double)?
            step("grabar: 4 s con algo sonando", timeout: 15, {
                model.send(.launchScene(scene: 0))
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    _ = Recorder.shared.start()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        recURL = Recorder.shared.stop()
                        if let u = recURL { recInfo = Recordings.measure(u, rms: true) }
                        print("GRABAR \(recURL?.lastPathComponent ?? "-"): \(recInfo.map { String(format: "%.2f s, RMS %.4f", $0.seconds, $0.rms) } ?? "no se lee")")
                    }
                }
            }) { _ in recURL != nil && recInfo != nil }
            step("grabar: el WAV existe, dura ~4 s y no es silencio", {}) { _ in
                guard let u = recURL, let i = recInfo, let f = try? AVAudioFile(forReading: u) else { return false }
                let bits = (f.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int) ?? 0
                return FileManager.default.fileExists(atPath: u.path) && abs(i.seconds - 4) < 0.35 && i.rms > 0.003 && bits == 24
                    && u.deletingLastPathComponent().standardizedFileURL == Recordings.dir.standardizedFileURL
                    && !Recorder.shared.isRecording
            }
            step("grabar: en la lista y apuntada para subir", { model.send(.stopAll) }) { s in
                guard let u = recURL else { return false }
                return !s.playing && Recordings.list().contains { $0.name == u.lastPathComponent }
                    && HubLocal.load().recordings[u.lastPathComponent] != nil
            }
            step("grabar: borrar la copia local", { if let u = recURL { Recordings.delete(u.lastPathComponent) } }) { _ in
                guard let u = recURL else { return false }
                return !FileManager.default.fileExists(atPath: u.path) && !Recordings.list().contains { $0.name == u.lastPathComponent }
            }
        }

        // AYUDA (`HelpContent.swift`, `HelpViews.swift`): todos los temas y A+ / A− cambian la letra.
        var helpOK = false
        step("ayuda: 15 temas o más y A+ agranda la letra", {
            let before = UserDefaults.standard.object(forKey: HelpScale.key)
            UserDefaults.standard.set(1.0, forKey: HelpScale.key)
            let up = HelpScale.change(by: 1), down = HelpScale.change(by: -1)
            if let before { UserDefaults.standard.set(before, forKey: HelpScale.key) } else { UserDefaults.standard.removeObject(forKey: HelpScale.key) }
            let ids = HelpContent.topics.map(\.id)
            helpOK = ids.count >= 15 && Set(ids).count == ids.count && HelpContent.topics.allSatisfy { !$0.lines.isEmpty }
                && up > 1.0 && down == 1.0
        }) { _ in helpOK }

        // TAMAÑO DE LETRA (`TextScale.swift`, `TextScaleViews.swift`): `-textScale` se aplica al
        // arrancar; A+ guarda la escala y la letra que piden las vistas sale más grande de verdad
        // (se mide un texto dibujado). Luego todo vuelve a como estaba.
        var textOK = false
        step("letra: -textScale al arrancar, A+ se guarda y agranda el texto", {
            let t = LGTextScale.shared
            let key = LGTextScale.key
            let domain = Bundle.main.bundleIdentifier ?? ""
            let saved = UserDefaults.standard.persistentDomain(forName: domain)?[key]
            let before = t.user
            var argOK = true
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-textScale"), i + 1 < args.count, let v = Double(args[i + 1]) {
                argOK = t.user == LGTextScale.clamp(v)
            }
            func width() -> CGFloat { MainActor.assumeIsolated { TextScaleProbe.width() } }
            t.set(1)
            let w1 = width()
            let up = t.change(by: 1)
            let stored = UserDefaults.standard.persistentDomain(forName: domain)?[key] as? Double
            t.set(1.5)
            let w15 = width()
            t.set(9) // fuera del margen: se queda en 200 %
            let top = t.user
            t.set(before)
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            textOK = argOK && up == 1.1 && stored == 1.1 && top == 2.0 && w1 > 0 && abs(w15 / w1 - 1.5) < 0.12
            if !textOK { print("AUTOTEST letra: arg \(argOK) A+ \(up) guardado \(stored ?? -1) tope \(top) ancho \(w1) → \(w15)") }
        }) { _ in textOK }

        func next(_ i: Int, deadline: Date) {
            guard i < steps.count else {
                let failed = results.filter { $0.hasPrefix("FAIL") }.count
                print("AUTOTEST \(steps.count - failed)/\(steps.count)\n" + results.joined(separator: "\n"))
                return
            }
            let (name, _, check) = steps[i]
            if let s = model.state, check(s) {
                results.append("PASS \(name) \(Int(Date().timeIntervalSince(deadline.addingTimeInterval(-(limit[name] ?? 6))) * 1000)) ms")
                start(i + 1)
            } else if Date() > deadline {
                results.append("FAIL \(name)")
                start(i + 1)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { next(i, deadline: deadline) }
            }
        }
        func start(_ i: Int) {
            guard i < steps.count else { next(i, deadline: Date()); return }
            steps[i].1()
            next(i, deadline: Date().addingTimeInterval(limit[steps[i].0] ?? 6))
        }
        func waitReady() {
            if model.connected, let s = model.state, !s.slots.flatMap({ $0 }).contains(where: { $0.status == "loading" }) {
                start(0)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitReady() }
            }
        }
        waitReady()
    }

    /// `-autotest-standalone -host H -port P`: copia del Mac de prueba, abre la primera sesión
    /// copiada en el iPad (sin sonar) y hace las mismas pruebas que en modo Mando.
    static func runStandalone(_ model: PadModel, host: String, port: Int) {
        let t0 = Date()
        model.sync(from: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(port))), name: "Mac de prueba")
        func waitSync() {
            let msg = model.syncMessage ?? ""
            if msg.hasPrefix("Copiadas") {
                print("SYNC PASS \(Int(Date().timeIntervalSince(t0) * 1000)) ms: \(msg); sesiones \(model.localSessions)")
                guard let first = model.localSessions.first else { print("AUTOTEST 0/1\nFAIL sin sesiones"); return }
                let t1 = Date()
                model.playLocal(first, silent: true)
                func waitLoaded() {
                    if model.connected, let s = model.state, !s.slots.flatMap({ $0 }).contains(where: { $0.status == "loading" }) {
                        let ready = s.slots.flatMap { $0 }.filter { $0.status == "ready" }.count
                        print("CARGA iPad: \(ready) clips listos en \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
                        run(model)
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitLoaded() }
                    }
                }
                waitLoaded()
            } else if msg.hasPrefix("No se pudo") {
                print("AUTOTEST 0/1\nFAIL sync: \(msg)")
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitSync() }
            }
        }
        waitSync()
    }
}
