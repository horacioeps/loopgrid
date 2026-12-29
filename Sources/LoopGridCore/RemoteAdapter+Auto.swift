import Foundation
import LoopGridRemote

/// AUTO over the protocol: the same for the iPad in Remote mode (via the Mac) and in Standalone.
extension RemoteAdapter {
    public static func autoState(_ session: SessionController) -> RemoteAuto {
        let a = session.auto
        return RemoteAuto(on: a.on, section: a.section.rawValue, intensity: a.intensity, bias: a.bias,
                          phraseStart: Int((a.phraseStartBeat * 4).rounded()), barsPerPhrase: a.barsPerPhrase,
                          hold: a.hold, stars: a.stars, manual: a.manual, message: a.message)
    }

    /// `param("auto/on|nudge|hold|change|drop|break|rate")`.
    static func applyAuto(_ p: [String], value: Double, to s: SessionController) {
        let a = s.auto
        switch p.first ?? "" {
        case "on": a.setOn(value > 0.5)
        case "nudge": a.nudge(value >= 0 ? 1 : -1)
        case "hold": a.holdToggle()
        case "change": a.changeNow()
        case "drop": a.drop()
        case "break": a.breakdown()
        case "slower": a.slower()
        case "explore": a.exploreToggle()
        case "rate": a.rate(Int(value.rounded()))
        default: trace("remote", "AUTO parameter with no target", ["target": p.joined(separator: "/"), "value": value])
        }
    }
}
