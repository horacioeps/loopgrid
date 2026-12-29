import AVFoundation
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import Network

/// `-autotest`: presses using the same commands as the pads and faders and checks that the
/// Mac responds. Writes PASS/FAIL to the console (`simctl launch --console`).
enum AutoTest {
    static func run(_ model: PadModel) {
        var steps: [(String, () -> Void, (RemoteState) -> Bool)] = []
        var results: [String] = []
        /// Seconds each step may take; those waiting for the music (bars) get more.
        var limit: [String: Double] = [:]
        var seenClone = false
        func step(_ name: String, timeout: Double = 6, _ action: @escaping () -> Void, _ check: @escaping (RemoteState) -> Bool) {
            steps.append((name, action, check))
            if timeout != 6 { limit[name] = timeout }
        }
        /// How long `n` bars last at the current tempo.
        func bars(_ n: Double) -> Double { n * 240 / max(40, model.state?.bpm ?? 120) }
        step("volume track 1", { model.send(.setVolume(track: 0, db: -9)) }) { $0.tracks[0].volumeDb == -9 }
        step("mute track 2", { model.send(.setMute(track: 1, on: true)) }) { $0.tracks[1].mute }
        step("unmute", { model.send(.setMute(track: 1, on: false)) }) { !$0.tracks[1].mute }
        step("launch scene 4", { model.send(.launchScene(scene: 3)) }) { s in
            s.playing && (0..<8).allSatisfy { t in s.slots[t][3].status != "ready" || s.tracks[t].playingSlot == 3 }
        }
        step("it plays: meters running", {}) { _ in (model.metersModel.meters.peaksDb.max() ?? -60) > -50 }
        step("stop all", { model.send(.stopAll) }) { !$0.playing }
        step("effect: distortion in slot 1 of track 2", { model.send(.param(target: "fx/1/0/kind", value: 4)) }) {
            $0.effects?[1][0].kind == 4
        }
        step("effect: knob at 60%", { model.send(.param(target: "fx/1/0/amount", value: 0.6)) }) {
            abs(($0.effects?[1][0].amount ?? 0) - 0.6) < 1e-9
        }
        step("effect: back to filter at zero", {
            model.send(.param(target: "fx/1/0/kind", value: 1)); model.send(.param(target: "fx/1/0/amount", value: 0))
        }) { $0.effects?[1][0].kind == 1 && $0.effects?[1][0].amount == 0 }
        step("volume back", { model.send(.setVolume(track: 0, db: -6)) }) { $0.tracks[0].volumeDb == -6 }
        step("waveform on the clips", {}) { s in
            s.slots.flatMap { $0 }.filter { $0.status == "ready" }.allSatisfy { $0.waveBytes.count == 48 }
        }
        step("effect: turn off without losing the knob", {
            model.send(.param(target: "fx/2/1/amount", value: 0.4)); model.send(.param(target: "fx/2/1/on", value: 0))
        }) { $0.effects?[2][1].isOn == false && $0.effects?[2][1].amount == 0.4 }
        step("effect: turn on", { model.send(.param(target: "fx/2/1/on", value: 1)) }) { $0.effects?[2][1].isOn == true }
        step("effect: back to zero", { model.send(.param(target: "fx/2/1/amount", value: 0)) }) { $0.effects?[2][1].amount == 0 }
        step("2D surface: FX opens it with the first two effects", {
            for (slot, k) in [1, 2, 3].enumerated() { model.send(.param(target: "fx/2/\(slot)/kind", value: Double(k))) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = model.openXY(2) }
        }) { _ in model.showXY && model.fxPad(2) == FXPad(x: .init(track: 2, slot: 0), y: .init(track: 2, slot: 1)) }
        let pair = FXPad(x: .init(track: 2, slot: 2), y: .init(track: 1, slot: 0))
        step("2D surface: the pair chosen is remembered", { model.setFXPad(2, pair); model.showXY = false }) {
            ($0.fxPads == nil || $0.fxPads?[2] == pair) && model.fxPad(2) == pair && model.fxPad(3) != pair
        }
        step("2D surface: FX opens it again with that pair", {
            // The surface has to finish closing first: opening it halfway, iOS discards it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { _ = model.openXY(2) }
        }) { _ in model.showXY && model.xyTrack == 2 && model.fxPad(2) == pair }
        step("2D surface: closed, back to the default pair", {
            model.showXY = false
            model.send(.param(target: "fx/2/xy", value: -1))
        }) { !model.showXY && ($0.fxPads == nil || $0.fxPads?[2] == nil) }
        step("stutter: 1/8 division", { model.send(.param(target: "stutter/div", value: 0.5)) }) { $0.stutterDivision == 0.5 }
        // Wait until really released and stopped: without the mark, `!playing` was met before starting
        // and the delayed “stop all” fell on the following steps (SELECT failed now and then).
        var stutterReleased = false
        step("stutter: press and release a pad", {
            model.send(.launchScene(scene: 0))
            model.send(.stutter(track: 0, scene: 0, on: true))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                model.send(.stutter(track: 0, scene: 0, on: false)); model.send(.stopAll)
                stutterReleased = true
            }
        }) { stutterReleased && !$0.playing }
        step("mode: reverse", { model.send(.param(target: "perform/mode", value: 1)) }) { $0.performMode == 1 }
        step("mode: reorder 1-1-3-4", { model.send(.param(target: "perform/mode", value: 7)) }) { $0.performMode == 7 }
        step("mode: back to stutter", { model.send(.param(target: "perform/mode", value: 0)) }) { $0.performMode == 0 }
        step("stutter: back to 1/16", { model.send(.param(target: "stutter/div", value: 0.25)) }) { $0.stutterDivision == 0.25 }
        step("always sort by density", { model.send(.param(target: "session/autosort", value: 1)) }) { $0.autoSort == true }
        step("stop sorting automatically", { model.send(.param(target: "session/autosort", value: 0)) }) { $0.autoSort == false }
        // Near duplicates (≈): consistent marks and “swap for a different one” answers (swaps or says why).
        step("near duplicates: consistent marks", {}) { s in
            s.slots.allSatisfy { col in col.enumerated().allSatisfy { i, c in
                c.nearDuplicateOf.map { $0 < i && c.status == "ready" && (c.nearDuplicatePct ?? 0) >= 50 } ?? true } }
        }
        step("near duplicates: swap for a different one answers", timeout: 20, {
            guard let st = model.state else { return }
            var target: (Int, Int)?
            for (t, col) in st.slots.enumerated() {
                for (sc, c) in col.enumerated() where target == nil && c.status == "ready" && c.nearDuplicateOf != nil { target = (t, sc) }
            }
            if target == nil, let t = st.slots.firstIndex(where: { $0.contains { $0.status == "ready" } }),
               let sc = st.slots[t].firstIndex(where: { $0.status == "ready" }) { target = (t, sc) }
            if let (t, sc) = target { model.send(.param(target: "dupes/replace/\(t)/\(sc)", value: 1)) }
        }) { s in (s.dupesNotice ?? "").hasPrefix("Scene") || (s.dupesNotice ?? "").hasPrefix("Not changed") }
        steps += selectSteps(model)
        // Search the library and map by column: only in Standalone (`LibraryViews.swift`).
        if model.localSession != nil {
            steps += librarySteps(model)
            // Previewing and placing a new sample loads and stretches it: with a cold cache it takes longer.
            limit["search: the index is up to date"] = 90
            limit["search: preview starts"] = 15
            limit["search: put the first one in an empty cell"] = 45
        }

