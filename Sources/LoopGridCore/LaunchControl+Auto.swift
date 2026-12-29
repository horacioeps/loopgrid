import Foundation

/// AUTO on the Launch Control XL 3: with Shift held, the solo row is the meta-buttons
/// and the first five of the bottom row, the stars.
///
/// | button | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
/// |---|---|---|---|---|---|---|---|---|
/// | Shift + top | AUTO | − intensity | + intensity | hold | change now | drop | break | ★5 I like it |
/// | Shift + bottom | ★1 | ★2 | ★3 | ★4 | ★5 | | | |
extension LaunchControlXL3 {
    static let autoNames = ["AUTO", "- intensity", "+ intensity", "Hold still", "Change now", "Drop", "Break", "I like it"]

    func autoButton(_ i: Int) {
        let auto = session.auto
        switch i {
        case 0: auto.setOn(!auto.on)
        case _ where !auto.on:
            showTemporary(target: 0x36, name: Self.autoNames[i], value: "AUTO off")
            return
        case 1: auto.nudge(-1)
        case 2: auto.nudge(1)
        case 3: auto.holdToggle()
        case 4: auto.changeNow()
        case 5: auto.drop()
        case 6: auto.breakdown()
        default: auto.rate(5)
        }
        showTemporary(target: 0x36, name: Self.autoNames[i], value: autoStatus())
        refresh(force: false)
    }

    func autoStars(_ n: Int) {
        guard session.auto.on else {
            showTemporary(target: 0x36, name: "\(n) stars", value: "AUTO off")
            return
        }
        session.auto.rate(n)
        showTemporary(target: 0x36, name: String(repeating: "*", count: n), value: autoStatus())
        refresh(force: false)
    }

    /// "peak 70%" or "off": fits on the screen (18 characters).
    func autoStatus() -> String {
        let a = session.auto
        guard a.on else { return a.message == nil ? "off" : "no loops" }
        return "\(Self.sectionShort(a.section)) \(Int((a.intensity * 100).rounded()))%" + (a.hold ? " hold" : "")
    }

    static func sectionShort(_ s: Improviser.Section) -> String {
        switch s {
        case .intro: return "intro"
        case .build: return "build"
        case .peak: return "peak"
        case .breakdown: return "break"
        case .outro: return "ending"
        }
    }

    /// Color of each meta-button: bright if it does something now, dim if not; all dim with AUTO off.
    func autoLED(_ i: Int) -> [UInt8] {
        let a = session.auto
        let colors: [[UInt8]] = [[0, 127, 20], [0, 40, 127], [127, 50, 0], [127, 127, 127],
                                 [127, 110, 0], [127, 0, 0], [0, 110, 127], [127, 80, 0]]
        let c = colors[i]
        func dim(_ f: Double) -> [UInt8] { c.map { UInt8((Double($0) * f).rounded()) } }
        if i == 0 { return a.on ? c : dim(0.15) }
        guard a.on else { return dim(0.06) }
        switch i {
        case 1: return a.bias < -0.01 ? c : dim(0.25)
        case 2: return a.bias > 0.01 ? c : dim(0.25)
        case 3: return a.hold ? c : dim(0.2)
        case 7: return a.stars == 5 ? c : dim(0.25)
        default: return dim(0.35)
        }
    }

    /// Stars: amber up to what the phrase has, dim the rest.
    func starLED(_ n: Int) -> [UInt8] {
        let a = session.auto
        guard a.on else { return [6, 4, 0] }
        return n <= a.stars ? [127, 80, 0] : [20, 12, 0]
    }
}
