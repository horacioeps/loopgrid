import LoopGridCore
import LoopGridRemote
import SwiftUI

/// FOLLOW (Standalone mode): LoopGrid listens through the mic to the music around and matches
/// its tempo and phase, like a DJ. The engine is in `LocalEngine` (`LiveListen` + `BeatFollower`).
final class FollowModel: ObservableObject {
    @Published var mode: BeatFollower.Mode = .off
    /// “Tempo and phase” or “tempo only”: what the button does when turned on.
    @Published var phase = UserDefaults.standard.object(forKey: "followPhase") as? Bool ?? true {
        didSet { UserDefaults.standard.set(phase, forKey: "followPhase") }
    }
    @Published var status = BeatFollower.Status()
    /// Why it isn't listening (no permission, no mic…), or nil.
    @Published var problem: String?
    /// Set by `PadModel` while Standalone mode is playing.
    weak var engine: LocalEngine?

    var available: Bool { engine != nil }

    func toggle() { set(mode == .off ? (phase ? .phase : .tempo) : .off) }

    func set(_ m: BeatFollower.Mode) {
        guard let engine else { return }
        if m == .off {
            engine.stopFollow()
            mode = .off
            return
        }
        problem = nil
        if mode != .off {
            // Already listening: only what it does with it changes.
            engine.setFollowMode(m)
            mode = m
            return
        }
        LiveListen.requestPermission { [weak self] ok in
            guard let self else { return }
            guard ok else {
                problem = "No permission for the mic (Settings › LoopGrid Pad › Microphone)"
                return
            }
            do {
                try engine.startFollow(m) { [weak self] st in self?.status = st }
                mode = m
            } catch {
                problem = "\(error)"
                mode = .off
            }
        }
    }

    /// Tests (AutoTest): audio injected instead of the mic.
    func startInjected(_ samples: [Float], rate: Double, mode m: BeatFollower.Mode) {
        guard let engine else { return }
        do {
            try engine.startFollow(m, inject: samples, injectRate: rate) { [weak self] st in self?.status = st }
            mode = m
        } catch { problem = "\(error)" }
    }

    /// Standalone mode is over (another session, Remote…).
    func detach() {
        mode = .off
        status = BeatFollower.Status()
        engine = nil
    }
}

/// FOLLOW button on the bar: tap turns it on or off; the arrow picks “tempo and phase” or “tempo only”.
/// When on it shows the outside BPM, the confidence and a dot that pulses on each outside beat.
struct FollowButton: View {
    @ObservedObject var follow: FollowModel
    var compact = false

