import Combine
import Foundation

/// A sequence of a column's clips: scenes in order, going round (1-1-3-4).
public struct ColumnSequence: Codable, Equatable, Hashable, Sendable {
    /// Scenes, from 0.
    public var steps: [Int]
    /// Bars per step; 0: one full pass of each clip.
    public var bars: Int

    public init(steps: [Int], bars: Int = 0) {
        self.steps = steps
        self.bars = bars
    }

    /// As the player writes it: "1-1-3-4".
    public var label: String { steps.map { "\($0 + 1)" }.joined(separator: "-") }

    /// "1134", "1-1-3-4" or "1 1 3 4". Whatever is not a scene (1-8) is skipped.
    public init?(text: String, bars: Int = 0) {
        let s = text.compactMap(\.wholeNumberValue).filter { (1...SessionController.scenes).contains($0) }.map { $0 - 1 }
        guard s.count >= 2 else { return nil }
        self.init(steps: Array(s.prefix(ColumnSequencer.maxSteps)), bars: bars)
    }
}

/// Sequences per column: the favorites (saved with the session), those LoopGrid suggests from the
/// score of each transition, and whoever plays them.
///
/// Each step comes in at the exact beat the previous one ends (`SceneBatch.at`), independent of the
/// session quantization. If someone launches or stops something else in the column (by hand, AUTO, a
/// landscape), that column's sequence removes itself and the latest command wins.
public final class ColumnSequencer: ObservableObject {
    public static let maxSteps = 16
    public static let maxPerColumn = 6

    public struct Run: Equatable, Sendable {
        public var sequence: ColumnSequence
        /// Step playing; -1: the first has not come in yet.
        public var step: Int
        /// Beat at which the step began.
        var start = 0.0
        /// Scene sent to the mixer that has not come in yet, and which step it belongs to.
        var expected: Int?
        var next = 0
    }

    @Published public private(set) var favorites: [[ColumnSequence]] = Array(repeating: [], count: SessionController.tracks)
    @Published public private(set) var running: [Run?] = Array(repeating: nil, count: SessionController.tracks)

    private unowned let session: SessionController
    private var subscription: AnyCancellable?
    private var cache: [Int: (key: [String], list: [ColumnSequence])] = [:]

    init(session: SessionController) {
        self.session = session
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
    }

    // MARK: - Favorites

    public func add(_ s: ColumnSequence, track t: Int) {
        guard s.steps.count >= 2, !favorites[t].contains(s) else { return }
        favorites[t].append(s)
        if favorites[t].count > Self.maxPerColumn { favorites[t].removeFirst() }
        trace("ui", "sequence saved", ["track": t, "steps": s.label, "bars": s.bars])
        session.onChange?()
    }

    public func remove(_ s: ColumnSequence, track t: Int) {
        guard let i = favorites[t].firstIndex(of: s) else { return }
        favorites[t].remove(at: i)
        session.onChange?()
    }

    var file: [[ColumnSequence]]? { favorites.allSatisfy(\.isEmpty) ? nil : favorites }

    func restore(_ list: [[ColumnSequence]]?) {
        for t in running.indices where running[t] != nil { running[t] = nil }
        var out = Array(repeating: [ColumnSequence](), count: SessionController.tracks)
        for (t, l) in (list ?? []).prefix(SessionController.tracks).enumerated() {
            out[t] = l.filter { $0.steps.count >= 2 && $0.steps.allSatisfy { (0..<SessionController.scenes).contains($0) } }
        }
        if out != favorites { favorites = out }
    }

    /// The column has been reordered: the sequences follow their clips.
    func remap(_ t: Int, _ map: SlotMap) {
        func moved(_ s: ColumnSequence) -> ColumnSequence { ColumnSequence(steps: s.steps.map { map[$0] }, bars: s.bars) }
        if !favorites[t].isEmpty { favorites[t] = favorites[t].map(moved) }
        if var r = running[t] {
            r.sequence = moved(r.sequence)
            r.expected = r.expected.map { map[$0] }
            running[t] = r
        }
    }

    // MARK: - Suggested

    /// Up to three, from the best transitions among the column's clips, counting the return to the
    /// start: one to build up (1-1-3-4), one of three (1-3-5) and one that goes back and forth (1-3-1-4).
    public func suggestions(_ t: Int) -> [ColumnSequence] {
        var missing = false
        let clips = (0..<SessionController.scenes).compactMap { s -> (Int, SampleFeatures)? in
            let info = session.slot(SlotID(track: t, scene: s))
            guard info.status == .ready, let p = info.homePath else { return nil }
            guard let f = session.suggest.features(p) else { missing = true; return nil }
            return (s, f)
        }
        // Not measured yet: they are requested (outside the drawing code) and appear when they arrive.
        if missing, !session.isBusy { DispatchQueue.main.async { [weak session] in session?.suggest.measureMissing() } }
        let key = clips.map { "\($0.0):\($0.1.path)" }
        if let c = cache[t], c.key == key { return c.list }
        let list = Self.suggest(clips)
        cache[t] = (key, list)
        return list
    }

