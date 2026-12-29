import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// The keyboard outside the grid: PADS, SCRATCH, LANDSCAPES, SELECT, a clip's menu and the
/// lists. Each control has a name (“pads.rec”) which is both its action (`Action.ui`) and what
/// the view paints with `.lgKey("pads.rec")` (the views shared with the iPad) or
/// `KeyHint(.ui("pads.rec"))` (those of the Mac).
///
/// PADS (the left-hand block, 1-4 / Q-R / A-F / Z-V, plays the pads):
///
///     5 kit · 6 DRUMS/NOTES · 7 8 octave −/+ (⇧: NOTES sound) · 9 0 volume −/+
///     T REC · Y metronome · U quantize (⇧U quantize all) · I O swing −/+ (⇧O long)
///     G REPEAT · H division · J undo · K ×2 · L clear pad (⇧L clear all)
///     B lessons (⇧B remove it) · N listen · M rain · , tempo (⇧, rises alone) · . progress
///     ⌥← ⌥→ ⌥↑ ⌥↓ the pattern cell · ⌥⏎ adds or removes the note
///
/// SCRATCH: 1-8 the track · Q W E R zoom · F CUT (hold) · H J K the record: stopped, back,
/// forward (hold) · esc go back.
///
/// LANDSCAPES: V view · 1-5 the next ones (⇧: JOURNEY to it) · Z X C the trail · ↑ ↓ mark ·
/// L launch · S star · T JOURNEY to the marked one · ⇧⌫ forget · B best only · N the
/// reason · M morphing · I O zoom in and out (Net) · esc see all · ⇧T JOURNEY panel: D from,
/// F to, G play, H bars, J K intensity, U interpolation · , . crossfader (hold),
/// ⇧. stop, ⇧, morphing bars.
extension KeyboardMap {
    typealias UIKey = (Mod, UInt16, String)

    static let uiPageTables: [AppModel.Page: [UIKey]] = {
        var pads: [UIKey] = [
            (.none, 23, "pads.kit"), (.none, 22, "pads.mode"), (.none, 26, "pads.octave-"), (.none, 28, "pads.octave+"),
            (.shift, 26, "pads.sound-"), (.shift, 28, "pads.sound+"), (.none, 25, "pads.volume-"), (.none, 29, "pads.volume+"),
            (.none, 17, "pads.rec"), (.none, 16, "pads.metronome"), (.none, 32, "pads.quantize"), (.shift, 32, "pads.requantize"),
            (.none, 34, "pads.swing-"), (.none, 31, "pads.swing+"), (.shift, 31, "pads.length"),
            (.none, 5, "pads.repeat"), (.shift, 5, "pads.loop"), (.none, 4, "pads.repeatDiv"), (.none, 38, "pads.undo"), (.none, 40, "pads.double"),
            (.none, 37, "pads.erasePad"), (.shift, 37, "pads.clear"),
            (.none, 11, "pads.lessons"), (.shift, 11, "pads.lessonOff"), (.none, 45, "pads.listen"), (.none, 46, "pads.rain"),
            (.none, 43, "pads.tempo"), (.shift, 43, "pads.ramp"), (.none, 47, "pads.progress"),
        ]
        pads += [(.option, 123, "pads.stepLeft"), (.option, 124, "pads.stepRight"), (.option, 126, "pads.stepUp"),
                 (.option, 125, "pads.stepDown"), (.option, 36, "pads.stepToggle")]

        var scratch: [UIKey] = [(.none, escape, "scratch.back"), (.none, 3, "scratch.cut"),
                                (.none, 4, "scratch.hold"), (.none, 38, "scratch.rev"), (.none, 40, "scratch.fwd")]
        for t in 0..<8 { scratch.append((.none, block[0][t], "scratch.track.\(t)")) }
        for i in 0..<4 { scratch.append((.none, block[1][i], "scratch.zoom.\(i)")) }

        var scapes: [UIKey] = [
            (.none, 9, "scapes.view"), (.none, 11, "scapes.best"), (.none, 46, "scapes.morph"), (.none, 45, "scapes.why"),
            (.none, 6, "scapes.trail.0"), (.none, 7, "scapes.trail.1"), (.none, 8, "scapes.trail.2"),
            (.none, 126, "scapes.mark-"), (.none, 125, "scapes.mark+"), (.none, 37, "scapes.launch"), (.none, 1, "scapes.star"),
            (.none, 17, "scapes.travel"), (.shift, 51, "scapes.forget"),
            (.none, 34, "scapes.zoomIn"), (.none, 31, "scapes.zoomOut"), (.none, escape, "scapes.all"),
            (.shift, 17, "travel.panel"), (.none, 2, "travel.from"), (.none, 3, "travel.to"), (.none, 5, "travel.play"),
            (.none, 4, "travel.bars"), (.none, 38, "travel.intensity-"), (.none, 40, "travel.intensity+"), (.none, 32, "travel.interp"),
            (.none, 43, "morph.left"), (.none, 47, "morph.right"), (.shift, 47, "morph.stop"), (.shift, 43, "morph.bars"),
        ]
        for i in 0..<5 {
            scapes.append((.none, block[0][i], "scapes.next.\(i)"))
            scapes.append((.shift, block[0][i], "scapes.nextTravel.\(i)"))
        }
        scapes.append((.none, 0, "gen.open"))
        scapes.append((.shift, 0, "arr.open"))
        let news: [UIKey] = [(.none, 126, "news.up"), (.none, 125, "news.down"), (.none, 7, "news.tick"), (.none, 3, "news.filter")] // X F
        let manual: [UIKey] = [(.none, 126, "manual.up"), (.none, 125, "manual.down"), (.none, 3, "manual.find"), (.none, 5, "manual.file"), (.none, escape, "manual.back")] // F G esc
        let library: [UIKey] = [(.none, 9, "lib.view")] // V
        return [.library: library, .pads: pads, .scratch: scratch, .scapes: scapes, .news: news, .manual: manual]
    }()

