#if os(macOS)
import Foundation

/// “Clone this clip” from end to end: Python runs, the clones land in the cell and they fit like the real one.
public enum CloneTest {
    public static func run(files: [String]) -> [CheckResult] {
        var out: [CheckResult] = []
        let fm = FileManager.default, before = Cloner.directory
        Cloner.directory = fm.temporaryDirectory.appendingPathComponent("loopgrid-clone-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: Cloner.directory); Cloner.directory = before }
        let s = SessionController(mixer: Mixer(sampleRate: 48000))
        func wait(_ limit: Double, _ done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(limit)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return done()
        }
        for (i, f) in files.prefix(8).enumerated() {
            let id = SlotID(track: i, scene: 0), name = (f as NSString).lastPathComponent
            s.load(URL(fileURLWithPath: f), into: id)
            guard wait(30, { s.slot(id).status == .ready && !s.slot(id).provisional }), let beats = s.slot(id).plan?.beats else {
                out.append(CheckResult("clone: \(name) loads", pass: false, s.slot(id).error ?? "")); continue
            }
            if case .no(let why) = s.cloner.ability(id) {
                s.cloner.clone(id)
                out.append(CheckResult("clone: \(name) says why not", pass: s.cloner.problems[id] == why && !s.cloner.working.contains(id), why))
                continue
            }
            let start = Date()
            s.cloner.clone(id)
            _ = wait(180) { !s.cloner.working.contains(id) }
            let v = s.slot(id).variants
            out.append(CheckResult("clone: \(name) gets its three clones, the real one still playing", pass: v.map(\.label) == ["Real", "Casi igual", "Parecida", "Libre"] && s.slot(id).variantIndex == 0,
                                   value: Date().timeIntervalSince(start), "s; \(s.cloner.problems[id] ?? "\(v.count) versions")"))
            guard v.count == 4, let real = s.sourceBuffer(id) ?? (try? AudioIO.load(url: URL(fileURLWithPath: f), targetRate: 48000)) else { continue }
            var heard: [[Float]] = [real.left]
            for k in 1..<4 {
                s.setVariant(k, for: id)
                _ = wait(30) { s.slot(id).variantIndex == k && s.slot(id).status == .ready && !s.slot(id).provisional && s.slot(id).plan != nil }
                guard let x = try? AudioIO.load(url: URL(fileURLWithPath: v[k].path), targetRate: 48000) else { continue }
                let seam = Checks.seamJump(x).ratio, peak = x.left.map(abs).max() ?? 0
                func rms(_ a: [Float]) -> Double { 20 * log10(max(1e-6, (a.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, a.count))).squareRoot())) }
                // Each side on its own: a clip panned to one side has to stay there.
                let sides = [rms(x.left) - rms(real.left), rms(x.right) - rms(real.right)], same = heard.contains { $0 == x.left }
                heard.append(x.left)
                out.append(CheckResult("clone: \(v[k].label) of \(name) lasts the same, closes cleanly and is just as loud",
                                       pass: s.slot(id).plan?.beats == beats && seam < 3 && peak < 0.99 && sides.allSatisfy { abs($0) < 3 } && !same, value: seam, limit: "seam < 3",
                                       String(format: "%.0f/%.0f beats, peak %.2f, level %+.1f and %+.1f dB", s.slot(id).plan?.beats ?? 0, beats, peak, sides[0], sides[1])))
            }
            let again = s.snapshot().slots.first { $0.track == i }
            out.append(CheckResult("clone: \(name) saves its clones with the session", pass: again?.variants?.count == 4, "\(again?.variants?.count ?? 0) versions"))
        }
        if out.isEmpty { out.append(CheckResult("clone: files to test", pass: false, "usage: clone-test DRUMS BASS [FILE…]")) }
        return out
    }
}
#endif