    static func suggest(_ clips: [(Int, SampleFeatures)]) -> [ColumnSequence] {
        let n = clips.count
        guard n >= 2 else { return [] }
        var score = Array(repeating: Array(repeating: 100, count: n), count: n)
        for i in 0..<n { for j in 0..<n where i != j { score[i][j] = ClipTransition.score(clips[i].1, clips[j].1).score } }
        if n == 2 { return [ColumnSequence(steps: [clips[0].0, clips[0].0, clips[0].0, clips[1].0])] }
        let patterns = [[0, 0, 1, 2], [0, 1, 2], [0, 1, 0, 2]]
        var out: [ColumnSequence] = [], used = Set<Set<Int>>()
        for p in patterns {
            var best: (Double, [Int])?
            for a in 0..<n { for b in 0..<n where b != a { for c in 0..<n where c != a && c != b {
                let pick = [a, b, c]
                if n > 3 && used.contains(Set(pick)) { continue }
                let steps = p.map { pick[$0] }
                let marks = steps.indices.compactMap { i -> Int? in
                    let x = steps[i], y = steps[(i + 1) % steps.count]
                    return x == y ? nil : score[x][y]
                }
                // The worst transition weighs as much as the average: a bad one is heard on every pass.
                let v = Double(marks.reduce(0, +)) / Double(marks.count) + Double(marks.min() ?? 0)
                if v > (best?.0 ?? -1) { best = (v, pick) }
            } } }
            guard let pick = best?.1 else { continue }
            used.insert(Set(pick))
            out.append(ColumnSequence(steps: p.map { clips[pick[$0]].0 }))
        }
        return out
    }

    // MARK: - Playing

    /// Tapping the one already playing removes it (the clip goes on); another replaces it.
    public func toggle(_ s: ColumnSequence, track t: Int) {
        if running[t]?.sequence == s { stop(t) } else { start(s, track: t) }
    }

    public func start(_ s: ColumnSequence, track t: Int) {
        guard let first = (0..<s.steps.count).first(where: { ready(t, s.steps[$0]) }) else { return }
        let scene = s.steps[first]
        guard let clip = session.clipBuffer(SlotID(track: t, scene: scene)) else { return }
        running[t] = Run(sequence: s, step: -1, expected: scene, next: first)
        trace("ui", "sequence", ["track": t, "steps": s.label, "bars": s.bars])
        session.mixer.send(.launch(track: t, slot: scene, clip: clip))
    }

    /// Stops advancing; what plays goes on.
    public func stop(_ t: Int) {
        guard running[t] != nil else { return }
        running[t] = nil
        trace("ui", "sequence off", ["track": t])
    }

    private func ready(_ t: Int, _ s: Int) -> Bool { session.slot(SlotID(track: t, scene: s)).status == .ready }

    private func length(_ t: Int, _ scene: Int, bars: Int) -> Double {
        if bars > 0 { return Double(bars * 4) }
        let clip = session.clipBuffer(SlotID(track: t, scene: scene))
        // A single hit lasts one bar; a loop, one pass (rounded to whole bars).
        guard let clip, clip.isLoop, clip.beats > 0 else { return 4 }
        return max(4, (clip.beats / 4).rounded(.up) * 4)
    }

    func handle(_ e: MixerEvent) {
        switch e {
        case .launchQueued(let t, let slot, _, _):
            if let r = running[t], r.expected != slot { stop(t) }
        case .stopQueued(let t, _, _):
            stop(t)
        case .clipStarted(let t, let slot, let beat, _):
            guard var r = running[t] else { return }
            guard r.expected == slot else { stop(t); return }
            r.expected = nil
            r.step = r.next
            r.start = beat
            running[t] = r
        case .transportStopped:
            for t in running.indices { stop(t) }
        default:
            break
        }
    }

    func tick(now: Double, playing: Bool) {
        guard playing else { return }
        for t in running.indices {
            guard var r = running[t], r.step >= 0, r.expected == nil else { continue }
            let steps = r.sequence.steps, scene = steps[r.step]
            let end = r.start + length(t, scene, bars: r.sequence.bars)
            // With a beat of margin: the command goes out early and the mixer nails it at `end`.
            guard now >= end - 1 else { continue }
            guard let k = (1...steps.count).first(where: { ready(t, steps[(r.step + $0) % steps.count]) }) else { stop(t); continue }
            let next = (r.step + k) % steps.count, slot = steps[next]
            let clip = session.clipBuffer(SlotID(track: t, scene: slot))
            // The same clip again: the loop keeps going round, only the step is counted.
            if slot == scene, let c = clip, c.isLoop, (end - r.start).truncatingRemainder(dividingBy: c.beats) == 0 {
                guard now >= end else { continue }
                r.step = next
                r.start = end
                running[t] = r
                continue
            }
            guard let clip else { stop(t); continue }
            r.expected = slot
            r.next = next
            running[t] = r
            session.mixer.send(.launchScene(SceneBatch(scene: -1, entries: [.init(track: t, slot: slot, clip: clip)], at: end)))
        }
    }

    /// `param("seq/<pista>/<toggle|add|remove|stop>/<pasos>")`, value: bars per step.
    func handle(_ p: [String], value: Double) {
        guard p.count >= 2, let t = Int(p[0]), (0..<SessionController.tracks).contains(t) else { return }
        if p[1] == "stop" { stop(t); return }
        guard p.count == 3, let s = ColumnSequence(text: p[2], bars: max(0, min(16, Int(value)))) else { return }
        switch p[1] {
        case "toggle": toggle(s, track: t)
        case "add": add(s, track: t)
        case "remove": remove(s, track: t)
        default: break
        }
    }
}