    /// LANDSCAPES › Generate: A back · 1-6 type · J K min score · ↑ ↓ mark · L launch · S save ·
    /// C find paths · Q W E play them · H bars · X stop.
    static let uiGenerateKeys: [UIKey] = {
        var g: [UIKey] = [(.none, 0, "gen.close"), (.none, 38, "gen.min-"), (.none, 40, "gen.min+"), (.none, 126, "gen.mark-"), (.none, 125, "gen.mark+"),
                          (.none, 37, "gen.launch"), (.none, 1, "gen.save"), (.none, 8, "gen.routes"), (.none, 4, "gen.bars"), (.none, 7, "gen.stop")]
        for i in 0..<6 { g.append((.none, block[0][i], "gen.kind.\(i)")) }
        for i in 0..<3 { g.append((.none, block[1][i], "gen.route.\(i)")) }
        return g
    }()

    /// LANDSCAPES › Arrange: A back · ⇥ accept the proposed one · 1-4 accept one of them · O others · C four more · W what is
    /// playing · G play · J K choose a block · H bars · ⇧J ⇧K move it · D duplicate · ⌫ delete · U undo · S save as audio.
    static let uiArrangeKeys: [UIKey] = {
        var a: [UIKey] = [(.none, 0, "arr.close"), (.none, 48, "arr.accept"), (.none, 31, "arr.more"), (.none, 8, "arr.four"), (.none, 13, "arr.now"),
                          (.none, 5, "arr.play"), (.none, 38, "arr.prev"), (.none, 40, "arr.next"), (.none, 4, "arr.bars"), (.shift, 38, "arr.left"),
                          (.shift, 40, "arr.right"), (.none, 2, "arr.copy"), (.none, 51, "arr.delete"), (.none, 32, "arr.undo"), (.none, 1, "arr.audio")]
        for i in 0..<4 { a.append((.none, block[0][i], "arr.next.\(i)")) }
        return a
    }()

    static let uiPanelTables: [Panel.Kind: [UIKey]] = {
        var select: [UIKey] = [
            (.none, 36, "sel.launch"), (.none, 76, "sel.launch"), (.none, 49, "sel.stop"), (.none, 29, "sel.vary"),
            (.none, 33, "sel.latch"), (.none, 27, "sel.mode-"), (.none, 24, "sel.mode+"), (.none, 42, "sel.size"),
            (.none, 39, "sel.fx0"), (.none, 44, "sel.amount0-"), (.none, 30, "sel.amount0+"),
            (.shift, 39, "sel.fx1"), (.shift, 44, "sel.amount1-"), (.shift, 30, "sel.amount1+"), (.none, 51, "sel.clear"),
        ]
        var pick: [UIKey] = []
        for (row, keys) in block.enumerated() {
            for (t, key) in keys.enumerated() {
                select += [(.none, key, "sel.\(t).\(row)"), (.shift, key, "sel.\(t).\(row + 4)")]
                pick += [(.none, key, "pick.\(t).\(row)"), (.shift, key, "pick.\(t).\(row + 4)")]
            }
        }
        let slot: [UIKey] = [
            (.none, 8, "slot.load"), (.none, 1, "slot.scratch"), (.none, 2, "slot.distinct"), (.none, 17, "slot.kind"),
            (.none, 0, "slot.autoPitch"), (.none, 3, "slot.finder"), (.none, 38, "slot.copy"), (.none, 15, "slot.arm"),
            (.none, 46, "slot.mark"), (.none, 51, "slot.clear"), (.none, 45, "slot.rename"), (.none, 31, "slot.sort"),
            (.none, 44, "slot.degree-"), (.none, 30, "slot.degree+"), (.none, 29, "slot.degree0"), (.none, 14, "slot.scale"),  // − + 0 E
            (.none, 9, "slot.morph"), (.none, 11, "slot.morphBars"), (.none, 12, "slot.seq"), (.none, 34, "slot.variant"), (.shift, 34, "slot.clone"), (.none, 4, "slot.listen"),                                  // V B Q
        ]
        var seq: [UIKey] = [(.none, 51, "seq.back"), (.none, 36, "seq.play"), (.none, 76, "seq.play"), (.none, 5, "seq.save"), (.none, 8, "seq.bars")] // ⌫ ⏎ G C
        for s in 0..<8 { seq.append((.none, block[0][s], "seq.step.\(s)")) }
        for i in 0..<ColumnSequencer.maxPerColumn { seq.append((.none, block[1][i], "seq.fav.\(i)")) }
        for i in 0..<3 { seq.append((.none, block[2][i], "seq.sug.\(i)")) }
        let share: [UIKey] = [
            (.none, 18, "share.sec.0"), (.none, 19, "share.sec.1"), (.none, 20, "share.sec.2"),      // 1 2 3
            (.none, 12, "share.square"), (.none, 13, "share.vertical"), (.none, 45, "share.title"),  // Q W N
            (.none, 9, "share.video"), (.none, 0, "share.audio"), (.none, 3, "share.folder"),        // V A F
            (.none, 14, "share.link.video"), (.none, 15, "share.link.audio"), (.none, 8, "share.link.copy"),   // E R C
            (.none, 31, "share.link.open"), (.none, 51, "share.link.remove"),                                  // O ⌫
        ]
        let list: [UIKey] = [(.none, 126, "list.up"), (.none, 125, "list.down"), (.none, 36, "list.pick"), (.none, 76, "list.pick")]
        let link: [UIKey] = [
            (.none, 18, "link.auto"), (.none, 19, "link.mac"), (.none, 20, "link.pad"),          // 1 2 3
            (.none, 12, "link.visible"), (.none, 13, "link.a"), (.none, 14, "link.b"),           // Q W E
            (.none, 0, "link.theirs"), (.none, 1, "link.mine"),                                  // A S
            (.none, 6, "link.soundPad"), (.none, 7, "link.soundMac"), (.none, 51, "link.stop"),  // Z X ⌫
        ]
        // HEADPHONES: 1-8 columns · Q W outputs · − + volume · A at once · Z X adjust · ⌫ remove all.
        var out: [UIKey] = [(.none, 12, "out.main"), (.none, 13, "out.phones"), (.none, 44, "out.vol-"), (.none, 30, "out.vol+"),
                            (.none, 0, "out.align"), (.none, 6, "out.trim-"), (.none, 7, "out.trim+"), (.none, 51, "out.none")]
        for t in 0..<8 { out.append((.none, block[0][t], "out.track.\(t)")) }
        // SAMPLE: ⏎ records · 1-5 bars · Q column · W plays when ready · E as a song.
        var mic: [UIKey] = [(.none, 36, "mic.rec"), (.none, 76, "mic.rec"), (.none, 12, "mic.track"), (.none, 13, "mic.launch"), (.none, 14, "mic.song")]
        for i in MicSampler.barChoices.indices { mic.append((.none, block[0][i], "mic.bars.\(i)")) }
        return [.sample: mic, .outputs: out, .select: select, .clipPick: pick, .slot: slot, .list: list, .link: link, .sequence: seq, .share: share,
                .tablet: [(.none, 18, "tablet.on"), (.none, 8, "tablet.copy"), (.none, 45, "tablet.code")],   // 1 C N
                .settings: [(.none, 0, "set.help"), (.none, 44, "set.delay-"), (.none, 30, "set.delay+"),            // A − +
                            (.none, 18, "set.text-"), (.none, 19, "set.text+"), (.none, 17, "set.hints"), (.none, 31, "set.sort")]]   // 1 2 T O
    }()