    var body: some View {
        let on = follow.mode != .off
        let st = follow.status
        let good = on && !st.lost && st.confidence >= 0.5
        HStack(spacing: 2) {
            TouchButton { follow.toggle() } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor(on: on, good: good, lost: st.lost))
                        .frame(width: 10, height: 10)
                        .opacity(on && st.bpm > 0 ? max(0.25, 1 - st.beatPhase * 2.5) : 1)
                    if on {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(st.bpm > 0 ? String(format: "%.1f", st.bpm) : "…")
                                .font(.lg(size: 14, weight: .bold).monospacedDigit())
                            Text(caption(st))
                                .font(.lg(size: 10).monospacedDigit())
                                .foregroundColor(on ? .black.opacity(0.7) : PadColor.secondary)
                        }
                    } else {
                        Text("FOLLOW").font(.lg(size: 12, weight: .heavy))
                    }
                }
                .lgFit()
                .padding(.horizontal, 8)
                .frame(minWidth: compact ? 70 : 86, minHeight: 40)
                .background(on ? (good ? PadColor.playing : PadColor.queued) : PadColor.panel)
                .foregroundColor(on ? .black : PadColor.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Menu {
                Picker("What it does", selection: Binding(get: { follow.phase }, set: { v in
                    follow.phase = v
                    if follow.mode != .off { follow.set(v ? .phase : .tempo) }
                })) {
                    Text("Tempo and phase").tag(true)
                    Text("Tempo only").tag(false)
                }
                if let p = follow.problem { Text(p) }
                if on {
                    Text(String(format: "Round trip %.0f ms%@", st.roundTripMs, st.echoMeasured ? " (measured)" : " (from the system)"))
                    Text(String(format: "Outside sound: %.0f%% of what the mic hears", st.externalShare * 100))
                }
            } label: {
                Image(systemName: follow.problem != nil ? "exclamationmark.triangle" : "chevron.down")
                    .font(.lgIcon(size: 13, weight: .bold))
                    .frame(width: 26, height: 40)
                    .background(PadColor.panel)
                    .foregroundColor(follow.problem != nil ? PadColor.queued : PadColor.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func dotColor(on: Bool, good: Bool, lost: Bool) -> Color {
        guard on else { return PadColor.secondary.opacity(0.6) }
        return good ? .black : (lost ? Color.red : .black.opacity(0.6))
    }

    private func caption(_ st: BeatFollower.Status) -> String {
        if st.lost { return st.bpm > 0 ? "lost · holding" : "listening…" }
        let c = "\(Int((st.confidence * 100).rounded()))%"
        guard follow.mode == .phase, st.locked else { return c }
        return c + String(format: " · %+.0f ms", st.phaseErrorMs)
    }
}

/// What FOLLOW adds to the iPad engine: the ear, the lock and its clock (30 times a second).
final class FollowRig {
    let listen: LiveListen
    let follower: BeatFollower
    var timer: Timer?

    init(listen: LiveListen, follower: BeatFollower) {
        self.listen = listen
        self.follower = follower
    }
}

extension LocalEngine {
    /// Turns on the mic and the lock. `onStatus` receives the state on the main thread.
    func startFollow(_ mode: BeatFollower.Mode, inject: [Float]? = nil, injectRate: Double = 48000,
                     onStatus: @escaping (BeatFollower.Status) -> Void) throws {
        stopFollow()
        // FOLLOW moves deck A, which leads tempo and phase (B follows it).
        let session = deckA
        let listen = LiveListen(mixer: session.mixer)
        // The session tempo at switch-on decides between double and half (and doesn't move afterwards,
        // so that the lock doesn't drag the detector).
        listen.preferredBpm = session.bpm
        try listen.start(inject: inject, injectRate: injectRate)
        let follower = BeatFollower(mixer: session.mixer, sessionBpm: { session.bpm }, setSessionBpm: { session.setBpm($0) })
        follower.mode = mode
        let rig = FollowRig(listen: listen, follower: follower)
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak rig] _ in
            guard let rig else { return }
            onStatus(rig.follower.tick(rig.listen.state, now: HostTime.now))
        }
        RunLoop.main.add(timer, forMode: .common)
        rig.timer = timer
        followRig = rig
        trace("seguir", "on", ["mode": mode.rawValue, "bpm": session.bpm])
    }

    func setFollowMode(_ mode: BeatFollower.Mode) { followRig?.follower.mode = mode }

    func stopFollow() {
        guard let rig = followRig else { return }
        rig.timer?.invalidate()
        rig.follower.mode = .off
        rig.listen.stop()
        followRig = nil
        trace("seguir", "off")
    }

    /// Before launching with the transport stopped: if there is a locked rhythm outside, start so
    /// that what is launched comes in on the next outside “one”.
    func followBeforeLaunch(_ command: RemoteCommand) {
        guard let rig = followRig else { return }
        switch command {
        case .launch, .launchScene, .play:
            rig.follower.startAligned(rig.listen.state, now: HostTime.now)
        default:
            break
        }
    }

    /// AutoTest: synthetic bar (kick on 1 and 3, snare on 2 and 4, hi-hat in eighths) at `bpm`.
    static func testBeat(bpm: Double, seconds: Double, rate: Double = 48000) -> [Float] {
        let spb = rate * 60 / bpm
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        var seed: UInt64 = 7
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: seed >> 11) % 2000) / 1000 - 1
        }
        var beat = 0
        var t0 = 0.0
        while Int(t0) < n {
            let at = Int(t0)
            let kick = beat % 2 == 0
            for i in 0..<Int(0.2 * rate) where at + i < n {
                let t = Double(i) / rate
                if kick { out[at + i] += Float(0.8 * sin(2 * .pi * (55 + 60 * exp(-t / 0.03)) * t) * exp(-t / 0.1)) }
                else if t < 0.15 { out[at + i] += 0.4 * noise() * Float(exp(-t / 0.04)) }
            }
            for h in [0, Int(spb / 2)] {
                for i in 0..<Int(0.03 * rate) where at + h + i < n {
                    out[at + h + i] += 0.1 * noise() * Float(exp(-Double(i) / rate / 0.01))
                }
            }
            beat += 1
            t0 += spb
        }
        return out
    }
}
