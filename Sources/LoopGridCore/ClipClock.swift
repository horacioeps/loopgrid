import Foundation

/// Por dónde va un clip. Se calcula igual que en el mezclador: tiempo de la música menos el tiempo en que entró.
public struct ClipClock: Equatable, Sendable {
    /// De 0 a 1: lo que ha pasado de esta vuelta.
    public var fraction: Double
    /// El tiempo que suena (desde 1) y cuántos tiene.
    public var beat: Int
    public var total: Int
    /// Tiempos enteros que faltan, contando el que suena.
    public var left: Int
    /// Vueltas al loop, desde 1. Un golpe suelto se queda en 1.
    public var lap: Int

    public init(now: Double, start: Double, length: Double, loops: Bool) {
        let length = max(length, 0.001)
        // El reloj llega con decimales: 3,9999999 es el tiempo 4.
        let run = max(0, now - start + 1e-6)
        lap = loops ? Int(run / length) + 1 : 1
        let inside = loops ? run.truncatingRemainder(dividingBy: length) : min(run, length)
        fraction = min(1, inside / length)
        total = max(1, Int(length.rounded(.up)))
        beat = min(total, Int(inside) + 1)
        left = max(1, Int((length - inside).rounded(.up)))
    }

    /// Lo que falta para algo que espera a su compás.
    public static func wait(now: Double, from: Double, at: Double) -> (left: Int, fraction: Double) {
        (max(1, Int((at - now - 1e-6).rounded(.up))), at > from ? max(0, min(1, (now - from) / (at - from))) : 1)
    }
}

extension SessionController {
    /// Largo del clip en tiempos. En un golpe suelto, lo que dura a este tempo.
    public func lengthBeats(_ id: SlotID) -> Double? {
        guard let plan = slot(id).plan else { return nil }
        return plan.kind == .loop ? plan.beats : Double(plan.outFrames) / mixer.sampleRate * bpm / 60
    }

    /// Por dónde va ese clip, si es el que suena en su columna.
    public func clock(_ id: SlotID) -> ClipClock? {
        guard playingSlot[id.track] == id.scene, let start = startBeats[id.track], let plan = slot(id).plan, let n = lengthBeats(id) else { return nil }
        return ClipClock(now: live.beat, start: start, length: n, loops: plan.kind == .loop)
    }

    /// Cuánto falta para lo que espera en la columna: que entre un clip o que se pare.
    public func wait(track t: Int) -> (left: Int, fraction: Double)? {
        guard queuedSlot[t] != nil, let q = queuedBeats[t] else { return nil }
        return ClipClock.wait(now: live.beat, from: q.from, at: q.at)
    }
}