    /// Held: they do something on press and something else on release.
    static let holds: Set<String> = ["scratch.cut", "scratch.hold", "scratch.rev", "scratch.fwd", "morph.left", "morph.right", "sel.vary"]
    /// Held down, they repeat (knobs, marks, lists).
    static let repeating: Set<String> = [
        "pads.volume-", "pads.volume+", "pads.swing-", "pads.swing+",
        "pads.stepLeft", "pads.stepRight", "pads.stepUp", "pads.stepDown",
        "scapes.mark-", "scapes.mark+", "travel.intensity-", "travel.intensity+", "morph.left", "morph.right",
        "list.up", "list.down", "sel.amount0-", "sel.amount0+", "sel.amount1-", "sel.amount1+", "xf.left", "xf.right",
        "gen.mark-", "gen.mark+", "arr.prev", "arr.next", "news.up", "news.down", "manual.up", "manual.down",
    ]

    // MARK: - What is visible

    func uiOnScreen(_ id: String, model: AppModel) -> Bool {
        if id == "link" { return model.page == .clips }
        if id.hasPrefix("xfa.") { return !model.page.isInfo && model.canMix }
        if id == "bars.next" { return model.page == .clips && model.visibleSession.barsCounts.count > 1 }
        if id == "level.next" { return model.page == .clips }
        if id == "part.next" { return model.page == .clips && model.visibleSession.songSections.count > 1 }
        if id == "filter.clear" { return model.page == .clips && !model.visibleSession.filter.isEmpty }
        if id == "var.all" { return model.page == .clips && !model.visibleSession.variantLabels.isEmpty }
        if id.hasPrefix("net.") { return !model.page.isInfo && model.deckPair.extra(id.hasSuffix(".d") ? 3 : 2) != nil }
        let session = model.visibleSession
        if id == "select" { return model.page == .clips }
        if id == "clipMenu" { return model.page == .clips }
        if id == "export.sounding" || id.hasPrefix("seq.open.") { return model.page == .clips }
        if id.hasPrefix("auto.") { return model.page == .clips && model.visibleSession.auto.on }
        if let i = Self.index(id, "song.") { return model.page == .clips && i < model.visibleSession.songSections.count }
        if id.hasPrefix("news.") { return model.page == .news }
        if id.hasPrefix("manual.") { return model.page == .manual }
        if id.hasPrefix("lib.") { return model.page == .library }
        if id.hasPrefix("arr.") {
            guard model.page == .scapes else { return false }
            if let i = Self.index(id, "arr.next.") { return model.generateUI.arrange && i < session.arranger.nexts.count }
            return (id == "arr.open") != model.generateUI.arrange
        }
        if id.hasPrefix("gen.") {
            if model.generateUI.arrange { return false }
            guard model.page == .scapes else { return false }
            return id == "gen.open" ? !model.generateUI.on : id == "gen.stop" ? model.generateUI.on && session.scapes.travel.playing : model.generateUI.on
        }
        if id.hasPrefix("deck.") || id.hasPrefix("xf.") {
            // The deck bar is on all the song's pages (in PADS, ⌥ and arrows belong to the pattern).
            guard !model.page.isInfo else { return false }
            if model.page == .pads, id.hasPrefix("xf.") { return false }
            return id == "deck.a" || id == "deck.b" || id == "deck.menu" || id == "deck.c"
                || (id == "deck.d" ? model.deckPair.extras.contains { $0 != nil } : id == "deck.key" ? model.hasB : model.canMix)
        }
        if id.hasPrefix("pads.") {
            guard model.page == .pads else { return false }
            let drums = RemoteAdapter.drums(session)
            switch id {
            case "pads.octave-", "pads.octave+", "pads.sound-", "pads.sound+": return model.player.mode == .notes
            case "pads.lessonOff", "pads.listen", "pads.rain": return drums.currentLesson != nil
            case "pads.tempo", "pads.ramp": return drums.currentLesson != nil && drums.coach != nil
            case "pads.stepLeft", "pads.stepRight", "pads.stepUp", "pads.stepDown", "pads.stepToggle":
                return !(model.player.rain && drums.currentLesson != nil)
            default: return true
            }
        }
        if id.hasPrefix("scratch.") {
            guard model.page == .scratch else { return false }
            switch id {
            case "scratch.cut", "scratch.hold", "scratch.rev", "scratch.fwd": return session.scratch.armed != nil
            default: return true
            }
        }
        if id.hasPrefix("scapes.") || id.hasPrefix("travel.") || id.hasPrefix("morph.") {
            guard model.page == .scapes else { return false }
            let all = session.scapes.remote, ui = model.scapesUI
            let some = !all.scapes.isEmpty
            if let i = Self.index(id, "scapes.next.") { return ui.mode == .next && i < nexts(all).count }
            if let i = Self.index(id, "scapes.nextTravel.") { return ui.mode == .next && i < nexts(all).count }
            if let i = Self.index(id, "scapes.trail.") { return ui.mode == .next && i < trail(all, ui).count }
            switch id {
            case "scapes.view": return true
            case "scapes.best", "scapes.why": return ui.mode == .linear && some
            case "scapes.morph": return ui.mode == .network && all.canMorph == true
            case "scapes.zoomIn", "scapes.zoomOut", "scapes.all": return ui.mode == .network && some
            case "scapes.mark-", "scapes.mark+", "scapes.launch", "scapes.star", "scapes.travel", "scapes.forget", "travel.panel":
                return some
            case "morph.left", "morph.right", "morph.stop", "morph.bars":
                return all.travel?.playing == true && all.travel?.fader != nil
            default:
                return id.hasPrefix("travel.") ? ui.showTravel && some : true
            }
        }
        return true
    }

