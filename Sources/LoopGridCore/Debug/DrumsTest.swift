import Foundation
import LoopGridRemote

/// `drums-test` (and within `selftest`): the PADS page through the real mixer, without a sound
/// card and measuring the audio: when each hit sounds, the recorded pattern, quantization,
/// swing, choke, REPEAT, the slices and the lesson score. With `outDir`, also
/// writes a WAV of each lesson played with an Ableton kit to hear it.
public enum DrumsTest {
    static let sr = 48000.0

    /// Test kit: each pad is a one-sample click with its pad number as its level,
    /// so you know which pad sounds and at which exact sample.
    static func clickKit() -> DrumKitBuffer {
        let bufs: [StereoBuffer?] = (0..<16).map { i in
            var b = StereoBuffer(frames: 2400, sampleRate: sr)
            b.left[0] = Float(i + 1) / 16
            b.right[0] = Float(i + 1) / 16
            return b
        }
        var chokes = [Int](repeating: 0, count: 16)
        chokes[6] = 1
        chokes[10] = 1
        return DrumKitBuffer(name: "clicks", buffers: bufs, names: (0..<16).map { "pad \($0)" }, chokes: chokes,
                             semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16), pitched: false)
    }

    /// Mixer + session offline. `render(frames)` advances and pumps the events.
    final class Rig {
        let mixer = Mixer(sampleRate: DrumsTest.sr, bpm: 120)
        let session: SessionController
        var out = StereoBuffer(frames: 0, sampleRate: DrumsTest.sr)
        var hits: [(pad: Int, beat: Double, live: Bool, frame: Int)] = []
        let block: Int

        init(block: Int = 64) {
            self.block = block
            session = SessionController(mixer: mixer, synchronous: true)
            session.setQuantum(0)
            session.setMaster(db: 0)
            session.onEvent = { [unowned self] e in
                if case .drumHit(let pad, _, _, let beat, let live) = e { hits.append((pad, beat, live, out.frames)) }
            }
        }

        func render(_ frames: Int) {
            var l = [Float](repeating: 0, count: block), r = l
            var done = 0
            while done < frames {
                let n = min(block, frames - done)
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    mixer.render(frames: n, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out.left += l[0..<n]
                out.right += r[0..<n]
                done += n
                session.pump()
            }
        }

        /// Advances to frame `f` (multiple of the block).
        func until(_ f: Int) { if f > out.frames { render(f - out.frames) } }

        /// Frames where each click starts (non-zero sample after silence) and its value.
        func clicks(from: Int = 0) -> [(frame: Int, value: Float)] {
            var r: [(Int, Float)] = []
            var i = from
            while i < out.frames {
                if abs(out.left[i]) > 1e-4 {
                    r.append((i, out.left[i]))
                    i += 2000 // the clicks last 2400 of silence
                } else { i += 1 }
            }
            return r
        }
    }

    static func framesPerBeat(_ bpm: Double = 120) -> Double { 60 / bpm * sr }

    public static func run(outDir: URL? = nil) -> [CheckResult] {
        var out: [CheckResult] = []
        let fpb = framesPerBeat()

        // 1. A finger hit sounds at the start of the next block, whole and without delay.
        do {
            let rig = Rig()
            // With a kit already loaded, the hit doesn't load the default one over the clicks (the
            // default is the last chosen: the test came out differently depending on which it was).
            rig.session.drums.selectKit(DrumKits.synthName)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            rig.render(640)
            rig.session.drums.hit(pad: 2, velocity: 1)
            rig.render(4800)
            let c = rig.clicks()
            out.append(CheckResult("pads: a hit sounds in the next block", pass: c.first?.frame == 640, value: Double(c.first?.frame ?? -1),
                                   limit: "= 640", "clicks \(c.map(\.frame))"))
        }

        // 2. Pattern recorded by hand (steps): sounds right on the grid, pass after pass.
        do {
            let rig = Rig(block: 512)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            for step in [0, 4, 8, 12] { d.toggleStep(step, pad: 0) }
            d.toggleStep(6, pad: 3)
            rig.session.play()
            rig.render(Int(fpb * 8) - 100)
            let c = rig.clicks().map(\.frame)
            let expected = [0, 1, 1.5, 2, 3, 4, 5, 5.5, 6, 7].map { Int(($0 * fpb).rounded()) }
            let err = zip(c, expected).map { abs($0 - $1) }.max() ?? 99
            out.append(CheckResult("pads: pattern on the grid (2 passes)", pass: c.count == expected.count && err <= 1,
                                   value: Double(err), limit: "≤ 1 frame", "\(c.count) clicks, expected \(expected.count)"))
        }

        // 3. Recording with 1/16 quantization: a hit 20 ms early is recorded in place, does not sound
        //    twice on the same pass and on the next one lands on the grid.
        do {
            let rig = Rig()
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            d.setQuantize(0.25)
            d.setRecording(true) // starts the transport
            let early = Int((1.0 * fpb - 0.020 * sr) / 64) * 64 // ~20 ms before beat 2
            rig.until(early)
            d.hit(pad: 5, velocity: 1)
            rig.render(Int(fpb * 4.5))
            let c = rig.clicks().map(\.frame)
            let note = d.notes.first
            out.append(CheckResult("pads: recording quantized to 1/16", pass: d.notes.count == 1 && note?.pos == 1.0 && note?.pad == 5,
                                   value: note?.pos, limit: "pos 1.0", "notes \(d.notes)"))
            let pad5 = rig.hits.filter { $0.pad == 5 }
            let secondPass = pad5.filter { !$0.live }.map(\.beat)
            out.append(CheckResult("pads: no double hit when recording early", pass: pad5.count == 2 && secondPass == [5.0],
                                   "hits on pad 5: \(pad5.map { ($0.live ? "finger " : "pattern ") + String(format: "%.3f", $0.beat) }); clicks \(c.count)"))
            d.setRecording(false)
            d.undo()
            out.append(CheckResult("pads: undo removes the recorded pass", pass: d.notes.isEmpty, "notes \(d.notes.count)"))
        }

        // 3b. Press REC with everything stopped and play right away (what a finger does): the hit is recorded,
        //     even if it arrives ahead of the first beat (over the network), at the start of the pattern.
        do {
            let rig = Rig()
            rig.mixer.send(.drumKit(clickKit()))
            let d = rig.session.drums
            d.toggleStep(4, pad: 2)
            d.setRecording(true)
            d.hit(pad: 0, velocity: 0.9, latencyMs: 8)
            rig.render(Int(fpb * 0.6))
            d.hit(pad: 6, velocity: 0.9)
            rig.render(Int(fpb))
            let pos = d.notes.map { "\($0.pad)@\($0.pos)" }
            out.append(CheckResult("pads: REC from stopped and a hit right away", pass: d.notes.count == 3 && d.recording,
                                   "notes \(pos), recording \(d.recording)"))
            d.setRecording(false)
            d.undo()
            out.append(CheckResult("pads: undo removes both hits of the pass", pass: d.notes.count == 1, "notes \(d.notes.count)"))
        }

        // 4. Swing: even sixteenth notes are delayed by swing × 1/12 of a beat.
        do {
            let rig = Rig(block: 512)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            d.toggleStep(0, pad: 0)
            d.toggleStep(1, pad: 0)
            d.setSwing(0.5)
            rig.session.play()
            rig.render(Int(fpb) + 10)
            let c = rig.clicks().map(\.frame)
            let want = Int(((0.25 + 0.5 * 0.25 / 3) * fpb).rounded())
            out.append(CheckResult("pads: swing 50%", pass: c.count == 2 && abs(c[1] - want) <= 1, value: Double(c.count == 2 ? c[1] : -1),
                                   limit: "\(want) ± 1", "clicks \(c)"))
        }

        // 5. Choke: the closed hi-hat cuts the open one in ~6 ms.
        do {
            let m = Mixer(sampleRate: sr)
            m.send(.drumVolume(1))
            m.send(.setMaster(gain: 1))
            var tone = StereoBuffer(frames: Int(sr), sampleRate: sr)
            for i in 0..<tone.frames { tone.left[i] = Float(sin(Double(i) * 0.05)) * 0.5; tone.right[i] = tone.left[i] }
            var bufs = [StereoBuffer?](repeating: nil, count: 16)
            bufs[10] = tone
            bufs[6] = StereoBuffer(frames: 10, sampleRate: sr) // closed: short silence
            var chokes = [Int](repeating: 0, count: 16)
            chokes[6] = 1
            chokes[10] = 1
            m.send(.drumKit(DrumKitBuffer(name: "choke", buffers: bufs, names: Array(repeating: "x", count: 16), chokes: chokes,
                                          semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16), pitched: false)))
            var l = [Float](repeating: 0, count: 4800), r = l
            m.send(.drumHit(pad: 10, velocity: 1, semis: 0, early: 0))
            l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in m.render(frames: 4800, left: a.baseAddress!, right: b.baseAddress!) } }
            let before = l[2000..<4800].map(abs).max() ?? 0
            m.send(.drumHit(pad: 6, velocity: 1, semis: 0, early: 0))
            l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in m.render(frames: 4800, left: a.baseAddress!, right: b.baseAddress!) } }
            let after = l[Int(0.008 * sr)..<4800].map(abs).max() ?? 1
            out.append(CheckResult("pads: hi-hat choke", pass: before > 0.1 && after < 1e-4, value: Double(after), limit: "< 1e-4 after 8 ms",
                                   "open before \(before)"))
        }

        // 6. REPEAT: a held pad sounds every 1/16 on the grid.
        do {
            let rig = Rig(block: 256)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            d.setRepeatDivision(0.25)
            rig.session.play()
            rig.until(Int(fpb * 0.6) / 256 * 256)
            d.hold(pad: 1, on: true)
            rig.until(Int(fpb * 1.6) / 256 * 256)
            d.hold(pad: 1, on: false)
            rig.render(Int(fpb))
            let rep = rig.hits.filter { $0.pad == 1 }.map(\.beat)
            out.append(CheckResult("pads: REPEAT at 1/16", pass: rep == [0.75, 1.0, 1.25, 1.5], "hits at \(rep)"))
        }

        // 6 bis. LOOP: a held pad plays whole, starts again on the exact sample and goes silent on release.
        do {
            func toneRig(_ block: Int) -> Rig {
                let rig = Rig(block: block)
                var bufs = [StereoBuffer?](repeating: nil, count: 16)
                // One click at the start and another on the last sample: shows that none gets eaten.
                var b = StereoBuffer(frames: 5000, sampleRate: sr)
                b.left[0] = 0.5; b.left[4999] = 0.25
                b.right = b.left
                bufs[1] = b
                rig.mixer.send(.drumKit(DrumKitBuffer(name: "loop", buffers: bufs, names: Array(repeating: "x", count: 16), chokes: Array(repeating: 1, count: 16),
                                                      semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16), pitched: false)))
                rig.mixer.send(.drumVolume(1))
                rig.render(block * 40)
                return rig
            }
            var ok = true, seen = ""
            for block in [64, 256, 512] {
                let rig = toneRig(block), t0 = rig.out.frames
                rig.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: true))
                rig.render(5000 * 4 / block * block)
                rig.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: false))
                let t1 = rig.out.frames
                rig.render(block * 40)
                let c = (t0..<rig.out.frames).filter { abs(rig.out.left[$0]) > 1e-4 }.map { $0 - t0 }
                ok = ok && Array(c.prefix(6)) == [0, 4999, 5000, 9999, 10000, 14999] && !c.contains { $0 > t1 - t0 + 400 } && rig.hits.filter { $0.pad == 1 }.count >= 3
                seen = "\(c.prefix(12))"
            }
            out.append(CheckResult("pads: LOOP repeats from start to end, sample by sample, and goes quiet on release", pass: ok, seen))
            let tap = toneRig(256), t0 = tap.out.frames
            tap.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: true))
            tap.render(512)
            tap.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: false))
            tap.render(256 * 60)
            let c = (t0..<tap.out.frames).filter { abs(tap.out.left[$0]) > 1e-4 }.map { $0 - t0 }
            out.append(CheckResult("pads: LOOP with a short tap plays once, in full", pass: c.first == 0 && !c.contains { $0 >= 5000 } && tap.hits.count == 1, "\(c.prefix(12))"))
        }

        // 7. Slices: 16 parts that together make the whole clip.
        do {
            var loop = StereoBuffer(frames: Int(fpb * 4), sampleRate: sr)
            for i in 0..<loop.frames { loop.left[i] = 0.3; loop.right[i] = 0.3 }
            let clip = ClipBuffer(loop, isLoop: true, beats: 4, renderedBpm: 120, label: "loop")
            let k = DrumKits.slices(of: clip, name: "loop", sampleRate: sr)
            let total = k.pads.compactMap { $0?.frames }.reduce(0, +)
            out.append(CheckResult("pads: 16 slices of the clip", pass: k.pads.compactMap { $0 }.count == 16 && total == loop.frames,
                                   value: Double(total), limit: "= \(loop.frames)", "slice 1: \(k.pads[0]?.frames ?? 0) frames"))
        }

        // 8. Lesson: playing exactly gives 100 %; 40 ms late counts as late; unplayed, a miss.
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            // At the lesson's tempo and without ramp-up (the ramp-up is tested in `lessonTests`).
            d.setLessonTempo(.lesson)
            d.setLessonRamp(false)
            d.startLesson(1) // kick in quarter notes, 90 BPM, starts the transport; counts from bar 2
            let f90 = framesPerBeat(90)
            let kick = DrumCatalog.pad(for: .kick, names: d.padNames)
            func hitAt(_ beat: Double) {
                rig.until(Int((beat * f90 / 64).rounded()) * 64)
                d.hit(pad: kick)
            }
            for b in 4..<8 { hitAt(Double(b)) }      // bar 2: exact
            for b in 8..<12 { hitAt(Double(b) + 0.06) } // bar 3: ~40 ms late
            rig.until(Int(16.1 * f90))               // bar 4: nothing
            let s = d.stats
            out.append(CheckResult("pads: lesson, hits and late ones", pass: s.hits == 8 && s.perfect == 4 && s.late == 4 && s.extra == 0,
                                   value: Double(s.hits), limit: "8 hits, 4 spot on, 4 late",
                                   "hits \(s.hits), spot on \(s.perfect), early \(s.early), late \(s.late), extra \(s.extra), average \(s.meanMs) ms"))
            out.append(CheckResult("pads: lesson, notes not played", pass: s.missed == 4, value: Double(s.missed), limit: "= 4",
                                   "score \(s.score)%"))
            d.stopLesson()
        }

        // 9. Metronome: one click per beat, the first of the bar higher pitched.
        do {
            let rig = Rig(block: 512)
            rig.session.drums.setMetronome(true)
            rig.session.play()
            rig.render(Int(fpb * 4) + 600)
            var starts: [Int] = []
            var i = 0
            while i < rig.out.frames {
                if abs(rig.out.left[i]) > 1e-3 { starts.append(i); i += Int(0.05 * sr) } else { i += 1 }
            }
            let want = (0...4).map { Int((Double($0) * fpb).rounded()) }
            out.append(CheckResult("pads: metronome on quarter notes", pass: starts.count == 5 && zip(starts, want).allSatisfy { abs($0 - $1) <= 2 },
                                   "clicks at \(starts)"))
        }

        // 10. Synthetic kit: 16 pads with sound and the kick with a low pitch.
        do {
            let k = DrumKits.synth(sampleRate: sr)
            let n = k.pads.compactMap { $0 }.count
            out.append(CheckResult("pads: synthetic kit", pass: n == 16, value: Double(n), limit: "= 16",
                                   "pitches: \(k.pitches.prefix(4).map { $0.map { String(format: "%.1f", $0) } ?? "–" })"))
        }

        // 11. Ableton kits (if imported): they are read, and each lesson sounds with them (WAV).
        if let outDir {
            let names = DrumKits.names().filter { $0 != DrumKits.synthName }
            if names.isEmpty {
                out.append(CheckResult("pads: Ableton kits", pass: true, "there are no kits in \(DrumKits.directory.path) (scripts/kits_from_ableton.py)"))
            }
            var bad: [String] = []
            for name in names {
                guard let k = try? DrumKits.load(name, sampleRate: sr) else { bad.append(name); continue }
                if k.pads.compactMap({ $0 }).count < 8 { bad.append(name) }
            }
            if !names.isEmpty {
                out.append(CheckResult("pads: Ableton kits can be read", pass: bad.isEmpty, value: Double(names.count - bad.count),
                                       limit: "\(names.count)", bad.isEmpty ? "all" : "failing: \(bad)"))
            }
            let kitName = names.first { $0 == "808 Core Kit" } ?? names.first ?? DrumKits.synthName
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            var written = 0
            var peaks: [String] = []
            for lesson in DrumCatalog.lessons {
                let m = Mixer(sampleRate: sr, bpm: lesson.bpm)
                let s = SessionController(mixer: m, synchronous: true)
                s.setBpm(lesson.bpm)
                s.setMaster(db: 0)
                s.drums.selectKit(kitName)
                s.drums.setLessonTempo(.lesson)
                s.drums.setLessonRamp(false)
                s.drums.startLesson(lesson.id)
                s.drums.setLessonListen(true)
                s.drums.setMetronome(false)
                let total = Int(lesson.beats * 2 * framesPerBeat(lesson.bpm)) + Int(sr)
                var buf = StereoBuffer(frames: total, sampleRate: sr)
                buf.left.withUnsafeMutableBufferPointer { l in buf.right.withUnsafeMutableBufferPointer { r in
                    var done = 0
                    while done < total {
                        let n = min(512, total - done)
                        m.render(frames: n, left: l.baseAddress! + done, right: r.baseAddress! + done)
                        done += n
                        s.pump()
                    }
                } }
                let peak = max(buf.left.map(abs).max() ?? 0, buf.right.map(abs).max() ?? 0)
                peaks.append(String(format: "%.2f", peak))
                let safeName = lesson.title.replacingOccurrences(of: "/", with: "-")
                let file = "\(kitName) - \(String(format: "%02d", lesson.id)) \(safeName).wav"
                if (try? AudioIO.writeWAV(buf, to: outDir.appendingPathComponent(file))) != nil, peak > 0.05 {
                    written += 1
                }
            }
            out.append(CheckResult("pads: lessons play with \(kitName)", pass: written == DrumCatalog.lessons.count,
                                   value: Double(written), limit: "= \(DrumCatalog.lessons.count)",
                                   "peaks \(peaks.joined(separator: " ")) → \(outDir.path)"))
        }

        // 12. Onset slices and lessons (v33): `DrumsTestSlices.swift`.
        out += slicesTests(tempDir: FileManager.default.temporaryDirectory)
        out += lessonTests()
        return out
    }
}
