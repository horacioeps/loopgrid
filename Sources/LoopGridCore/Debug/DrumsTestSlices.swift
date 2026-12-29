import Foundation
import LoopGridRemote

/// `drums-test`, second part: slices by onsets (cuts, reconstruction, tempo change) and
/// lessons (catalog, fingers, tempo ramp-up and score).
extension DrumsTest {
    // MARK: - Material

    /// A test hit: 0 kick, 1 snare, 2 hi-hat. 0.2 ms attack.
    struct Hit {
        var beat: Double
        var kind: Int
        var gain: Float
    }

    /// Synthetic loop with the hits in `hits` over a soft pad (220 Hz at −34 dB), so that
    /// the silence between hits is not zero. Returns the audio and the frame of each hit.
    static func attackLoop(bpm: Double, beats: Double, hits: [Hit]) -> (buffer: StereoBuffer, frames: [Int]) {
        let fpb = framesPerBeat(bpm)
        let total = Int((beats * fpb).rounded())
        var out = [Float](repeating: 0, count: total)
        for i in 0..<total { out[i] = Float(sin(2 * .pi * 220 * Double(i) / sr)) * 0.02 }
        var rng = Synth.RNG(state: 99)
        let ramp = Int(0.0002 * sr)
        var frames: [Int] = []
        for h in hits {
            let s = Int((h.beat * fpb).rounded())
            frames.append(s)
            var prev: Float = 0
            let len = h.kind == 0 ? Int(0.2 * sr) : (h.kind == 1 ? Int(0.15 * sr) : Int(0.05 * sr))
            for i in 0..<len {
                let t = Double(i) / sr
                var v: Float
                switch h.kind {
                case 0:
                    let f = 50 + 100 * exp(-t * 30)
                    v = Float(sin(2 * .pi * f * t) * exp(-t * 12))
                case 1:
                    v = (rng.next() * 0.6 + Float(sin(2 * .pi * 190 * t)) * 0.3) * Float(exp(-t * 25))
                default:
                    let n = rng.next()
                    v = (n - prev) * 0.5 * Float(exp(-t * 90))
                    prev = n
                }
                let a: Float = i < ramp ? Float(i) / Float(ramp) : 1
                let k = (s + i) % total // the loop wraps around: the tail of the last one falls at the start
                out[k] += v * a * h.gain
            }
        }
        return (StereoBuffer(left: out, right: out, sampleRate: sr), frames)
    }

    /// The slicing loop: 12 onsets in 4 beats at 120 BPM, four off the grid, a
    /// ghost note and a flam (two hits 12 ms apart, which must stay in a single slice).
    static let sliceHits: [Hit] = [
        Hit(beat: 0, kind: 0, gain: 1), Hit(beat: 0, kind: 2, gain: 0.6), Hit(beat: 0.5, kind: 2, gain: 0.6),
        Hit(beat: 0.75, kind: 1, gain: 0.3), Hit(beat: 1, kind: 1, gain: 1), Hit(beat: 1.5, kind: 2, gain: 0.6),
        Hit(beat: 1.62, kind: 0, gain: 0.8), Hit(beat: 2, kind: 0, gain: 1), Hit(beat: 2.024, kind: 1, gain: 0.9),
        Hit(beat: 2.5, kind: 2, gain: 0.6), Hit(beat: 2.83, kind: 2, gain: 0.5), Hit(beat: 3, kind: 1, gain: 1),
        Hit(beat: 3.37, kind: 0, gain: 0.7), Hit(beat: 3.75, kind: 2, gain: 0.5),
    ]

    /// Distinct onsets of `sliceHits` (what should come out), in beats.
    static let sliceTruth: [Double] = [0, 0.5, 0.75, 1, 1.5, 1.62, 2, 2.5, 2.83, 3, 3.37, 3.75]