    /// “scapes.next.3” → 3.
    static func index(_ id: String, _ prefix: String) -> Int? {
        id.hasPrefix(prefix) ? Int(id.dropFirst(prefix.count)) : nil
    }

    /// “sel.2.5” → track 2, scene 5.
    static func cell(_ id: String, _ prefix: String) -> SlotID? {
        guard id.hasPrefix(prefix) else { return nil }
        let v = id.dropFirst(prefix.count).split(separator: ".").compactMap { Int($0) }
        return v.count == 2 ? SlotID(track: v[0], scene: v[1]) : nil
    }

    private func nexts(_ all: RemoteLandscapes) -> [RemoteLandscapes.Next] {
        all.center.map { all.nexts(from: $0) } ?? []
    }

    /// The trail as it is painted (only those that still exist).
    private func trail(_ all: RemoteLandscapes, _ ui: LandscapesUI) -> [Int] {
        ui.trail.filter { all.scape($0) != nil }
    }

    // MARK: - Doing

    func performUI(_ id: String, model: AppModel) {
        if id == "select" { toggle(.select, model: model); return }
        if id == "clipMenu" { toggle(.clipPick, model: model); return }
        if id == "link" { toggle(.link, model: model); return }
        if id.hasPrefix("xfa.") {
            let auto = model.deckPair.auto
            switch id {
            case "xfa.mode": if let m = Self.cycle(AutoFader.Mode.allCases, current: { $0 == auto.mode }) { auto.setMode(m) }
            case "xfa.bars": if let b = Self.cycle(AutoFader.barChoices, current: { $0 == auto.bars }) { auto.setBars(b) }
            default: auto.setOn(!auto.on)
            }
            return
        }
        if id == "bars.next" { model.visibleSession.cycleBarsFilter(); return }
        if id == "level.next" { model.visibleSession.cycleLevelFilter(); return }
        if id == "part.next" { model.visibleSession.cyclePartFilter(); return }
        if id == "filter.clear" { model.visibleSession.filterWanted = GridFilter(); return }
        if id == "var.all" { model.visibleSession.cycleVariants(); return }
        if id.hasPrefix("tablet.") { model.performTablet(id); return }
        if id == "tablet" { toggle(.tablet, model: model); return }
        if id == "settings" { toggle(.settings, model: model); return }
        if id == "outputs" { toggle(.outputs, model: model); return }
        if id.hasPrefix("out.") { model.performOutputs(id); return }
        if id == "sample" { toggle(.sample, model: model); return }
        if id.hasPrefix("mic.") { model.performSample(id); return }
        if id == "arr.open" || id == "arr.close" { model.generateUI.arrange = id == "arr.open"; return }
        if id.hasPrefix("arr.") { model.performArrange(id); return }
        if id == "lib.view" { model.library.view = Self.cycle(LibraryModel.View.allCases, current: { $0 == model.library.view }) ?? .songs; return }
        if id.hasPrefix("set.") { model.performSetting(id); return }
        if id.hasPrefix("manual.") { model.performManual(id); return }
        if id.hasPrefix("net.") {
            let d = id.hasSuffix(".d") ? 3 : 2
            guard let e = model.deckPair.extra(d) else { return }
            if id.hasPrefix("net.role") { model.deckPair.setRole(d, e.role == .net ? .background : .net) } else { model.nextRhythm(d) }
            return
        }
        if id == "help" { HoverHelp.shared.on.toggle(); return }
        if id == "voice" { model.voice.toggle(); return }
        if id == "share" { toggle(.share, model: model); return }
        if id == "export.sounding" { if !model.exporting { closeThen { model.exportToLive(onlySounding: true) } }; return }
        if id == "auto.slower" { model.visibleSession.auto.slower(); return }
        if id == "auto.explore" { model.visibleSession.auto.exploreToggle(); return }
        if let i = Self.index(id, "song.") {
            let parts = model.visibleSession.songSections
            if parts.indices.contains(i) { model.visibleSession.launchSection(parts[i]) }
            return
        }
        if let i = Self.index(id, "scale."), ScaleKind.allCases.indices.contains(i) {
            model.eachDeck { $0.setScale(ScaleKind.allCases[i]) }
            return
        }
        if let t = Self.index(id, "seq.open.") { openSequence(t, session: model.visibleSession); return }
        if id.hasPrefix("seq."), case .sequence(let t) = panel { performSequence(id, t, session: model.visibleSession); return }
        if id.hasPrefix("share.") { model.performShare(id); return }
        if id.hasPrefix("gen.") { model.performGenerate(id); return }
        if id.hasPrefix("news.") {
            switch id {
            case "news.up": model.news.move(-1)
            case "news.down": model.news.move(1)
            case "news.tick": model.news.toggleCursor()
            default: model.news.onlyPending.toggle()
            }
            return
        }
        if id.hasPrefix("link.") {
            if model.canLink(id) { model.performLink(id) }
            return
        }
        if id.hasPrefix("deck.") || id.hasPrefix("xf.") { performDecks(id, model: model); return }
        if id.hasPrefix("pads.") { performPads(id, model: model); return }
        if id.hasPrefix("scratch.") { performScratch(id, model: model); return }
        if id.hasPrefix("scapes.") || id.hasPrefix("travel.") || id.hasPrefix("morph.") { performScapes(id, model: model); return }
        if id.hasPrefix("sel.") { performSelect(id, model: model); return }
        if let c = Self.cell(id, "pick.") {
            panel = .slot(c)
            return
        }
        if id.hasPrefix("slot."), case .slot(let c) = panel { performSlot(id, c, model: model); return }
        if id.hasPrefix("list."), case .list(let kind) = panel {
            let entries = listEntries(kind, model: model)
            switch id {
            case "list.up", "list.down":
                var i = listCursor
                repeat { i += id == "list.up" ? -1 : 1 } while entries.indices.contains(i) && entries[i].header
                if entries.indices.contains(i) { listCursor = i }
            default:
                guard entries.indices.contains(listCursor), !entries[listCursor].header else { return }
                let run = entries[listCursor].run
                panel = nil
                run()
            }
        }
    }