        // SCRATCH: open the surface with a clip, a synthetic finger gesture and close.
        var gestureDone = false
        step("scratch: pick a clip", {
            let s = model.state
            let t = (0..<8).first { t in (0..<8).contains { s?.slots[t][$0].status == "ready" } } ?? 0
            let e = (0..<8).first { s?.slots[t][$0].status == "ready" } ?? 0
            model.openScratch(track: t, scene: e)
        }) { $0.scratch?.waveBytes.count == ScratchWave.points }
        step("scratch: a back-and-forth gesture", {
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
        step("scratch: close", { model.closeScratch() }) { $0.scratch == nil && !model.showScratch }

        // AUTO (in Remote the Mac does it; in Standalone, the iPad).
        step("AUTO: turning it on starts playing", { model.send(.param(target: "auto/on", value: 1)) }) { $0.auto?.on == true && $0.playing }
        step("AUTO: more intensity", { model.send(.param(target: "auto/nudge", value: 1)) }) { ($0.auto?.bias ?? 0) > 0 }
        step("AUTO: 5 stars", { model.send(.param(target: "auto/rate", value: 5)) }) { $0.auto?.stars == 5 }
        step("AUTO: turn off and stop", {
            model.send(.param(target: "auto/on", value: 0)); model.send(.stopAll)
        }) { $0.auto?.on == false && !$0.playing }

        // PADS page.
        step("pads: the Mac sends the pads", { model.send(.param(target: "drums/open", value: 1)) }) {
            ($0.drums?.pads.count ?? 0) == 16 && $0.drums?.loading == false
        }
        step("pads: 808 Core Kit (or Synthetic)", {
            let kits = model.state?.drums?.kits ?? []
            let i = kits.firstIndex(of: "808 Core Kit") ?? 0
            model.send(.param(target: "drums/kit", value: Double(i)))
        }) { s in
            let want = (s.drums?.kits.contains("808 Core Kit") ?? false) ? "808 Core Kit" : "Synthetic"
            return s.drums?.kit == want && s.drums?.loading == false && (s.drums?.pads.filter { !$0.isEmpty }.count ?? 0) >= 8
        }
        step("pads: add a step", { model.send(.param(target: "drums/clear", value: 1)); model.send(.param(target: "drums/step/4/2", value: 1)) }) {
            $0.drums?.noteCount == 1 && (($0.drums?.steps[4] ?? 0) & 4) != 0
        }
        step("pads: record two hits", {
            // After the stopAll that the stutter test leaves queued (at 0.5 s).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                model.send(.param(target: "drums/record", value: 1))
                model.send(.drumHit(pad: 0, velocity: 0.9, semis: 0))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { model.send(.drumHit(pad: 6, velocity: 0.9, semis: 0)) }
        }) { $0.drums?.recording == true && ($0.drums?.noteCount ?? 0) >= 3 }
        step("pads: stop recording and undo", {
            model.send(.param(target: "drums/record", value: 0)); model.send(.param(target: "drums/undo", value: 1))
        }) { $0.drums?.recording == false && $0.drums?.noteCount == 1 }
        step("pads: quantize 1/8 and swing 50%", {
            model.send(.param(target: "drums/quantize", value: 0.5)); model.send(.param(target: "drums/swing", value: 0.5))
        }) { $0.drums?.quantize == 0.5 && $0.drums?.swing == 0.5 }
        // Lesson 3 at lesson tempo, with no ramp (v33: by default it uses the session's, starting at 65 %).
        step("pads: lesson 3 at its tempo", {
            model.send(.param(target: "drums/tempo", value: 1)); model.send(.param(target: "drums/ramp", value: 0))
            model.send(.param(target: "drums/lesson", value: 3))
        }) { $0.drums?.lesson == 3 && $0.drums?.stats != nil && $0.bpm == 100 && $0.drums?.coach?.ramp == false }
        step("pads: with the ramp it starts at 65%", { model.send(.param(target: "drums/ramp", value: 1)) }) {
            $0.drums?.lesson == 3 && $0.bpm == 65 && $0.drums?.coach?.target == 100 && $0.drums?.coach?.bpm == 65
        }
        step("pads: lessons by level with fingers", {}) { s in
            guard let d = s.drums, let l = d.currentLesson else { return false }
            let f = DrumCatalog.fingering(l, names: d.pads)
            return DrumCatalog.lessons.count >= 25 && !f.isEmpty && Set(l.notes.map { $0.pad(names: d.pads) }).allSatisfy { f[$0] != nil }
        }
        step("pads: listen to the lesson", { model.send(.param(target: "drums/listen", value: 1)) }) { $0.drums?.lessonListen == true }
        step("pads: they play (pad lights)", {}) { _ in model.padsLive.lights.contains { $0.count > 0 } }
        step("pads: leave the lesson, clear and stop", {
            model.send(.param(target: "drums/lesson", value: 0)); model.send(.param(target: "drums/clear", value: 1))
            model.send(.param(target: "drums/swing", value: 0)); model.send(.param(target: "drums/quantize", value: 0.25))
            model.send(.param(target: "drums/metronome", value: 0)); model.send(.stopAll)
        }) { $0.drums?.lesson == nil && $0.drums?.noteCount == 0 && !$0.playing }

        // “What next?”: the suggestions are computed by whoever plays (the Mac or the iPad).
        var shown: [Int] = []
        var applied: RemoteSuggestions.Card?
        step("suggestions: 2 or 3 arrive", {}) { s in
            shown = s.suggestions?.cards.map(\.id) ?? []
            return (2...3).contains(shown.count)
        }
        step("suggestions: “What next?” brings others", { model.send(RemoteSuggestions.more) }) { s in
            let ids = s.suggestions?.cards.map(\.id) ?? []
            return !ids.isEmpty && Set(ids).isDisjoint(with: shown)
        }
        step("suggestions: one tap applies the first", {
            applied = model.state?.suggestions?.cards.first
            if let c = applied { model.send(RemoteSuggestions.apply(c.id)) }
        }) { s in
            guard let c = applied else { return false }
            let t = s.tracks[c.track]
            return c.kind == "quita" ? (t.playingSlot == nil || t.queuedSlot == -1) : (t.playingSlot != nil || (t.queuedSlot ?? -1) >= 0)
        }
        step("suggestions: stop", { model.send(.stopAll) }) { !$0.playing }
        // LANDSCAPES: they arrive in the state; applying a suggestion with something playing saves what
        // was there and what comes out; launching one leaves just its clips playing; star by hand; page opens.
        // In Standalone landscapes are kept on the iPad between runs: the test starts from scratch,
        // otherwise the first one is from an earlier pass and the path may come out empty.
        if let local = model.localSession { DispatchQueue.main.async { local.scapes.replaceForTesting(scapes: [], moves: []) } }
        // Headphones: a column and a single clip.
        step("headphones: column 2 goes only there", { model.send(.param(target: "phones/1", value: 1)) }) { $0.phones?[1] == true }
        step("headphones: and comes back", { model.send(.param(target: "phones/1", value: 0)) }) { $0.phones?.contains(true) == false }
        var heard: [Int]?
        step("headphones: listen to one clip without launching it", {
            guard let s = model.state else { return }
            for t in 0..<8 { for sc in 0..<8 where heard == nil && s.slots[t][sc].status == "ready" && s.tracks[t].playingSlot != sc { heard = [t, sc] } }
            if let h = heard { model.send(.param(target: "clip/\(h[0])/\(h[1])/listen", value: 1)) }
        }) { s in heard != nil && s.listening == heard && s.tracks[heard![0]].playingSlot != heard![1] }
        step("headphones: stop listening", { if let h = heard { model.send(.param(target: "clip/\(h[0])/\(h[1])/listen", value: 0)) } }) { $0.listening == nil }
        if model.mode == .standalone {
            var served = 0
            step("headphones: the split cable takes the output and leaves it", {
                PhonesSettings.split = true
                model.localEngine?.applyPhones()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    served = model.localEngine?.host?.isSplit == true ? 1 : 0
                    PhonesSettings.split = false
                    model.localEngine?.applyPhones()
                }
            }) { _ in served == 1 && model.localEngine?.host?.isSplit == false }
            step("landscapes: a new song brings its ready-made ones", timeout: 30, {}) { ($0.landscapes?.scapes.filter { $0.title != nil }.count ?? 0) >= 4 }
        } else {
            // Clones are made by the Mac that plays; the test server keeps them in a temporary folder.
            var target: (Int, Int)?
            step("clones: the Mac makes them for the iPad", timeout: 90, {
                guard let s = model.state else { return }
                for t in 0..<8 { for sc in 0..<8 where target == nil && s.slots[t][sc].clone == "can" { target = (t, sc) } }
                if let (t, sc) = target { model.send(.param(target: "clip/\(t)/\(sc)/clone", value: 1)) }
            }) { s in target.map { s.slots[$0.0][$0.1].variants?.count == 4 && s.slots[$0.0][$0.1].variant == 0 } == true }
            step("clones: change to the second and back to the real one", timeout: 20, {
                guard let (t, sc) = target else { return }
                model.send(.param(target: "clip/\(t)/\(sc)/variant", value: 2))
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    if model.state?.slots[t][sc].variant == 2 { model.send(.param(target: "clip/\(t)/\(sc)/variant", value: 0)) } else { target = nil }
                }
            }) { s in
                guard let (t, sc) = target, s.slots[t][sc].variant == 2 || seenClone else { return false }
                if s.slots[t][sc].variant == 2 { seenClone = true }
                return seenClone && s.slots[t][sc].variant == 0
            }
        }
        step("landscapes: they arrive in the state and the suggestions bring their reason", {}) { s in
            return s.landscapes != nil && (s.suggestions?.cards ?? []).contains { !($0.detail ?? []).isEmpty }
        }
        step("landscapes: applying a suggestion saves what was before and what comes out", timeout: 25, {
            model.send(.launchScene(scene: 0))
            // More than one bar playing before applying.
            // With the session tempo: at 77 BPM one bar is 3.1 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + bars(1.5)) {
                if let c = model.state?.suggestions?.cards.first { model.send(RemoteSuggestions.apply(c.id)) }
            }
        }) { s in
            // By what they contain, not how many: they may already have been saved (prepared or earlier pass).
            guard let l = s.landscapes, let now = l.current else { return false }
            let first = l.scapes.first { sc in (0..<8).allSatisfy { sc.scenes[$0] == (s.slots[$0][0].status == "ready" ? 0 : -1) } }
            return first != nil && l.sounding == true && now != first?.id
        }
        var firstScape: RemoteLandscapes.Scape?
        // With “2 bars” and 77 BPM it comes in at 6.2 s.
        step("landscapes: launching the first leaves exactly its clips playing", timeout: 20, {
            firstScape = model.state?.landscapes?.scapes.first
            if let f = firstScape { model.send(RemoteLandscapes.launch(f.id)) }
        }) { s in
            guard let f = firstScape else { return false }
            return s.landscapes?.current == f.id && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (f.scenes[$0] >= 0 ? f.scenes[$0] : nil) }
        }
        step("landscapes: star by hand", { if let f = firstScape { model.send(RemoteLandscapes.star(f.id)) } }) { s in
            firstScape.flatMap { s.landscapes?.scape($0.id)?.isFavorite } == true
        }
        // JOURNEY: from the first landscape to the last, at 1 bar per step, with fade. The path is found
        // and played by the engine (the iPad in Standalone, the Mac in Remote).
        var travelTo: Int?
        step("journey: choosing origin and destination brings the route with its ‡", {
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
        step("journey: starts", { model.send(RemoteTravel.start) }) { $0.landscapes?.travel?.playing == true && $0.playing }
        step("journey: moves forward", timeout: 15, {}) { s in
            guard let t = s.landscapes?.travel else { return false }
            return t.progress > 0.2 || !t.playing
        }
        step("journey: arrives and leaves exactly B playing", timeout: 30, {}) { s in
            guard let t = s.landscapes?.travel, !t.playing, let to = travelTo, let b = s.landscapes?.scape(to) else { return false }
            return s.landscapes?.current == to && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (b.scenes[$0] >= 0 ? b.scenes[$0] : nil) }
        }
        var stopSent = false
        step("journey: start and stop halfway", {
            if let a = model.state?.landscapes?.scapes.first { model.send(RemoteTravel.to(a.id)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.send(RemoteTravel.start) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.send(RemoteTravel.stop); stopSent = true }
        }) { s in
            guard stopSent, let t = s.landscapes?.travel else { return false }
            return !t.playing && t.to == model.state?.landscapes?.scapes.first?.id
        }
        // MORPHING: from first to last with a crossfade (the engine decides whether it is one fade or
        // a journey); crossfader by hand to half and, released at A, goes back to A; then to B on its own.
        var morphFrom: Int?, morphTo: Int?
        step("morphing: the engine can do it and starts with the crossfader", timeout: 15, {
            let list = model.state?.landscapes?.scapes ?? []
            morphFrom = list.first?.id
            morphTo = list.last?.id
            if let a = morphFrom { model.send(RemoteLandscapes.launch(a)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if let b = morphTo { model.send(RemoteLandscapes.morph(b)) } }
        }) { s in
            guard let t = s.landscapes?.travel, s.landscapes?.canMorph == true else { return false }
            return t.playing && t.fader != nil && t.to == morphTo
        }
        step("morphing: the position arrives in the meters", timeout: 8, {}) { _ in model.metersModel.meters.morph != nil }
        step("morphing: crossfader by hand", {
            model.send(RemoteTravel.fader(0.5))
        }) { $0.landscapes?.travel?.hand == true }
        step("morphing: released at A, goes back to A", timeout: 20, {
            model.send(RemoteTravel.fader(0)); model.send(RemoteTravel.release)
        }) { s in
            guard let a = morphFrom, let sa = s.landscapes?.scape(a), s.landscapes?.travel?.playing != true else { return false }
            return s.landscapes?.current == a && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (sa.scenes[$0] >= 0 ? sa.scenes[$0] : nil) }
        }
        step("morphing: on its own, reaches B", timeout: 40, { if let b = morphTo { model.send(RemoteLandscapes.morph(b)) } }) { s in
            guard let b = morphTo, let sb = s.landscapes?.scape(b), s.landscapes?.travel?.playing != true else { return false }
            return s.landscapes?.current == b && (0..<8).allSatisfy { s.tracks[$0].playingSlot == (sb.scenes[$0] >= 0 ? sb.scenes[$0] : nil) }
        }
        step("landscapes: the page opens and closes", { model.scapesPage = true }) { _ in model.scapesPage && !model.drumsPage }
        step("landscapes: stop and go back to CLIPS", { model.scapesPage = false; model.send(.stopAll) }) { !$0.playing && model.gridPage }
        // Slices by onsets (v33): arm a grid clip, activate and rebuild it.
        func firstReady(_ s: RemoteState) -> (Int, Int)? {
            for t in 0..<8 { for sc in 0..<8 where s.slots[t][sc].status == "ready" { return (t, sc) } }
            return nil
        }
        step("slices: arm a clip", {
            if let s = model.state, let (t, sc) = firstReady(s) { model.send(.param(target: "drums/arm/\(t)/\(sc)", value: 1)) }
        }) { s in
            guard let (t, sc) = firstReady(s) else { return false }
            return s.drums?.slices?.armed == [t, sc] && s.drums?.slices?.armedName != nil
        }
        step("slices: SLICE takes its slices to the pads", { model.send(.param(target: "drums/slicearmed", value: 1)) }) { s in
            guard let d = s.drums, let sl = d.slices, let (t, sc) = firstReady(s) else { return false }
            return d.kit.hasPrefix("Slices: ") && !d.loading && sl.armed == nil && sl.source == [t, sc]
                && sl.waves.filter { !$0.isEmpty }.count >= 2 && sl.starts.filter { $0 >= 0 }.count >= 2
        }
        step("slices: rebuild lesson", { model.send(.param(target: "drums/lesson", value: 100)) }) {
            $0.drums?.lesson == 100 && $0.drums?.currentLesson?.padNotes.isEmpty == false
        }
        step("slices: leave the lesson, previous kit and default tempo", {
            model.send(.param(target: "drums/lesson", value: 0)); model.send(.stopAll)
            model.send(.param(target: "drums/tempo", value: 0))
            let kits = model.state?.drums?.kits ?? []
            model.send(.param(target: "drums/kit", value: Double(kits.firstIndex(of: "808 Core Kit") ?? 0)))
        }) { $0.drums?.lesson == nil && $0.drums?.kit.hasPrefix("Slices") == false && $0.drums?.coach?.tempoMode == 0 && !$0.playing }

        // FOLLOW (Standalone only): synthetic audio at 123 BPM instead of the mic.
        if model.mode == .standalone {
            var bpmBefore = 120.0
            step("follow: listen (injected audio at 123 BPM)", {
                bpmBefore = model.state?.bpm ?? 120
                // Close to 123: with the session at 77 it would follow at half (61.5), and that would be fine.
                model.send(.setBpm(110))
                model.follow.startInjected(LocalEngine.testBeat(bpm: 123, seconds: 30), rate: 48000, mode: .tempo)
            }) { _ in model.follow.mode == .tempo }
            step("follow: hears a tempo", {}) { _ in model.follow.status.bpm > 0 }
            step("follow: locks at 123", {}) { _ in
                let s = model.follow.status
                return !s.lost && s.confidence >= 0.5 && abs(s.bpm - 123) < 1
            }
            step("follow: the session goes to 123", {}) { abs($0.bpm - 123) < 0.6 }
            step("follow: turn off and back to the previous tempo", {
                model.follow.set(.off)
                model.send(.setBpm(bpmBefore))
            }) { model.follow.mode == .off && $0.bpm == bpmBefore }

            // ● REC (`Recordings.swift`): 4 s with scene 1 playing (the output is muted in the
            // test, but recording happens before the output volume). WAV of ~4 s, not silence.
            var recURL: URL?
            var recInfo: (seconds: Double, rms: Double)?
            step("record: 4 s with something playing", timeout: 15, {
                model.send(.launchScene(scene: 0))
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    _ = Recorder.shared.start()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        recURL = Recorder.shared.stop()
                        if let u = recURL { recInfo = Recordings.measure(u, rms: true) }
                        print("RECORD \(recURL?.lastPathComponent ?? "-"): \(recInfo.map { String(format: "%.2f s, RMS %.4f", $0.seconds, $0.rms) } ?? "cannot be read")")
                    }
                }
            }) { _ in recURL != nil && recInfo != nil }
            step("record: the WAV exists, lasts ~4 s and is not silence", {}) { _ in
                guard let u = recURL, let i = recInfo, let f = try? AVAudioFile(forReading: u) else { return false }
                let bits = (f.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int) ?? 0
                return FileManager.default.fileExists(atPath: u.path) && abs(i.seconds - 4) < 0.35 && i.rms > 0.003 && bits == 24
                    && u.deletingLastPathComponent().standardizedFileURL == Recordings.dir.standardizedFileURL
                    && !Recorder.shared.isRecording
            }
            step("record: in the list and marked for upload", { model.send(.stopAll) }) { s in
                guard let u = recURL else { return false }
                return !s.playing && Recordings.list().contains { $0.name == u.lastPathComponent }
                    && HubLocal.load().recordings[u.lastPathComponent] != nil
            }
            step("record: delete the local copy", { if let u = recURL { Recordings.delete(u.lastPathComponent) } }) { _ in
                guard let u = recURL else { return false }
                return !FileManager.default.fileExists(atPath: u.path) && !Recordings.list().contains { $0.name == u.lastPathComponent }
            }
        }

        // HELP (`HelpContent.swift`, `HelpViews.swift`): all topics and A+ / A− change the text.
        var helpOK = false
        step("help: 15 topics or more and A+ makes the text larger", {
            let before = UserDefaults.standard.object(forKey: HelpScale.key)
            UserDefaults.standard.set(1.0, forKey: HelpScale.key)
            let up = HelpScale.change(by: 1), down = HelpScale.change(by: -1)
            if let before { UserDefaults.standard.set(before, forKey: HelpScale.key) } else { UserDefaults.standard.removeObject(forKey: HelpScale.key) }
            let ids = HelpContent.topics.map(\.id)
            helpOK = ids.count >= 15 && Set(ids).count == ids.count && HelpContent.topics.allSatisfy { !$0.lines.isEmpty }
                && up > 1.0 && down == 1.0
        }) { _ in helpOK }

        // TEXT SIZE (`TextScale.swift`, `TextScaleViews.swift`): `-textScale` is applied at
        // startup; A+ saves the scale and the font the views ask for really comes out bigger
        // (a drawn text is measured). Then everything goes back to how it was.
        var textOK = false
        step("text: -textScale at launch, A+ is saved and makes the text larger", {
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
            t.set(9) // out of range: stays at 200 %
            let top = t.user
            t.set(before)
            if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            textOK = argOK && up == 1.1 && stored == 1.1 && top == 2.0 && w1 > 0 && abs(w15 / w1 - 1.5) < 0.12
            if !textOK { print("AUTOTEST text: arg \(argOK) A+ \(up) saved \(stored ?? -1) limit \(top) width \(w1) → \(w15)") }
        }) { _ in textOK }

        // `-only seguir,buscar`: only the steps that start like that.
        if let only = UserDefaults.standard.string(forKey: "only") {
            let list = only.split(separator: ",").map(String.init)
            steps = steps.filter { st in list.contains { st.0.hasPrefix($0) } }
        }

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
                if name.hasPrefix("landscapes"), let s = model.state, let l = s.landscapes {
                    print("AUTOTEST detail: \(name) · current \(l.current ?? -1) playing \(l.sounding == true) tracks \(s.tracks.map { $0.playingSlot ?? -1 }) "
                        + "suggests \(s.suggestions?.cards.first?.title ?? "-") · \(l.scapes.map { "\($0.id)\($0.scenes)" }.joined(separator: " "))")
                }
                start(i + 1)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { next(i, deadline: deadline) }
            }
        }
        func start(_ i: Int) {
            if let r = results.last { print("\(i)/\(steps.count) \(r)") }   // one by one: if it hangs, one sees where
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

    /// `-autotest-standalone -host H -port P`: copy from the test Mac, open the first session
    /// copied to the iPad (without playing) and run the same tests as in Remote mode.
    static func runStandalone(_ model: PadModel, host: String, port: Int) {
        // Empty landscapes, in a temporary folder: the song is always new and the real ones aren't touched.
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("autotest-\(UUID().uuidString)", isDirectory: true)
        let t0 = Date()
        model.sync(from: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(port))), name: "Test Mac")
        func waitSync() {
            let msg = model.syncMessage ?? ""
            if msg.hasPrefix("Copied") {
                print("SYNC PASS \(Int(Date().timeIntervalSince(t0) * 1000)) ms: \(msg); sessions \(model.localSessions)")
                guard let first = model.localSessions.first else { print("AUTOTEST 0/1\nFAIL no sessions"); return }
                let t1 = Date()
                model.playLocal(first, silent: true)
                func waitLoaded() {
                    if model.connected, let s = model.state, !s.slots.flatMap({ $0 }).contains(where: { $0.status == "loading" }) {
                        let ready = s.slots.flatMap { $0 }.filter { $0.status == "ready" }.count
                        print("LOAD iPad: \(ready) clips ready in \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
                        run(model)
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitLoaded() }
                    }
                }
                waitLoaded()
            } else if msg.hasPrefix("Could not") {
                print("AUTOTEST 0/1\nFAIL sync: \(msg)")
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waitSync() }
            }
        }
        waitSync()
    }
}
