import LoopGridCore
import LoopGridRemote
import SwiftUI

/// SEGUIR (modo Autónomo): LoopGrid escucha por el micro la música que suena alrededor y se pone a
/// su tempo y a su fase, como un DJ. El motor está en `LocalEngine` (`LiveListen` + `BeatFollower`).
final class FollowModel: ObservableObject {
    @Published var mode: BeatFollower.Mode = .off
    /// «Tempo y fase» o «solo tempo»: lo que hace el botón al encenderse.
    @Published var phase = UserDefaults.standard.object(forKey: "followPhase") as? Bool ?? true {
        didSet { UserDefaults.standard.set(phase, forKey: "followPhase") }
    }
    @Published var status = BeatFollower.Status()
    /// Por qué no escucha (sin permiso, sin micro…), o nil.
    @Published var problem: String?
    /// Lo pone `PadModel` mientras suena el modo Autónomo.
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
            // Ya escucha: solo cambia lo que hace con ello.
            engine.setFollowMode(m)
            mode = m
            return
        }
        LiveListen.requestPermission { [weak self] ok in
            guard let self else { return }
            guard ok else {
                problem = "Sin permiso de micro (Ajustes › LoopGrid Pad › Micrófono)"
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

    /// Pruebas (AutoTest): audio inyectado en lugar del micro.
    func startInjected(_ samples: [Float], rate: Double, mode m: BeatFollower.Mode) {
        guard let engine else { return }
        do {
            try engine.startFollow(m, inject: samples, injectRate: rate) { [weak self] st in self?.status = st }
            mode = m
        } catch { problem = "\(error)" }
    }

    /// Se acabó el modo Autónomo (otra sesión, Mando…).
    func detach() {
        mode = .off
        status = BeatFollower.Status()
        engine = nil
    }
}

/// Botón SEGUIR de la barra: tocar enciende o apaga; la flecha elige «tempo y fase» o «solo tempo».
/// Encendido enseña el BPM de fuera, la confianza y un punto que late con cada golpe de fuera.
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
                        Text("SEGUIR").font(.lg(size: 12, weight: .heavy))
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
                Picker("Qué hace", selection: Binding(get: { follow.phase }, set: { v in
                    follow.phase = v
                    if follow.mode != .off { follow.set(v ? .phase : .tempo) }
                })) {
                    Text("Tempo y fase").tag(true)
                    Text("Solo tempo").tag(false)
                }
                if let p = follow.problem { Text(p) }
                if on {
                    Text(String(format: "Ida y vuelta %.0f ms%@", st.roundTripMs, st.echoMeasured ? " (medida)" : " (del sistema)"))
                    Text(String(format: "Lo de fuera: %.0f %% de lo que oye el micro", st.externalShare * 100))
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
        if st.lost { return st.bpm > 0 ? "perdido · se queda" : "escuchando…" }
        let c = "\(Int((st.confidence * 100).rounded())) %"
        guard follow.mode == .phase, st.locked else { return c }
        return c + String(format: " · %+.0f ms", st.phaseErrorMs)
    }
}

/// Lo que SEGUIR añade al motor del iPad: el oído, el acople y su reloj (30 veces por segundo).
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
    /// Enciende el micro y el acople. `onStatus` recibe el estado en el hilo principal.
    func startFollow(_ mode: BeatFollower.Mode, inject: [Float]? = nil, injectRate: Double = 48000,
                     onStatus: @escaping (BeatFollower.Status) -> Void) throws {
        stopFollow()
        // SEGUIR mueve el plato A, que manda en el tempo y la fase (el B le sigue).
        let session = deckA
        let listen = LiveListen(mixer: session.mixer)
        // El tempo de la sesión al encender decide entre doble y mitad (y no se mueve después,
        // para que el acople no arrastre al detector).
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
        trace("seguir", "encendido", ["mode": mode.rawValue, "bpm": session.bpm])
    }

    func setFollowMode(_ mode: BeatFollower.Mode) { followRig?.follower.mode = mode }

    func stopFollow() {
        guard let rig = followRig else { return }
        rig.timer?.invalidate()
        rig.follower.mode = .off
        rig.listen.stop()
        followRig = nil
        trace("seguir", "apagado")
    }

    /// Antes de lanzar con el transporte parado: si fuera hay ritmo enganchado, arrancar de forma
    /// que lo lanzado entre en el siguiente «uno» de fuera.
    func followBeforeLaunch(_ command: RemoteCommand) {
        guard let rig = followRig else { return }
        switch command {
        case .launch, .launchScene, .play:
            rig.follower.startAligned(rig.listen.state, now: HostTime.now)
        default:
            break
        }
    }

    /// AutoTest: compás sintético (bombo en 1 y 3, caja en 2 y 4, charles en corcheas) a `bpm`.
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