    /// On releasing a held key.
    func release(_ id: String, model: AppModel) {
        switch id {
        case "scratch.cut": model.scratchPad.setCut(false)
        case "scratch.hold", "scratch.rev", "scratch.fwd": model.scratchPad.keyRelease()
        case "morph.left", "morph.right": RemoteAdapter.apply(RemoteTravel.release, to: model.visibleSession)
        case "sel.vary": model.group(model.selection.hold(false))
        default: break
        }
    }

    /// The next option of a list that wraps around.
    static func cycle<T>(_ options: [T], current: (T) -> Bool, step: Int = 1) -> T? {
        guard !options.isEmpty else { return nil }
        let i = options.firstIndex(where: current) ?? -step
        return options[((i + step) % options.count + options.count) % options.count]
    }

    // MARK: PADS

    private func performPads(_ id: String, model: AppModel) {
        let player = model.player
        let drums = RemoteAdapter.drums(model.visibleSession)
        switch id {
        case "pads.kit": toggle(.list(.kit), model: model)
        case "pads.mode": player.mode = player.mode == .kit ? .notes : .kit
        case "pads.octave-": player.octave = max(-3, player.octave - 1)
        case "pads.octave+": player.octave = min(3, player.octave + 1)
        case "pads.sound-", "pads.sound+":
            let filled = (0..<DrumCatalog.padCount).filter { drums.pads.indices.contains($0) && !drums.pads[$0].isEmpty }
            if let p = Self.cycle(filled, current: { $0 == player.notesPad }, step: id == "pads.sound+" ? 1 : -1) { player.notesPad = p }
        case "pads.volume-", "pads.volume+":
            player.param("volume", min(6, max(-40, (drums.volumeDb + (id == "pads.volume+" ? 1 : -1)).rounded())))
        case "pads.rec": player.param("record", drums.recording ? 0 : 1)
        case "pads.metronome": player.param("metronome", drums.metronome ? 0 : 1)
        case "pads.quantize":
            if let o = Self.cycle(DrumCatalog.quantizeOptions, current: { abs($0.value - drums.quantize) < 1e-6 }) { player.param("quantize", o.value) }
        case "pads.requantize": if drums.noteCount > 0 && drums.quantize > 0 { player.param("requantize") }
        case "pads.swing-", "pads.swing+":
            player.param("swing", min(1, max(0, ((drums.swing + (id == "pads.swing+" ? 0.05 : -0.05)) * 20).rounded() / 20)))
        case "pads.length":
            if let o = Self.cycle(DrumCatalog.lengthOptions, current: { $0.value == drums.length }) { player.param("length", o.value) }
        case "pads.loop": player.toggleLoop(drums)
        case "pads.repeat": player.repeatOn.toggle()
        case "pads.repeatDiv":
            if let o = Self.cycle(DrumCatalog.repeatOptions, current: { abs($0.value - drums.repeatDivision) < 1e-6 }) { player.param("repeat", o.value) }
        case "pads.undo": if drums.canUndo { player.param("undo") }
        case "pads.double": if drums.length < 16 { player.param("duplicate") }
        case "pads.erasePad": player.eraseOn.toggle()
        case "pads.clear": if drums.noteCount > 0 { player.param("clear") }
        case "pads.lessons": toggle(.list(.lesson), model: model)
        case "pads.lessonOff": player.param("lesson", 0)
        case "pads.listen": player.param("listen", drums.lessonListen ? 0 : 1)
        case "pads.rain": player.rain.toggle()
        case "pads.tempo": if let c = drums.coach { player.param("tempo", c.tempoMode == 0 ? 1 : 0) }
        case "pads.ramp": if let c = drums.coach { player.param("ramp", c.ramp ? 0 : 1) }
        case "pads.progress": player.showProgress.toggle()
        case "pads.stepToggle":
            if let c = LGKeys.shared.stepCursor, c.count == 2 { player.param("step/\(c[1])/\(c[0])") }
        default: moveStepCursor(id, drums: drums)
        }
    }

