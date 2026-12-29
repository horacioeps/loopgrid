import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// LANDSCAPES › Arrange: a timeline with a lane per track. You put a landscape and it proposes the next one,
/// dimmed at the end of the timeline: ⇥ accepts it. Below, other ways to go on and the saved landscapes.
struct ArrangePage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var arranger: Arranger
    @ObservedObject var scapes: LandscapeRecorder

    private let laneHeight: CGFloat = 26
    private let barWidth: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: lgs(10)) {
            toolbar
            timeline
            nexts
            Divider()
            saved
        }
        .foregroundColor(Palette.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { if arranger.nexts.isEmpty { arranger.suggest() } }
    }

    private var toolbar: some View {
        let chosen = arranger.selected != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if arranger.playing { chip("arr.play", "Stop following", on: true) } else { chip("arr.play", chosen ? "Play from here" : "Play") }
                chip("arr.now", "Add what's playing")
                chip("arr.four", "Four more")
                chip("arr.undo", "Undo").opacity(arranger.canUndo ? 1 : 0.4)
                chip("arr.audio", model.arrangeUI.saving ? "Saving…" : "Save as audio").opacity(arranger.blocks.isEmpty ? 0.4 : 1)
                Spacer(minLength: 0)
                Text(length).font(.lg(size: 11).monospacedDigit()).foregroundColor(Palette.secondary)
                    .lgHelp("How long the arrangement is, at the session's tempo.")
            }
            HStack(spacing: 6) {
                chip("arr.prev", "◀")
                chip("arr.next", "▶")
                Group {
                    chip("arr.bars", block.map { "\($0.bars) \($0.bars == 1 ? "bar" : "bars")" } ?? "Bars")
                    chip("arr.left", "Move left")
                    chip("arr.right", "Move right")
                    chip("arr.copy", "Duplicate")
                    chip("arr.delete", "Delete")
                }
                .opacity(chosen ? 1 : 0.4)
                Spacer(minLength: 0)
                Text(model.arrangeUI.message.isEmpty ? (chosen ? "New landscapes go after the chosen block" : "New landscapes go at the end") : model.arrangeUI.message)
                    .font(.lg(size: 11)).foregroundColor(Palette.secondary).lineLimit(1)
            }
        }
    }

    private var block: Arrangement.Block? { arranger.blocks.first { $0.id == arranger.selected } }

    private var length: String {
        let s = Int((Double(arranger.bars * 4) * 60 / session.bpm).rounded())
        return "\(arranger.blocks.count) blocks · \(arranger.bars) bars · \(s / 60):\(String(format: "%02d", s % 60))"
    }

    // MARK: Timeline

    private var timeline: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .trailing, spacing: 2) {
                Text("bar").font(.lg(size: 9)).foregroundColor(Palette.secondary).frame(height: lgs(14))
                ForEach(0..<SessionController.tracks, id: \.self) { t in
                    Text(session.mix[t].title).font(.lg(size: 10)).lineLimit(1).frame(width: lgs(96), height: lgs(laneHeight), alignment: .trailing)
                        .foregroundColor(Palette.secondary)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 2) {
                        let starts = arranger.blocks.reduce(into: [1]) { $0.append($0.last! + $1.bars) }
                        ForEach(Array(arranger.blocks.enumerated()), id: \.element.id) { i, b in column(b, at: starts[i], index: i) }
                        if arranger.selected == nil, let n = arranger.nexts.first { ghost(n).id("end") }
                    }
                    .padding(.bottom, 10)
                }
                .onChange(of: arranger.blocks.count) { old, new in
                    if new > old { withAnimation { arranger.selected.map { proxy.scrollTo($0) } ?? proxy.scrollTo("end") } }
                }
                .onChange(of: arranger.playingBlock) { _, i in if let i, arranger.blocks.indices.contains(i) { withAnimation { proxy.scrollTo(arranger.blocks[i].id) } } }
            }
        }
    }

    private func width(_ bars: Int) -> CGFloat { lgs(max(30, CGFloat(bars) * barWidth)) }

    private func column(_ b: Arrangement.Block, at bar: Int, index: Int) -> some View {
        let on = arranger.selected == b.id, playing = arranger.playingBlock == index
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(bar)").font(.lg(size: 9).monospacedDigit()).foregroundColor(playing ? Palette.playing : Palette.secondary).frame(height: lgs(14))
            lanes(b.parts, width: width(b.bars), dim: false)
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Palette.queued : playing ? Palette.playing : .clear, lineWidth: 2).padding(-1))
        .contentShape(Rectangle())
        .onTapGesture { arranger.select(b.id) }
        .lgHelp("Bar \(bar), \(b.bars) bars. " + names(b.parts) + (arranger.missing(b) > 0 ? "\n\(arranger.missing(b)) of its clips are no longer in the session." : "") + "\nClick: choose it.")
        .contextMenu {
            Button("Play from here") { arranger.play(from: b.id) }
            Menu("Bars") { ForEach(Arranger.barChoices, id: \.self) { n in Button("\(n)") { arranger.setBars(b.id, n) } } }
            Button("Duplicate") { arranger.duplicate(b.id) }
            Button("Delete") { arranger.remove(b.id) }
        }
        .id(b.id)
    }

    private func ghost(_ n: Arranger.Next) -> some View {
        Button { arranger.accept(n) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) { Text(n.move.title).font(.lg(size: 9, weight: .semibold)); KeyHint(.ui("arr.accept")) }.frame(height: lgs(14))
                lanes(n.parts, width: max(width(n.bars), lgs(74)), dim: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .lgHelp("What LoopGrid would put next (⇥ accepts it): \(n.why).")
    }

    private func lanes(_ parts: [Landscape.Part?], width: CGFloat, dim: Bool) -> some View {
        ForEach(0..<SessionController.tracks, id: \.self) { t in
            let p = parts.indices.contains(t) ? parts[t] : nil
            RoundedRectangle(cornerRadius: 2)
                .fill(p == nil ? Palette.emptySlot.opacity(0.5) : Color.lgHue(LoopGridPalette.hue(t), saturation: 0.55, brightness: 0.7))
                .overlay(alignment: .leading) {
                    if let p { Text(short(p.name, t)).font(.lg(size: 9)).foregroundColor(.black).lineLimit(1).padding(.horizontal, 3) }
                }
                .frame(width: width, height: lgs(laneHeight))
                .opacity(dim && p != nil ? 0.38 : 1)
        }
    }

    /// The name without the song nor the track, which are the same in the whole lane: «3 (sparse)».
    private func short(_ name: String, _ track: Int) -> String {
        var n = SlotInfo.displayName(name)
        let title = (model.deckTitle(model.deck) ?? "").replacingOccurrences(of: #" \(v\d+\)$"#, with: "", options: .regularExpression)
        for p in [title, session.mix[track].title] where !p.isEmpty && n.lowercased().hasPrefix(p.lowercased() + " ") { n = String(n.dropFirst(p.count + 1)) }
        return n
    }

    private func names(_ parts: [Landscape.Part?]) -> String {
        let list = parts.enumerated().compactMap { t, p in p.map { "\(session.mix[t].title): \(short($0.name, t))" } }
        return list.isEmpty ? "Silence." : list.joined(separator: " · ")
    }

    // MARK: Suggestions

    private var nexts: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(arranger.blocks.isEmpty ? "How to start" : "How to go on").font(.lg(size: 13, weight: .semibold))
                    .lgHelp("Each one goes a different way: more energy, less, the same, or back to something that already played.")
                chip("arr.more", "Others")
                Spacer(minLength: 0)
            }
            if arranger.nexts.isEmpty {
                Text(session.isBusy ? "Waiting for the clips to load…" : "No suggestions: the session needs clips.").font(.lg(size: 12)).foregroundColor(Palette.secondary)
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(arranger.nexts.enumerated()), id: \.element.id) { i, n in
                    Button { arranger.accept(n) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Text(n.move.title).font(.lg(size: 12, weight: .semibold))
                                Text("\(n.score)").font(.lg(size: 12).monospacedDigit())
                                Spacer(minLength: 0)
                                KeyHint(.ui("arr.next.\(i)"))
                            }
                            GeneratePage.Dots(scape: Landscape(id: 0, parts: n.parts, bpm: 0, key: "", fx: 0, stars: 0, favorite: false, first: .distantPast, seen: 0, source: ""))
                            Text(n.why).font(.lg(size: 10)).foregroundColor(Palette.secondary).multilineTextAlignment(.leading).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, minHeight: lgs(84), alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Palette.panel))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .lgHelp("Adds it, \(n.bars) bars. " + names(n.parts))
                }
            }
        }
    }

    // MARK: Saved landscapes

    private var saved: some View {
        let list = scapes.scapes.filter { !scapes.scenes($0).contains(-2) }
        return VStack(alignment: .leading, spacing: 5) {
            Text("Your landscapes").font(.lg(size: 13, weight: .semibold))
                .lgHelp("The ones in “Ready”. Click one to add it to the arrangement.")
            if list.isEmpty { Text("None yet: the ones that play in this song are saved here.").font(.lg(size: 12)).foregroundColor(Palette.secondary) }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: lgs(150)), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(list) { s in
                        Button { arranger.add(s.parts, bars: 8) } label: {
                            HStack(spacing: 6) {
                                Text(s.title.map(EnglishNames.track) ?? "#\(s.id)").font(.lg(size: 11)).lineLimit(1)
                                Spacer(minLength: 0)
                                GeneratePage.Dots(scape: s)
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Palette.panel))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .lgHelp("Adds this landscape, 8 bars. " + names(s.parts))
                    }
                }
            }
            .frame(minHeight: lgs(60))
        }
    }

    private func chip(_ id: String, _ title: String, on: Bool = false) -> some View {
        Button { model.performArrange(id) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip(on: on) }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }
}

