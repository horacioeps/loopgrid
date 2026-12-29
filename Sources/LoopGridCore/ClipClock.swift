import Foundation

/// Where a clip is. Computed the same as in the mixer: music time minus the time it came in.
public struct ClipClock: Equatable, Sendable {
    /// From 0 to 1: how much of this loop pass has gone by.
    public var fraction: Double
    /// The beat playing (from 1) and how many it has.
    public var beat: Int
    public var total: Int
    /// Whole beats left, counting the one playing.
    public var left: Int
    /// Loop passes, from 1. A single hit stays at 1.
    public var lap: Int

    public init(now: Double, start: Double, length: Double, loops: Bool) {
        let length = max(length, 0.001)
        // The clock arrives with decimals: 3.9999999 is beat 4.
        let run = max(0, now - start + 1e-6)
        lap = loops ? Int(run / length) + 1 : 1
        let inside = loops ? run.truncatingRemainder(dividingBy: length) : min(run, length)
        fraction = min(1, inside / length)
        total = max(1, Int(length.rounded(.up)))
        beat = min(total, Int(inside) + 1)
        left = max(1, Int((length - inside).rounded(.up)))
    }

    /// What remains for something waiting for its bar.
    public static func wait(now: Double, from: Double, at: Double) -> (left: Int, fraction: Double) {
        (max(1, Int((at - now - 1e-6).rounded(.up))), at > from ? max(0, min(1, (now - from) / (at - from))) : 1)
    }
}

extension SessionController {
    /// Clip length in beats. For a single hit, how long it lasts at this tempo.
    public func lengthBeats(_ id: SlotID) -> Double? {
        guard let plan = slot(id).plan else { return nil }
        return plan.kind == .loop ? plan.beats : Double(plan.outFrames) / mixer.sampleRate * bpm / 60
    }

    /// Where that clip is, if it is the one playing in its column.
    public func clock(_ id: SlotID) -> ClipClock? {
        guard playingSlot[id.track] == id.scene, let start = startBeats[id.track], let plan = slot(id).plan, let n = lengthBeats(id) else { return nil }
        return ClipClock(now: live.beat, start: start, length: n, loops: plan.kind == .loop)
    }

    /// How long until what is pending in the column: a clip coming in or it stopping.
    public func wait(track t: Int) -> (left: Int, fraction: Double)? {
        guard queuedSlot[t] != nil, let q = queuedBeats[t] else { return nil }
        return ClipClock.wait(now: live.beat, from: q.from, at: q.at)
    }
}