    /// ⌥ + arrows: the pattern cell (one row per pad with sound or notes; 1 at the bottom).
    private func moveStepCursor(_ id: String, drums: RemoteDrums) {
        let rows = (0..<DrumCatalog.padCount).filter { p in
            (drums.pads.indices.contains(p) && !drums.pads[p].isEmpty) || drums.steps.contains { $0 & (1 << p) != 0 }
        }
        let steps = max(1, drums.steps.count)
        guard !rows.isEmpty else { return }
        guard let c = LGKeys.shared.stepCursor, c.count == 2, let r = rows.firstIndex(of: c[0]) else {
            LGKeys.shared.stepCursor = [rows[0], 0]
            return
        }
        var row = r, step = min(c[1], steps - 1)
        switch id {
        case "pads.stepLeft": step = (step - 1 + steps) % steps
        case "pads.stepRight": step = (step + 1) % steps
        case "pads.stepUp": row = min(rows.count - 1, row + 1)
        case "pads.stepDown": row = max(0, row - 1)
        default: break
        }
        LGKeys.shared.stepCursor = [rows[row], step]
    }

    // MARK: SCRATCH

    private func performScratch(_ id: String, model: AppModel) {
        let scratch = model.visibleSession.scratch
        let pad = model.scratchPad
        if let t = Self.index(id, "scratch.track.") {
            if model.visibleSession.playingSlot[t] != nil { scratch.armPlaying(t) }
            return
        }
        if let i = Self.index(id, "scratch.zoom.") {
            pad.span = ScratchPad.zooms[i].0
            return
        }
        switch id {
        case "scratch.back": model.page = .clips
        case "scratch.cut": pad.setCut(true)
        case "scratch.hold", "scratch.rev", "scratch.fwd":
            guard let info = scratch.remoteState() else { return }
            pad.keyGrab(speed: id == "scratch.fwd" ? 1 : id == "scratch.rev" ? -1 : 0, seconds: info.seconds, loop: info.beats > 0)
        default: break
        }
    }

    // MARK: LANDSCAPES

    private func performScapes(_ id: String, model: AppModel) {
        let session = model.visibleSession
        let all = session.scapes.remote
        let ui = model.scapesUI
        let send: (RemoteCommand) -> Void = { RemoteAdapter.apply($0, to: session) }
        if let i = Self.index(id, "scapes.next."), nexts(all).indices.contains(i) {
            send(RemoteLandscapes.launch(nexts(all)[i].scape))
            return
        }
        if let i = Self.index(id, "scapes.nextTravel."), nexts(all).indices.contains(i) {
            ui.travel(to: nexts(all)[i].scape, all: all, send: send)
            return
        }
        if let i = Self.index(id, "scapes.trail."), trail(all, ui).indices.contains(i) {
            send(RemoteLandscapes.launch(trail(all, ui)[i]))
            return
        }
        let visible = ui.visible(all)
        let marked = ui.marked.flatMap { m in visible.contains(m) ? m : nil }
        let travel = all.travel
        switch id {
        case "scapes.view":
            ui.mode = Self.cycle(LandscapesPage.Mode.allCases, current: { $0 == ui.mode }) ?? .next
            ui.focus = nil
        case "scapes.best": ui.onlyBest.toggle()
        case "scapes.morph": ui.morphing.toggle()
        case "scapes.why":
            // The reason for the step that reaches the marked one from the previous one in the list.
            guard let m = marked, let i = visible.firstIndex(of: m), i > 0,
                  let link = all.links.first(where: { $0.a == visible[i - 1] && $0.b == m }) else { return }
            ui.selected = ui.selected == link.id ? nil : link.id
        case "scapes.mark-", "scapes.mark+":
            guard !visible.isEmpty else { return }
            let d = id == "scapes.mark+" ? 1 : -1
            if let m = marked, let i = visible.firstIndex(of: m) {
                ui.marked = visible[min(visible.count - 1, max(0, i + d))]
            } else {
                // No mark: starts at the current one (or the first).
                ui.marked = all.current.flatMap { visible.contains($0) ? $0 : nil } ?? visible[0]
            }
        case "scapes.launch":
            guard let m = marked else { return }
            if ui.mode == .network {
                send(ui.morphing && all.canMorph == true ? RemoteLandscapes.morph(m) : RemoteLandscapes.launch(m))
                ui.focus = m
            } else {
                send(RemoteLandscapes.launch(m))
            }
        case "scapes.star": if let m = marked { send(RemoteLandscapes.star(m)) }
        case "scapes.travel": if let m = marked { ui.travel(to: m, all: all, send: send) }
        case "scapes.forget":
            guard let m = marked else { return }
            send(RemoteLandscapes.forget(m))
            ui.marked = nil
        case "scapes.zoomIn": LGKeys.shared.commands.send("graph.zoomIn")
        case "scapes.zoomOut": LGKeys.shared.commands.send("graph.zoomOut")
        case "scapes.all": LGKeys.shared.commands.send("graph.all")
        case "travel.panel": ui.showTravel.toggle()
        case "travel.from": toggle(.list(.travelFrom), model: model)
        case "travel.to": toggle(.list(.travelTo), model: model)
        case "travel.play":
            guard let t = travel else { return }
            if t.playing { send(RemoteTravel.stop) } else if t.steps.count > 1 { send(RemoteTravel.start) }
        case "travel.bars":
            guard let t = travel, !t.playing else { return }
            if let b = Self.cycle(RemoteTravel.barChoices, current: { $0 == t.bars }) { send(RemoteTravel.bars(b)) }
        case "travel.intensity-", "travel.intensity+":
            guard let t = travel, !t.playing else { return }
            send(RemoteTravel.intensity(min(1, max(0, ((t.intensity + (id == "travel.intensity+" ? 0.1 : -0.1)) * 10).rounded() / 10))))
        case "travel.interp":
            guard let t = travel, !t.playing else { return }
            if let i = Self.cycle(RemoteTravel.Interp.allCases, current: { $0.rawValue == t.interp }) { send(RemoteTravel.interp(i)) }
        case "morph.left", "morph.right":
            // Like a finger: the crossfader by hand while held; on release, `release`.
            let now = session.scapes.travel.fader ?? travel?.fader ?? 0
            send(RemoteTravel.fader(now + (id == "morph.right" ? 0.05 : -0.05)))
        case "morph.stop": send(RemoteTravel.stop)
        case "morph.bars":
            if let b = Self.cycle(RemoteTravel.morphBarChoices, current: { $0 == (travel?.morphBars ?? 1) }) { send(RemoteTravel.morphBars(b)) }
        default: break
        }
    }