/// What the Arrange screen says about itself.
final class ArrangeUI: ObservableObject {
    @Published var message = ""
    @Published var saving = false
}

extension AppModel {
    func performArrange(_ id: String) {
        let session = visibleSession, a = session.arranger
        if let i = KeyboardMap.index(id, "arr.next.") {
            if a.nexts.indices.contains(i) { a.accept(a.nexts[i]) }
            return
        }
        arrangeUI.message = ""
        let i = a.blocks.firstIndex { $0.id == a.selected }
        switch id {
        case "arr.play":
            if a.playing { a.stop() } else if !a.play() { arrangeUI.message = a.blocks.isEmpty ? "Put a landscape first" : "None of these clips is in the session" }
        case "arr.now": if a.addPlaying() == nil { arrangeUI.message = "Nothing is playing" }
        case "arr.accept": a.go(1)
        case "arr.four": a.go(4)
        case "arr.more": a.more()
        case "arr.undo": a.undo()
        case "arr.audio": saveArrangement()
        case "arr.prev", "arr.next":
            guard !a.blocks.isEmpty else { return }
            let j = id == "arr.prev" ? (i ?? a.blocks.count) - 1 : (i ?? -1) + 1
            // Past the last one, none: what is added goes at the end again.
            if a.blocks.indices.contains(j) { a.select(a.blocks[j].id) } else if i != nil, id == "arr.next" { a.select(nil) }
        case "arr.bars":
            guard let i, let b = KeyboardMap.cycle(Arranger.barChoices, current: { $0 == a.blocks[i].bars }) else { return }
            a.setBars(a.blocks[i].id, b)
        case "arr.left": if let s = a.selected { a.move(s, by: -1) }
        case "arr.right": if let s = a.selected { a.move(s, by: 1) }
        case "arr.copy": if let s = a.selected { a.duplicate(s) }
        case "arr.delete": if let s = a.selected { a.remove(s) }
        default: break
        }
    }

