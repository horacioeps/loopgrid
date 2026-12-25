import LoopGridRemote
import SwiftUI

/// Modo lluvia: las notas de la lección caen hacia la raya de abajo, una columna por pad (en el
/// orden de los pads, de izquierda a derecha). Las rayas horizontales son la rejilla de la
/// lección (tiempos, compases y su cuantización). Al pasar por la raya, cada nota se pinta según
/// cómo fue: verde justa, ámbar pronto o tarde, roja sin tocar; los golpes de más, aspa roja.
struct LessonRain: View {
    let drums: RemoteDrums
    let lesson: DrumCatalog.Lesson
    @ObservedObject var live: PadsLive
    let m: DrumsMetrics

    var body: some View {
        let _ = LGTextScale.shared.factor // el Canvas pinta letra .lg: que se redibuje al cambiarla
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
        // Un compás a la vista por encima de la raya (dos si la lección es lenta de leer).
        let ahead = 4.0
        let pxPerBeat = max(10, hitY / CGFloat(ahead))
        let below = Double((size.height - hitY) / pxPerBeat)
        let lo = b - below, hi = b + ahead + 0.25
        func y(_ beat: Double) -> CGFloat { hitY - CGFloat(beat - b) * pxPerBeat }

        // Rejilla: cuantización de la lección (tenue), tiempos y compases (desde `start`).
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
        // Columnas.
        for i in 1..<max(1, lanes.count) {
            gc.fill(Path(CGRect(x: CGFloat(i) * laneW - 0.5, y: 0, width: 1, height: size.height)), with: .color(Color.lgVeil(0.06)))
        }

        // Notas de las vueltas que se ven.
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
        // Golpes de más: aspa en su columna.
        for e in extras where e.beat >= lo && e.beat <= hi {
            guard let lane = lanes.firstIndex(of: e.pad) else { continue }
            let cx = CGFloat(lane) * laneW + laneW / 2, cy = y(e.beat), r: CGFloat = 5
            var x = Path()
            x.move(to: CGPoint(x: cx - r, y: cy - r)); x.addLine(to: CGPoint(x: cx + r, y: cy + r))
            x.move(to: CGPoint(x: cx + r, y: cy - r)); x.addLine(to: CGPoint(x: cx - r, y: cy + r))
            gc.stroke(x, with: .color(PadsColor.rec), lineWidth: 2)
        }

        // Raya de golpe y etiquetas de cada columna (pad, dedo y tecla).
        gc.fill(Path(CGRect(x: 0, y: hitY - 1.5, width: size.width, height: 3)), with: .color(PadsColor.amber.opacity(0.9)))
        gc.fill(Path(CGRect(x: 0, y: hitY + 2, width: size.width, height: size.height - hitY - 2)), with: .color(PadsColor.panel))
        for (i, pad) in lanes.enumerated() {
            var name = names.indices.contains(pad) && !names[pad].isEmpty ? names[pad] : "\(pad + 1)"
            if name.hasPrefix("Trozo ") { name = "T" + name.dropFirst(6) } // columnas estrechas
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
        // Cuenta atrás hasta que empieza a contar.
        if b < start, start - b <= 8 {
            let left = Int((start - b).rounded(.up))
            gc.draw(Text("\(left)").font(.lg(size: m.font * 3, weight: .heavy)).foregroundColor(PadsColor.amber.opacity(0.8)),
                    at: CGPoint(x: size.width / 2, y: hitY / 2))
        }
    }
}

/// Mejor nota y tempo alcanzado por lección y día (lo guarda quien suena: el Mac o el iPad).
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
            Text("Progreso por días").font(.lg(size: m.font + 2, weight: .bold))
            if ids.isEmpty {
                Text("Aún no hay vueltas tocadas. Cada vuelta acabada de una lección cuenta.")
                    .foregroundColor(PadsColor.secondary)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
                        GridRow {
                            Text("Lección").foregroundColor(PadsColor.secondary)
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
                Text("Arriba la nota del día (con dos vueltas o más); abajo el tempo más alto con una vuelta al 90 %.")
                    .font(.lg(size: m.font - 2)).foregroundColor(PadsColor.secondary)
            }
        }
        .padding(14)
        .frame(minWidth: m.compact ? 300 : 460, minHeight: 200, alignment: .topLeading)
        .foregroundColor(PadsColor.text)
        .background(PadsColor.panel)
    }

    private func title(_ id: Int) -> String {
        id == DrumCatalog.sliceLessonID ? "Reconstruir un clip" : (DrumCatalog.lesson(id)?.title ?? "Lección \(id)")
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