    // MARK: TWO DECKS

    private func performDecks(_ id: String, model: AppModel) {
        let pair = model.deckPair
        switch id {
        case "deck.a": model.showDeck(0)
        case "deck.b": model.showDeck(1)
        case "deck.c": model.showDeck(2)
        case "deck.d": model.showDeck(3)
        case "deck.menu": model.openDeckList(model.deck == 0 ? 1 : model.deck)
        // In the net: along the path to the next or previous song; ⌥↓, all at once.
        case "xf.left" where pair.netOn, "xf.right" where pair.netOn: pair.walkNet(id == "xf.right" ? 0.05 : -0.05)
        case "xf.center" where pair.netOn: pair.centerNet()
        case "deck.key":
            if let c = Self.cycle(DeckPair.KeyChoice.allCases, current: { $0 == pair.keyChoice }) { pair.setKeyChoice(c) }
        case "xf.left", "xf.right":
            // In steps of 5 (held, keeps going), with a magnet at the center.
            var x = ((pair.crossfader + (id == "xf.right" ? 0.05 : -0.05)) * 20).rounded() / 20
            if abs(x - 0.5) < 0.001 { x = 0.5 }
            pair.setCrossfader(x)
        case "xf.center": pair.setCrossfader(0.5)
        case "xf.curve": pair.setCurve(pair.curve == .power ? .cut : .power)
        default: break
        }
    }

    // MARK: SELECT

    private func performSelect(_ id: String, model: AppModel) {
        let session = model.visibleSession
        if let c = Self.cell(id, "sel.") {
            if session.slot(c).status == .ready { model.toggleSelect(c) }
            return
        }
        switch id {
        case "sel.launch": model.group(model.selection.launch())
        case "sel.stop": model.group(model.selection.stop())
        case "sel.vary": model.group(model.selection.hold(true))
        case "sel.latch": model.group(model.selection.setLatched(!model.selection.latched))
        case "sel.mode-", "sel.mode+":
            let ids = PerformCatalog.all.map(\.id)
            if let m = Self.cycle(ids, current: { $0 == session.performMode.rawValue }, step: id == "sel.mode+" ? 1 : -1),
               let mode = PerformMode(rawValue: m) { session.setPerformMode(mode) }
        case "sel.size":
            if let s = Self.cycle(SelectionBar.sizes.map(\.0), current: { $0 == session.stutterDivision }) { session.setStutterDivision(s) }
        case "sel.fx0", "sel.fx1":
            let i = id == "sel.fx1" ? 1 : 0
            let other = model.selection.fxKinds[1 - i]
            let ids = EffectCatalog.all.map(\.id).filter { $0 != other }
            if let k = Self.cycle(ids, current: { $0 == model.selection.fxKinds[i] }) { model.group(model.selection.setEffect(i, kind: k)) }
        case "sel.amount0-", "sel.amount0+", "sel.amount1-", "sel.amount1+":
            let i = id.hasPrefix("sel.amount1") ? 1 : 0
            let v = ((model.selection.fxAmounts[i] + (id.hasSuffix("+") ? 0.05 : -0.05)) * 20).rounded() / 20
            model.group(model.selection.setAmount(i, min(1, max(0, v))))
        case "sel.clear": model.group(model.selection.clear())
        default: break
        }
    }

    // MARK: Menu of a clip

    private func performSlot(_ id: String, _ c: SlotID, model: AppModel) {
        let session = model.visibleSession
        let info = session.slot(c)
        let ready = info.status == .ready
        switch id {
        case "slot.load": closeThen { model.chooseAudio(for: c) }
        case "slot.scratch":
            guard ready else { return }
            panel = nil
            model.openScratch(c)
        case "slot.distinct":
            guard session.dupes.mark(c) != nil else { return }
            panel = nil
            session.dupes.replace(c)
        case "slot.kind":
            guard info.path != nil else { return }
            let kinds: [SampleKind?] = [nil, .loop, .oneShot]
            if let k = Self.cycle(kinds, current: { $0 == info.kindOverride }) { session.setKindOverride(k, for: c) }
        case "slot.autoPitch":
            guard info.path != nil else { return }
            session.setAutoPitch(!info.autoPitch, for: c)
        case "slot.finder":
            guard let p = info.path else { return }
            panel = nil
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
        case "slot.copy":
            guard info.path != nil else { return }
            panel = nil
            Self.copyAnalysis(session, c)
        case "slot.arm":
            guard ready else { return }
            panel = nil
            session.drums.toggleArm(c)
        case "slot.mark":
            guard ready else { return }
            panel = nil
            model.toggleSelect(c)
        case "slot.clear":
            guard info.status != .empty else { return }
            panel = nil
            session.clear(c)
        case "slot.degree-", "slot.degree+", "slot.degree0":
            guard info.path != nil else { return }
            session.setDegree(id == "slot.degree0" ? 0 : info.degree + (id == "slot.degree+" ? 1 : -1), for: c)
        case "slot.scale":
            if let s = Self.cycle(ScaleKind.allCases, current: { $0 == session.scale }) { session.setScale(s) }
        case "slot.morph":
            guard ready, session.clipMorph.morph(to: c) else { return }
            panel = nil
        case "slot.morphBars":
            session.clipMorph.bars = Self.cycle(SlotPanel.morphBarChoices, current: { $0 == session.clipMorph.bars }) ?? 8
        case "slot.listen": model.toggleListen(c)
        case "slot.variant": session.cycleVariant(c)
        case "slot.clone": session.cloner.clone(c)
        case "slot.seq": openSequence(c.track, session: session)
        case "slot.rename":
            panel = nil
            renaming = c.track
        case "slot.sort":
            panel = nil
            session.sortByDensity(tracks: [c.track])
        default: break
        }
    }