    /// The arrangement to a WAV in Compartidos, without playing it.
    private func saveArrangement() {
        let session = visibleSession, blocks = session.arranger.blocks, file = session.snapshot(), ui = arrangeUI
        guard !blocks.isEmpty, !ui.saving else { return }
        ui.saving = true
        ui.message = "Playing it in silence, faster than real time…"
        let title = (deckTitle(deck) ?? "LoopGrid").replacingOccurrences(of: "/", with: "-"), stamp = Self.dateStamp()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { () -> URL in
                let audio = try ArrangementRender.audio(file: file, blocks: blocks)
                try FileManager.default.createDirectory(at: ShareModel.directory, withIntermediateDirectories: true)
                let base = "\(title) arrangement \(stamp)"
                let n = (1...999).first { !FileManager.default.fileExists(atPath: ShareModel.directory.appendingPathComponent("\(base)\($0 == 1 ? "" : " \($0)").wav").path) } ?? 999
                let url = ShareModel.directory.appendingPathComponent("\(base)\(n == 1 ? "" : " \(n)").wav")
                try AudioIO.writeWAV(audio, to: url)
                return url
            }
            DispatchQueue.main.async {
                ui.saving = false
                switch r {
                case .success(let url):
                    ui.message = "Saved in Music › LoopGrid › Compartidos"
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .failure(let e): ui.message = "Could not save it: \(e)"
                }
            }
        }
    }
}