    static func correlation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        return DSP.pearson(a.prefix(n).map(Double.init), b.prefix(n).map(Double.init))
    }

    /// RMS in 2.5 ms windows.
    static func rmsEnvelope(_ x: [Float]) -> [Float] {
        let w = Int(0.0025 * sr)
        return stride(from: 0, to: x.count - w, by: w).map { a in
            var s: Float = 0
            for i in a..<(a + w) { s += x[i] * x[i] }
            return (s / Float(w)).squareRoot()
        }
    }

    /// Writes the slicing loop and loads it into cell 1·1 of the `rig`'s session.
    static func loadSliceLoop(_ rig: Rig, dir: URL) -> SlotID? {
        let (buf, _) = attackLoop(bpm: 120, beats: 4, hits: sliceHits)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("trozos prueba 120bpm.wav")
        guard (try? AudioIO.writeWAV(buf, to: url)) != nil else { return nil }
        let id = SlotID(track: 0, scene: 0)
        rig.session.load(url, into: id)
        return rig.session.slot(id).status == .ready ? id : nil
    }

    // MARK: - Slices

    static func slicesTests(tempDir: URL) -> [CheckResult] {
        var out: [CheckResult] = []

        // T1. The cuts fall on the onsets (slightly before, at a zero crossing) and the flam
        //     stays in a single slice.
        do {
            let (buf, _) = attackLoop(bpm: 120, beats: 4, hits: sliceHits)
            let fpb = framesPerBeat(120)
            let r = Slicer.attacks(buf.mono, sampleRate: sr, beatFrames: fpb)
            let truth = sliceTruth.map { Int(($0 * fpb).rounded()) }
            var errs: [Double] = []
            var unmatched = 0
            for t in truth {
                guard let c = r.cuts.min(by: { abs($0 - t) < abs($1 - t) }), abs(c - t) < Int(0.01 * sr) else { unmatched += 1; continue }
                errs.append(Double(c - t) / sr * 1000)
            }
            let worst = errs.map(abs).max() ?? 99
            out.append(CheckResult("slices: cuts on the attacks", pass: !r.even && r.cuts.count == truth.count && unmatched == 0 && worst <= 2,
                                   value: worst, limit: "≤ 2 ms, \(truth.count) slices",
                                   "\(r.cuts.count) slices; error per attack (ms): \(errs.map { String(format: "%+.2f", $0) }.joined(separator: " "))"))
            let flam = Int((2.024 * fpb).rounded())
            out.append(CheckResult("slices: the flam (12 ms) doesn't split a slice", pass: !r.cuts.contains { abs($0 - flam) < Int(0.006 * sr) },
                                   "cuts near beat 3: \(r.cuts.filter { abs($0 - flam) < Int(0.05 * sr) })"))
            let late = errs.filter { $0 > 0.05 }.count
            out.append(CheckResult("slices: the cut comes before the hit", pass: late == 0, value: Double(late), limit: "0 late",
                                   "average \(String(format: "%.2f", errs.reduce(0, +) / Double(max(1, errs.count)))) ms"))
        }

        // T2. Many hits (32nd notes, alternating loud and soft): at most 16 slices, the loud ones.
        do {
            var hits: [Hit] = []
            for k in 0..<32 { hits.append(Hit(beat: Double(k) / 8, kind: k % 2 == 0 ? (k % 4 == 0 ? 0 : 1) : 2, gain: k % 2 == 0 ? 1 : 0.15)) }
            let (buf, frames) = attackLoop(bpm: 120, beats: 4, hits: hits)
            let r = Slicer.attacks(buf.mono, sampleRate: sr, beatFrames: framesPerBeat(120))
            let strong = stride(from: 0, to: 32, by: 2).map { frames[$0] }
            let onStrong = r.cuts.filter { c in strong.contains { abs($0 - c) < Int(0.003 * sr) } }.count
            out.append(CheckResult("slices: 16 at most, the loud hits", pass: r.cuts.count == 16 && onStrong == 16,
                                   value: Double(onStrong), limit: "16 of 16", "\(r.cuts.count) slices in thirty-second notes \(r.cuts.map { String(format: "%.2f", Double($0) / (framesPerBeat(120) / 8)) })"))
        }

        // T3. No onsets (a continuous tone): 16 equal parts.
        do {
            let tone = Synth.tone(midi: 57, seconds: 2, sampleRate: sr)
            let r = Slicer.attacks(tone.mono, sampleRate: sr, beatFrames: framesPerBeat(120))
            out.append(CheckResult("slices: no attacks, equal parts", pass: r.even && r.cuts.count == 16, "\(r.cuts.count) slices"))
        }

        // T4. Through the session: arm the cell, activate, and the "Rebuild" lesson sounds like the loop.
        let dir = tempDir.appendingPathComponent("trozos-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let rig = Rig(block: 64)
            rig.mixer.send(.drumVolume(1))
            guard let id = loadSliceLoop(rig, dir: dir), let clip = rig.session.clipBuffer(id) else {
                out.append(CheckResult("slices: load the test loop", pass: false, "it doesn't load"))
                return out
            }
            let d = rig.session.drums
            d.arm(id)
            let armedOK = d.armed == id && RemoteAdapter.drums(rig.session).slices?.armed == [0, 0]
            let activated = d.sliceArmed()
            let n = d.sliceStarts.filter { $0 >= 0 }.count
            out.append(CheckResult("slices: arm and activate", pass: armedOK && activated && d.armed == nil && d.sliceSource == id && n == sliceTruth.count
                                   && d.kitName.hasPrefix(DrumKits.slicePrefix) && d.padWaves.filter { !$0.isEmpty }.count == n,
                                   "\(n) slices, kit “\(d.kitName)”, waveforms \(d.padWaves.filter { !$0.isEmpty }.count)"))
            let starts = d.sliceStarts.filter { $0 >= 0 }
            let errBeats = zip(starts, sliceTruth).map { abs($0 - $1) }.max() ?? 9
            out.append(CheckResult("slices: on the grid's clip, in their place", pass: errBeats * 500 <= 3,
                                   value: errBeats * 500, limit: "≤ 3 ms", "starts \(starts.map { String(format: "%.3f", $0) })"))

            // Demonstration of the lesson: the pads in the original order, in their exact place.
            d.setLessonRamp(false)
            d.startLesson(DrumCatalog.sliceLessonID)
            d.setMetronome(false)
            d.setLessonListen(true)
            let fpb = framesPerBeat(120)
            rig.render(Int(fpb * 8))
            let loop2 = Array(rig.out.left[Int(fpb * 4)..<Int(fpb * 8)])
            let orig = (0..<clip.frames).map { clip.left[$0] }
            let corr = correlation(loop2, orig)
            out.append(CheckResult("slices: the lesson in order rebuilds the loop", pass: d.lesson == DrumCatalog.sliceLessonID && corr >= 0.99,
                                   value: corr, limit: "≥ 0.99", "correlation with the clip in the grid"))
        }

        // T5. Played with fingers (hits on the nearest block, 8 frames): score 100 % and
        //     the audio almost equal to the loop.
        do {
            let rig = Rig(block: 8)
            rig.mixer.send(.drumVolume(1))
            guard let id = loadSliceLoop(rig, dir: dir), let clip = rig.session.clipBuffer(id) else { return out }
            let d = rig.session.drums
            d.slice(id)
            d.setLessonRamp(false)
            d.startLesson(DrumCatalog.sliceLessonID) // stopped: starts and counts from beat 4
            d.setMetronome(false)
            let fpb = framesPerBeat(120)
            let starts = d.sliceStarts.enumerated().filter { $0.element >= 0 }
            for pass in 0..<2 {
                for (pad, b) in starts {
                    let f = Int(((4 + Double(pass) * 4 + b) * fpb / 8).rounded()) * 8
                    rig.until(f)
                    d.hit(pad: pad)
                }
            }
            // Up to the end of the second pass (the third, unplayed, doesn't count yet).
            rig.until(Int(fpb * 12) / 8 * 8)
            let s = d.stats
            let loop2 = Array(rig.out.left[Int(fpb * 8)..<Int(fpb * 12)])
            let orig = (0..<clip.frames).map { clip.left[$0] }
            // Sample by sample, the noise of hi-hats and snares decorrelates with 1-4 samples of
            // offset; the envelope (RMS over 2.5 ms) says whether the loop sounds the same.
            let corr = correlation(loop2, orig)
            let envCorr = correlation(rmsEnvelope(loop2), rmsEnvelope(orig))
            out.append(CheckResult("slices: with your fingers, score and sound", pass: s.score == 100 && s.hits == 2 * starts.count && envCorr >= 0.98,
                                   value: envCorr, limit: "score 100%, envelope ≥ 0.98",
                                   "score \(s.score)%, hits \(s.hits), spot on \(s.perfect), not played \(s.missed), extra \(s.extra); "
                                       + "sample-by-sample correlation \(String(format: "%.3f", corr))"))
        }

        // T6. Change the tempo: the grid stretches the clip again and the slices are re-cut
        //     by themselves at the same beats; the lesson still sounds like the loop.
        do {
            let rig = Rig(block: 64)
            rig.mixer.send(.drumVolume(1))
            guard let id = loadSliceLoop(rig, dir: dir) else { return out }
            let d = rig.session.drums
            d.slice(id)
            let before = d.sliceStarts
            rig.session.setBpm(100)
            rig.render(64) // the next `pump` sees the new clip
            guard let clip = rig.session.clipBuffer(id) else { return out }
            d.setLessonRamp(false)
            d.startLesson(DrumCatalog.sliceLessonID)
            d.setMetronome(false)
            d.setLessonListen(true)
            let fpb = framesPerBeat(100)
            let start = rig.out.frames
            rig.render(Int(fpb * 8) + 64)
            // The transport started in the block after `start`.
            let loop2 = Array(rig.out.left[(start + Int(fpb * 4))..<(start + Int(fpb * 8))])
            let corr = correlation(loop2, (0..<clip.frames).map { clip.left[$0] })
            out.append(CheckResult("slices: when the tempo changes they are cut again by themselves",
                                   pass: d.recutCount == 1 && d.sliceStarts == before && corr >= 0.98 && abs(clip.renderedBpm - 100) < 0.01,
                                   value: corr, limit: "≥ 0.98 at 100 BPM", "re-cuts \(d.recutCount), clip at \(clip.renderedBpm) BPM"))
        }
        return out
    }

    // MARK: - Lessons

    /// Test clock: advances the `rig` block by block knowing which beat it is at (the tempo
    /// can change between blocks: the lesson raises it).
    final class Clock {
        let rig: Rig
        var beat = 0.0
        init(_ rig: Rig) { self.rig = rig }

        /// Advances to the block whose start is closest to `b` and places the hit there.
        func hit(_ pad: Int, at b: Double) {
            advance(to: b)
            rig.session.drums.hit(pad: pad)
        }

        func advance(to b: Double) {
            while true {
                let step = Double(rig.block) * rig.session.bpm / 60 / DrumsTest.sr
                if beat + step / 2 >= b { return }
                rig.render(rig.block)
                beat += step
            }
        }
    }

    /// Plays `passes` passes of lesson `l` (from beat `start`) with whatever `play` says
    /// for each note: nil = don't play it; a number = offset in ms.
    static func perform(_ clock: Clock, lesson l: DrumCatalog.Lesson, start: Double, passes: Int,
                        play: (Int, Int) -> Double? = { _, _ in 0 }, extra: [(beat: Double, pad: Int)] = []) {
        let names = clock.rig.session.drums.padNames
        var events: [(beat: Double, pad: Int, ms: Double)] = []
        for p in 0..<passes {
            for (i, n) in l.notes.enumerated() {
                guard let ms = play(p, i) else { continue }
                events.append((start + Double(p) * l.beats + n.beat, n.pad(names: names), ms))
            }
        }
        // The offset in ms is converted to beats with the tempo of each moment (on arrival), and
        // played in the order of the hits (an early one may go before another of its same beat).
        var all = events.map { (beat: $0.beat, pad: $0.pad, ms: $0.ms) } + extra.map { (beat: $0.beat, pad: $0.pad, ms: 0.0) }
        all.sort { $0.beat + $0.ms / 1000 < $1.beat + $1.ms / 1000 }
        for e in all {
            clock.advance(to: e.beat - 0.5)
            let b = e.beat + e.ms / 1000 * clock.rig.session.bpm / 60
            clock.hit(e.pad, at: b)
        }
    }

    static func lessonTests() -> [CheckResult] {
        var out: [CheckResult] = []
        let synth = DrumKits.synth(sampleRate: sr).names

        // L1. Catalog: 25-30 lessons by level, all valid with the synthetic kit (pads
        //     that exist, notes within the bar, known grids, no repeated notes).
        do {
            let ls = DrumCatalog.lessons
            var bad: [String] = []
            for l in ls { for p in l.problems(names: synth) { bad.append("\(l.id) \(l.title): \(p)") } }
            let ids = Set(ls.map(\.id))
            let perLevel = (1...DrumCatalog.levels.count).map { DrumCatalog.lessons(level: $0).count }
            let triplets = ls.filter { $0.divisions.contains { abs($0 - 1.0 / 6) < 1e-9 || abs($0 - 1.0 / 3) < 1e-9 } }.count
            out.append(CheckResult("lessons: all valid", pass: bad.isEmpty && ids.count == ls.count && (25...30).contains(ls.count)
                                   && perLevel.allSatisfy { $0 >= 3 } && triplets >= 3,
                                   value: Double(ls.count), limit: "25-30, ≥ 3 per level",
                                   bad.isEmpty ? "per level \(perLevel), with triplets \(triplets)" : bad.prefix(6).joined(separator: "; ")))
        }

        // L2. Fingers: each pad of each lesson has a hand and finger, and two simultaneous hits never
        //     ask for the same finger of the same hand.
        do {
            var bad: [String] = []
            for l in DrumCatalog.lessons {
                let f = DrumCatalog.fingering(l, names: synth)
                var at: [Int: [Int]] = [:]
                for n in l.notes {
                    let p = n.pad(names: synth)
                    if f[p] == nil { bad.append("\(l.id): pad \(p + 1) has no finger") }
                    at[Int((n.beat * 1000).rounded()), default: []].append(p)
                }
                for (_, pads) in at where pads.count > 1 {
                    let used = pads.compactMap { f[$0] }.map { "\($0.hand)\($0.finger)" }
                    if Set(used).count < used.count { bad.append("\(l.id): \(used) at the same time") }
                }
            }
            let rock = DrumCatalog.fingering(DrumCatalog.lesson(3)!, names: synth)
            let hat = DrumCatalog.pad(for: .hatClosed, names: synth), kick = DrumCatalog.pad(for: .kick, names: synth)
            out.append(CheckResult("lessons: one finger per pad, no clashes", pass: bad.isEmpty && rock[hat]?.hand == .right && rock[kick]?.hand == .left,
                                   bad.isEmpty ? "rock: hi-hat \(rock[hat]?.title ?? "–"), kick \(rock[kick]?.title ?? "–")" : bad.prefix(5).joined(separator: "; ")))
        }

        // L3. Tempo ramp-up: with the session at 120 BPM, the lesson starts at 65 % (78) and, played
        //     perfectly, rises by 6 up to 120; played badly (nothing), drops; on exit, 120 again.
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            d.setLessonTempo(.session)
            d.setLessonRamp(true)
            d.startLesson(3) // stopped: starts, counts from beat 4
            d.setMetronome(false)
            let startBpm = rig.session.bpm
            let clock = Clock(rig)
            let l = DrumCatalog.lesson(3)!
            var seen: [Double] = [startBpm]
            for p in 0..<18 {
                perform(clock, lesson: l, start: 4 + Double(p) * 4, passes: 1)
                if seen.last != rig.session.bpm { seen.append(rig.session.bpm) }
            }
            clock.advance(to: 4 + 18 * 4 + 0.5)
            if seen.last != rig.session.bpm { seen.append(rig.session.bpm) }
            let top = rig.session.bpm
            let coach = RemoteAdapter.drums(rig.session).coach
            out.append(CheckResult("lessons: the tempo starts slow and goes up", pass: startBpm == 78 && top == 120 && seen == [78, 84, 90, 96, 102, 108, 114, 120]
                                   && coach?.bpm == 120 && coach?.target == 120,
                                   value: top, limit: "78 → 120", "tempos \(seen.map { Int($0) }), passes \(d.passes), score \(d.stats.score)%"))
            // Four passes without playing: drops two steps.
            clock.advance(to: 4 + 22 * 4 + 0.5)
            let down = rig.session.bpm
            d.stopLesson()
            out.append(CheckResult("lessons: if it goes badly, it slows down; on exit, the earlier tempo", pass: down == 108 && rig.session.bpm == 120,
                                   value: down, limit: "108 and then 120", "after 4 passes without playing \(down), on exit \(rig.session.bpm)"))
            let today = d.progress.first { $0.lesson == 3 && $0.day == DrumController.dayString() }
            out.append(CheckResult("lessons: the day's progress", pass: today?.bpm == 120 && (today?.passes ?? 0) >= 20 && (today?.score ?? 0) >= 90,
                                   "today: score \(today?.score ?? -1)%, tempo \(today?.bpm ?? -1), passes \(today?.passes ?? -1)"))
        }

        // L4. Score: three perfect passes of the breakbeat (two bars) give 100 %.
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            d.setLessonTempo(.lesson)
            d.setLessonRamp(false)
            d.startLesson(8)
            d.setMetronome(false)
            let l = DrumCatalog.lesson(8)!
            let clock = Clock(rig)
            perform(clock, lesson: l, start: 4, passes: 3)
            // Up to the end of the third pass: its notes are already judged, those of the fourth
            // not yet (and the third closes when the 120 ms margin passes).
            clock.advance(to: 4 + 3 * l.beats)
            let s = d.stats
            let n = l.notes.count * 3
            out.append(CheckResult("lessons: score of a perfect pass", pass: rig.session.bpm == 100 && s.hits == n && s.perfect == n && s.missed == 0
                                   && s.extra == 0 && s.score == 100 && d.passes == 2 && d.lastPassScore == 100,
                                   value: Double(s.score), limit: "100%", "\(s.hits)/\(n) hits, \(d.passes) passes at \(Int(rig.session.bpm)) BPM"))
            d.stopLesson()
        }

        // L5. Score with known errors: 5 notes unplayed, 4 late (+40 ms), 2 early (−40 ms)
        //     and 3 extra hits on a pad that isn't called for (the crash).
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            d.setLessonTempo(.lesson)
            d.setLessonRamp(false)
            d.startLesson(8)
            d.setMetronome(false)
            let l = DrumCatalog.lesson(8)!
            let clock = Clock(rig)
            let skip: Set<Int> = [1, 7, 12, 20, 28], lateSet: Set<Int> = [3, 9, 15, 25], earlySet: Set<Int> = [5, 18]
            let crash = DrumCatalog.pad(for: .crash, names: d.padNames)
            perform(clock, lesson: l, start: 4, passes: 2, play: { p, i in
                guard p == 1 else { return 0 }
                if skip.contains(i) { return nil }
                if lateSet.contains(i) { return 40 }
                if earlySet.contains(i) { return -40 }
                return 0
            }, extra: [(12.375, crash), (14.875, crash), (19.1, crash)])
            clock.advance(to: 4 + 2 * l.beats)
            let s = d.stats
            let n = l.notes.count * 2
            let wantHits = n - 5
            let want = Int((Double(wantHits) / Double(wantHits + 5 + 3) * 100).rounded())
            let kinds = Dictionary(grouping: d.marks, by: \.kind).mapValues(\.count)
            out.append(CheckResult("lessons: score with mistakes", pass: s.hits == wantHits && s.missed == 5 && s.extra == 3 && s.late == 4
                                   && s.early == 2 && s.score == want && kinds[.missed] == 5 && kinds[.extra] == 3,
                                   value: Double(s.score), limit: "= \(want)%",
                                   "hits \(s.hits), not played \(s.missed), extra \(s.extra), late \(s.late), early \(s.early), average \(s.meanMs) ms"))
            d.stopLesson()
        }
        return out
    }
}