    /// “Copy analysis (JSON)”, as in the right click.
    static func copyAnalysis(_ session: SessionController, _ id: SlotID) {
        let info = session.slot(id)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Dump: Encodable { let path: String?; let analysis: SampleAnalysis?; let plan: WarpPlan? }
        if let data = try? enc.encode(Dump(path: info.path, analysis: info.analysis, plan: info.plan)),
           let text = String(data: data, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // MARK: Lists

    struct ListEntry {
        var title: String
        var checked = false
        /// Section title: not selectable.
        var header = false
        var run: () -> Void = {}
    }

    func listEntries(_ kind: Panel.ListKind, model: AppModel) -> [ListEntry] {
        let player = model.player
        let session = model.visibleSession
        switch kind {
        case .kit:
            let drums = RemoteAdapter.drums(session)
            var out = [ListEntry(title: "Kits", header: true)]
            out += drums.kits.enumerated().map { i, name in
                ListEntry(title: name, checked: name == drums.kit) { player.param("kit", Double(i)) }
            }
            if let a = drums.slices?.armed, a.count == 2, let name = drums.slices?.armedName {
                out.append(ListEntry(title: "Slice the armed clip: \(name)") { player.activateArmed() })
            }
            if !drums.sliceSources.isEmpty {
                for (title, mode) in [("Slice a clip by its hits", 1.0), ("Slice a clip into 16 equal parts", 2.0)] {
                    out.append(ListEntry(title: title, header: true))
                    out += drums.sliceSources.map { s in
                        ListEntry(title: "\(s.track + 1)·\(s.scene + 1)  \(s.name)") { player.param("slice/\(s.track)/\(s.scene)", mode) }
                    }
                }
            }
            return out
        case .lesson:
            let drums = RemoteAdapter.drums(session)
            var out = [ListEntry(title: "No lesson", checked: drums.lesson == nil) { player.param("lesson", 0) }]
            if drums.slices?.source != nil, let name = drums.slices?.name {
                out.append(ListEntry(title: "Rebuild: \(name)", checked: drums.lesson == DrumCatalog.sliceLessonID) {
                    player.param("lesson", Double(DrumCatalog.sliceLessonID))
                })
            }
            for lv in 1...DrumCatalog.levels.count {
                out.append(ListEntry(title: "Level \(lv) · \(DrumCatalog.levels[lv - 1])", header: true))
                out += DrumCatalog.lessons(level: lv).map { l in
                    ListEntry(title: "\(l.title) · \(Int(l.bpm)) BPM", checked: drums.lesson == l.id) { player.param("lesson", Double(l.id)) }
                }
            }
            return out
        case .decks:
            let d = model.loadTarget, L = DeckPair.letters[d]
            var out = [ListEntry(title: d == 1 ? "Together with A, at its tempo" : "Background: its drums, underneath what's playing", header: true)]
            out += model.savedSessions.filter { $0 != model.currentURL }.map { url in
                ListEntry(title: url.deletingPathExtension().lastPathComponent, checked: url == model.deckURL(d)) { if d != 1 || model.confirmDiscardB() { model.loadDeck(d, url) } }
            }
            out.append(ListEntry(title: "Mashups (Music › LoopGrid › Mashups)", header: true))
            if model.hasB, model.currentURL != nil, model.deckBURL != nil {
                out.append(ListEntry(title: "Save this one: \(model.deckATitle) + \(model.deckBTitle ?? "")") { model.saveMashup() })
            }
            if d == 1, model.isDirtyB, let b = model.deckBTitle {
                out.append(ListEntry(title: "Save deck B's session: \(b)") { model.saveB() })
            }
            out += model.savedMashups.map { url in
                ListEntry(title: url.deletingPathExtension().lastPathComponent) { if model.confirmDiscardB() { model.openMashup(url) } }
            }
            if model.deckPair.session(d) != nil {
                out.append(ListEntry(title: "Deck \(L)", header: true))
                out.append(ListEntry(title: "Remove the song from deck \(L)") { if d != 1 || model.confirmDiscardB() { model.removeDeck(d) } })
            }
            return out
        case .travelFrom, .travelTo:
            let all = session.scapes.remote
            let chosen = kind == .travelFrom ? all.travel?.from : all.travel?.to
            return all.scapes.reversed().map { s in
                ListEntry(title: "#\(s.number) · \(s.key) · \(s.trackCount) tracks\(s.isBest ? " ★" : "")", checked: chosen == s.id) {
                    RemoteAdapter.apply(kind == .travelFrom ? RemoteTravel.from(s.id) : RemoteTravel.to(s.id), to: session)
                }
            }
        }
    }
}
