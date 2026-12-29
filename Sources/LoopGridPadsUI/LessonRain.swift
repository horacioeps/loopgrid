import LoopGridRemote
import SwiftUI

/// Rain mode: the lesson's notes fall towards the line at the bottom, one column per pad (in
/// pad order, left to right). The horizontal lines are the lesson's
/// grid (beats, bars and its quantization). On crossing the line, each note is coloured by
/// how it went: green on time, amber early or late, red not played; extra hits, a red cross.
struct LessonRain: View {
    let drums: RemoteDrums
    let lesson: DrumCatalog.Lesson
    @ObservedObject var live: PadsLive
    let m: DrumsMetrics

    var body: some View {
        let _ = LGTextScale.shared.factor // the Canvas draws .lg text: redraw it when that changes
        let names = drums.pads
        let notes = lesson.notes
        let lanes = Array(Set(notes.map { $0.pad(names: names) })).sorted { ($0 % 4, $0 / 4) < ($1 % 4, $1 / 4) }
        let fingers = DrumCatalog.fingering(lesson, names: names, bpm: drums.coach?.target)
        let marks = Dictionary(drums.coach?.marks.filter { $0.kind != .extra }.map { (Self.key($0.pad, $0.beat), $0) } ?? [],
                               uniquingKeysWith: { a, _ in a })
        let extras = drums.coach?.marks.filter { $0.kind == .extra } ?? []
        let bpm = drums.coach?.bpm ?? 120
        let start = drums.coach?.start ?? 0
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !live.playing)) { ctx in
            Canvas { gc, size in
                let b = live.beat(at: ctx.date, bpm: bpm)
                draw(gc, size, beat: b, start: start, lanes: lanes, notes: notes, names: names, fingers: fingers,
                     marks: marks, extras: extras)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    static func key(_ pad: Int, _ beat: Double) -> Int { pad * 10_000_000 + Int((beat * 1000).rounded()) }

    private func draw(_ gc: GraphicsContext, _ size: CGSize, beat b: Double, start: Double, lanes: [Int],
                      notes: [DrumCatalog.Lesson.Note], names: [String], fingers: [Int: DrumCatalog.Finger],
                      marks: [Int: LessonMark], extras: [LessonMark]) {
        gc.fill(Path(CGRect(origin: .zero, size: size)), with: .color(PadsColor.empty))
        guard !lanes.isEmpty else { return }
        let labelH: CGFloat = m.compact ? 26 : 36
        let hitY = size.height - labelH - 4
        let laneW = size.width / CGFloat(lanes.count)
        // One bar visible above the line (two if the lesson is slow to read).
        let ahead = 4.0
        let pxPerBeat = max(10, hitY / CGFloat(ahead))
        let below = Double((size.height - hitY) / pxPerBeat)
        let lo = b - below, hi = b + ahead + 0.25
        func y(_ beat: Double) -> CGFloat { hitY - CGFloat(beat - b) * pxPerBeat }

        // Grid: the lesson's quantization (faint), beats and bars (from `start`).
        for d in lesson.divisions where d < 1 {
            var k = ((lo - start) / d).rounded(.down)
            while start + k * d <= hi {
                let yy = y(start + k * d)
                gc.fill(Path(CGRect(x: 0, y: yy, width: size.width, height: 0.5)), with: .color(Color.lgVeil(0.05)))
                k += 1
            }
        }
        var k = ((lo - start)).rounded(.down)
        while start + k <= hi {
            let yy = y(start + k)
            let bar = Int(k) % 4 == 0
            gc.fill(Path(CGRect(x: 0, y: yy - (bar ? 1 : 0.5), width: size.width, height: bar ? 2 : 1)),
                    with: .color(Color.lgVeil(bar ? 0.22 : 0.10)))
            k += 1
        }
        // Columns.
        for i in 1..<max(1, lanes.count) {
            gc.fill(Path(CGRect(x: CGFloat(i) * laneW - 0.5, y: 0, width: 1, height: size.height)), with: .color(Color.lgVeil(0.06)))
        }

        // Notes of the passes in view.
        let len = lesson.beats
        let firstPass = max(0, Int(((lo - start) / len).rounded(.down)))
        let lastPass = max(0, Int(((hi - start) / len).rounded(.down)))
        let noteH = max(5, min(14, pxPerBeat * 0.12))
        if firstPass <= lastPass {
            for p in firstPass...lastPass {
                for n in notes {
                    let at = start + Double(p) * len + n.beat
                    guard at >= lo - 0.1, at <= hi else { continue }
                    let pad = n.pad(names: names)
                    guard let lane = lanes.firstIndex(of: pad) else { continue }
                    let inset: CGFloat = n.ghost ? laneW * 0.28 : laneW * 0.1
                    let rect = CGRect(x: CGFloat(lane) * laneW + inset, y: y(at) - noteH / 2, width: laneW - 2 * inset,
                                      height: n.ghost ? noteH * 0.7 : noteH)
                    let shape = Path(roundedRect: rect, cornerRadius: noteH / 3)
                    let hue = PadsColor.hue(names.indices.contains(pad) ? names[pad] : "", index: pad) ?? 0.08
                    if let mk = marks[Self.key(pad, at)] {
                        switch mk.kind {
                        case .perfect: gc.fill(shape, with: .color(PadsColor.green))
                        case .early, .late: gc.fill(shape, with: .color(PadsColor.amber))
                        case .missed: gc.stroke(shape, with: .color(PadsColor.rec), lineWidth: 2)
                        case .extra: break
                        }
                    } else {
                        let base = Color(hue: hue, saturation: n.accent ? 0.75 : 0.55, brightness: n.ghost ? 0.55 : (n.accent ? 1 : 0.85))
                        gc.fill(shape, with: .color(base.opacity(at < b - 0.15 ? 0.35 : 1)))
                    }
                }
            }
        }
        // Extra hits: a cross in their column.
        for e in extras where e.beat >= lo && e.beat <= hi {
            guard let lane = lanes.firstIndex(of: e.pad) else { continue }
            let cx = CGFloat(lane) * laneW + laneW / 2, cy = y(e.beat), r: CGFloat = 5
            var x = Path()
            x.move(to: CGPoint(x: cx - r, y: cy - r)); x.addLine(to: CGPoint(x: cx + r, y: cy + r))
            x.move(to: CGPoint(x: cx + r, y: cy - r)); x.addLine(to: CGPoint(x: cx - r, y: cy + r))
            gc.stroke(x, with: .color(PadsColor.rec), lineWidth: 2)
        }

        // Hit line and labels for each column (pad, finger and key).
        gc.fill(Path(CGRect(x: 0, y: hitY - 1.5, width: size.width, height: 3)), with: .color(PadsColor.amber.opacity(0.9)))
        gc.fill(Path(CGRect(x: 0, y: hitY + 2, width: size.width, height: size.height - hitY - 2)), with: .color(PadsColor.panel))
        for (i, pad) in lanes.enumerated() {
            var name = names.indices.contains(pad) && !names[pad].isEmpty ? names[pad] : "\(pad + 1)"
            if name.hasPrefix("Slice ") { name = "S" + name.dropFirst(6) } // narrow columns
            var label = name
            if m.showKeys { label += " · " + DrumCatalog.keyLabels[pad] }
            let rect = CGRect(x: CGFloat(i) * laneW + 2, y: hitY + 3, width: laneW - 4, height: labelH / 2)
            gc.draw(Text(label).font(.lg(size: max(8, m.font - 2), weight: .semibold)).foregroundColor(PadsColor.text), in: rect)
            if let f = fingers[pad] {
                let fr = CGRect(x: CGFloat(i) * laneW + 2, y: hitY + 3 + labelH / 2, width: laneW - 4, height: labelH / 2)
                gc.draw(Text(m.compact ? f.shortTitle : f.title).font(.lg(size: max(7, m.font - 3)))
                            .foregroundColor(f.hand == .left ? PadsColor.leftHand : PadsColor.rightHand), in: fr)
            }
        }
        // Countdown until counting starts.
        if b < start, start - b <= 8 {
            let left = Int((start - b).rounded(.up))
            gc.draw(Text("\(left)").font(.lg(size: m.font * 3, weight: .heavy)).foregroundColor(PadsColor.amber.opacity(0.8)),
                    at: CGPoint(x: size.width / 2, y: hitY / 2))
        }
    }
}

/// Best score and tempo reached per lesson and day (kept by whoever plays: the Mac or the iPad).
struct LessonProgressView: View {
    let progress: [LessonDay]
    let current: Int?
    let m: DrumsMetrics

    var body: some View {
        let days = Array(Set(progress.map(\.day))).sorted().suffix(m.compact ? 5 : 10)
        let ids = Array(Set(progress.filter { days.contains($0.day) }.map(\.lesson))).sorted { a, b in
            if a == current { return true }
            if b == current { return false }
            return a < b
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Progress by day").font(.lg(size: m.font + 2, weight: .bold))
            if ids.isEmpty {
                Text("No passes played yet. Every finished pass of a lesson counts.")
                    .foregroundColor(PadsColor.secondary)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
                        GridRow {
                            Text("Lesson").foregroundColor(PadsColor.secondary)
                            ForEach(days, id: \.self) { d in
                                Text(Self.shortDay(d)).foregroundColor(PadsColor.secondary).monospacedDigit()
                            }
                        }
                        ForEach(ids, id: \.self) { id in
                            GridRow {
                                Text(title(id)).lgFit().frame(maxWidth: m.compact ? 110 : 220, alignment: .leading)
                                    .fontWeight(id == current ? .bold : .regular)
                                ForEach(days, id: \.self) { d in cell(progress.first { $0.lesson == id && $0.day == d }) }
                            }
                        }
                    }
                    .font(.lg(size: m.font - 1))
                }
                Text("Top: the day's score (with two passes or more); bottom: the highest tempo with a pass at 90%.")
                    .font(.lg(size: m.font - 2)).foregroundColor(PadsColor.secondary)
            }
        }
        .padding(14)
        .frame(minWidth: m.compact ? 300 : 460, minHeight: 200, alignment: .topLeading)
        .foregroundColor(PadsColor.text)
        .background(PadsColor.panel)
    }

    private func title(_ id: Int) -> String {
        id == DrumCatalog.sliceLessonID ? "Rebuild a clip" : (DrumCatalog.lesson(id)?.title ?? "Lesson \(id)")
    }

    @ViewBuilder private func cell(_ e: LessonDay?) -> some View {
        if let e {
            VStack(spacing: 0) {
                Text(e.passes >= 2 && e.score > 0 ? "\(e.score)%" : "·").fontWeight(.semibold)
                    .foregroundColor(e.score >= 90 ? PadsColor.green : (e.score >= 60 ? PadsColor.amber : PadsColor.secondary))
                Text(e.bpm > 0 ? "\(Int(e.bpm))" : "–").font(.lg(size: m.font - 3)).foregroundColor(PadsColor.secondary)
            }
            .monospacedDigit()
            .frame(minWidth: 40)
            .padding(.vertical, 2)
            .background(Color.lgVeil(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            Text("").frame(minWidth: 40)
        }
    }

    /// "2026-11-14" → "14/11".
    static func shortDay(_ d: String) -> String {
        let p = d.split(separator: "-")
        return p.count == 3 ? "\(p[2])/\(p[1])" : d
    }
}
