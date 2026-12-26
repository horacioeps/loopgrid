import Foundation
import LoopGridRemote

/// Los pads de batería dentro del mezclador: golpes polifónicos con grupos de choke, el patrón
/// grabado sonando en bucle con el transporte, REPEAT con el pad mantenido y el metrónomo.
///
/// Todo ocurre en el hilo de audio, con las mismas reglas que el resto del mezclador: sin
/// bloqueos ni reservas de memoria. Las voces no guardan referencias a los samples (solo el
/// número de banco y de pad), así que cambiar de banco no libera nada aquí: el banco viejo
/// sigue vivo hasta que su última voz se apaga y entonces se devuelve al hilo principal.
final class DrumEngine {
    static let voiceCount = 32
    /// Tiempo de un golpe con el transporte parado.
    static let stopped = -1000.0
    /// Como mucho, voces sonando a la vez del mismo pad (REPEAT con samples largos).
    static let voicesPerPad = 4

    struct Voice {
        var active = false
        /// 0 = banco actual, 1 = el anterior (apagándose), 2 = los sonidos del teclado (`Tones`).
        var kit = 0
        var pad = 0
        /// Fotogramas de espera antes de empezar (golpes del patrón dentro del bloque).
        var delay = 0
        var pos = 0.0
        var step = 1.0
        var gain: Float = 1
        /// Choke: desde este fotograma del bloque, cae a cero en `releaseStep`.
        var releaseAt = Int.max
        var env: Float = 1
        var age: Int64 = 0
        /// LOOP: al llegar al final vuelve al principio mientras siga el dedo. `laps`: vueltas dadas.
        var loop = false
        var laps = 0
        var vel: Float = 0
        var semis = 0
    }

    struct Held {
        var on = false
        var semis = 0
        var vel: Float = 0.8
    }

    private unowned let mixer: Mixer
    private let sampleRate: Double
    private var kits: [DrumKitBuffer?] = [nil, nil, nil]
    private var voices = [Voice](repeating: Voice(), count: DrumEngine.voiceCount)
    private var pattern: DrumPatternBuffer?
    private var held = [Held](repeating: Held(), count: DrumCatalog.padCount)
    private var repeatDivision = 0.25
    private var metronome = false
    private var volumeTarget: Float = 0.7
    private var volume: Float = 0.7
    private var counter: Int64 = 0
    private let releaseStep: Float
    private let smoothing: Float
    private let busL: UnsafeMutablePointer<Float>
    private let busR: UnsafeMutablePointer<Float>
    /// Clic del metrónomo: dónde va (-1 = callado), frecuencia y fuerza.
    private var clickPos = -1
    private var clickDelay = 0
    private var clickHz = 1000.0
    private var clickAmp: Float = 0.3
    private(set) var peak: Float = 0
    /// El bloque que se está haciendo, para decir en qué tiempo empieza cada vuelta de LOOP.
    private var now = (playing: false, beat: 0.0, bpf: 0.0)
    /// Dónde acabó el bloque anterior en cada reloj: el siguiente empieza justo ahí, aunque el
    /// tiempo calculado difiera en el último decimal (si no, una nota en la frontera sonaba dos veces).
    private var patternEnd = -1.0
    private var repeatEnd = -1.0
    private var clickEnd = -1.0

    @inline(__always) private static func start(_ beat0: Double, _ prevEnd: inout Double, end: Double) -> Double {
        let s = abs(beat0 - prevEnd) < 1e-6 ? prevEnd : beat0
        prevEnd = end
        return s
    }

    init(mixer: Mixer, sampleRate: Double, maxBlock: Int) {
        self.mixer = mixer
        self.sampleRate = sampleRate
        releaseStep = 1 / Float(max(1, Int(0.006 * sampleRate)))
        smoothing = 1 - expf(Float(-1.0 / (0.01 * sampleRate)))
        busL = .allocate(capacity: maxBlock)
        busR = .allocate(capacity: maxBlock)
    }

    deinit {
        busL.deallocate()
        busR.deallocate()
    }

    // MARK: - Órdenes (en el hilo de audio, desde `Mixer.applyCommands`)

    func setKit(_ kit: DrumKitBuffer) {
        // Si aún se apagaba otro banco, se corta ya.
        if let old = kits[1] {
            for i in voices.indices where voices[i].active && voices[i].kit == 1 { voices[i].active = false }
            mixer.retire(old)
        }
        for i in voices.indices where voices[i].active && voices[i].kit == 0 { voices[i].kit = 1 }
        kits[1] = kits[0]
        kits[0] = kit
    }

    /// Los sonidos del teclado: se ponen una vez.
    func setTones(_ k: DrumKitBuffer) {
        guard kits[2] == nil else { mixer.retire(k); return }
        kits[2] = k
    }

    func tone(_ index: Int, velocity: Float, semis: Int) { trigger(pad: index, vel: velocity, semis: semis, delay: 0, bank: 2) }

    func setPattern(_ p: DrumPatternBuffer?) {
        if let old = pattern { mixer.retire(old) }
        pattern = p
    }

    func setVolume(_ g: Float) { volumeTarget = g }
    func setMetronome(_ on: Bool) { metronome = on }
    func setRepeatDivision(_ d: Double) { repeatDivision = max(1.0 / 32, min(1, d)) }

    func hold(pad: Int, semis: Int, velocity: Float, on: Bool) {
        guard held.indices.contains(pad) else { return }
        held[pad] = Held(on: on, semis: semis, vel: velocity)
    }

    /// Un golpe del dedo: suena ya (al principio del bloque) y se avisa para grabarlo.
    func hit(pad: Int, velocity: Float, semis: Int, beat: Double) {
        trigger(pad: pad, vel: velocity, semis: semis, delay: 0)
        mixer.emit(.drumHit(pad: pad, velocity: velocity, semis: semis, beat: beat, live: true))
    }

    /// LOOP: el pad suena entero, una vez tras otra, mientras `on`. Al soltar en la primera vuelta la acaba
    /// (un toque suena como siempre); después, calla.
    func loop(pad: Int, velocity: Float, semis: Int, on: Bool, beat: Double) {
        if on {
            guard let slot = trigger(pad: pad, vel: velocity, semis: semis, delay: 0) else { return }
            // Con menos de 30 ms no es un bucle: es un zumbido.
            voices[slot].loop = Double(kits[0]?.pads[pad]?.frames ?? 0) > 0.03 * sampleRate
            mixer.emit(.drumHit(pad: pad, velocity: velocity, semis: semis, beat: beat, live: true))
            return
        }
        for i in voices.indices where voices[i].active && voices[i].kit < 2 && voices[i].pad == pad && voices[i].semis == semis && voices[i].loop {
            voices[i].loop = false
            if voices[i].laps > 0 { voices[i].releaseAt = min(voices[i].releaseAt, 0) }
        }
    }

    // MARK: - Render

    /// `beat0`: tiempo del transporte al principio del bloque (si suena). `clock`: el reloj que
    /// sigue con el transporte parado, para que REPEAT funcione también sin play.
    func render(_ n: Int, out outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>,
                playing: Bool, beat0: Double, clock: Double, bpf: Double) {
        now = (playing, beat0, bpf)
        if playing { schedulePattern(n, beat0: beat0, bpf: bpf) }
        scheduleRepeats(n, clock: playing ? beat0 : clock, bpf: bpf, playing: playing)
        if playing && metronome { scheduleClicks(n, beat0: beat0, bpf: bpf) }

        busL.update(repeating: 0, count: n)
        busR.update(repeating: 0, count: n)
        var anyOld = false
        for v in voices.indices where voices[v].active {
            renderVoice(v, n)
            if voices[v].active && voices[v].kit == 1 { anyOld = true }
        }
        if !anyOld, let old = kits[1] {
            mixer.retire(old)
            kits[1] = nil
        }
        renderClick(n)

        var g = volume
        var pk = peak
        for i in 0..<n {
            g += (volumeTarget - g) * smoothing
            let l = busL[i] * g, r = busR[i] * g
            outL[i] += l
            outR[i] += r
            pk = max(pk, abs(l), abs(r))
        }
        volume = g
        peak = pk
    }

    func takePeak() -> Float {
        let p = peak
        peak = 0
        return p
    }

    private func schedulePattern(_ n: Int, beat0: Double, bpf: Double) {
        let from = Self.start(beat0, &patternEnd, end: beat0 + Double(n) * bpf)
        guard let p = pattern, p.length > 0, !p.notes.isEmpty else { return }
        let span = beat0 + Double(n) * bpf - from
        var local = from.truncatingRemainder(dividingBy: p.length)
        if local < 0 { local += p.length }
        let end = local + span
        // Un bloque puede cruzar el final del patrón: se mira la vuelta de ahora y la siguiente.
        for wrap in 0..<2 {
            let offset = Double(wrap) * p.length
            if local + span < offset { break }
            for note in p.notes {
                let at = note.pos + offset
                guard at >= local, at < end else { continue }
                let abs = from + (at - local)
                guard abs >= note.armedFrom else { continue }
                let delay = min(n - 1, max(0, Int(((abs - beat0) / bpf).rounded())))
                trigger(pad: note.pad, vel: note.vel, semis: note.semis, delay: delay)
                mixer.emit(.drumHit(pad: note.pad, velocity: note.vel, semis: note.semis, beat: abs, live: false))
            }
        }
    }

    private func scheduleRepeats(_ n: Int, clock: Double, bpf: Double, playing: Bool) {
        let end = clock + Double(n) * bpf
        let from = Self.start(clock, &repeatEnd, end: end)
        guard held.contains(where: \.on) else { return }
        let d = repeatDivision
        var k = (from / d - 1e-9).rounded(.up)
        while k * d < end {
            let at = k * d
            let delay = min(n - 1, max(0, Int(((at - clock) / bpf).rounded())))
            for pad in held.indices where held[pad].on {
                trigger(pad: pad, vel: held[pad].vel, semis: held[pad].semis, delay: delay)
                mixer.emit(.drumHit(pad: pad, velocity: held[pad].vel, semis: held[pad].semis,
                                    beat: playing ? at : DrumEngine.stopped, live: true))
            }
            k += 1
        }
    }

    private func scheduleClicks(_ n: Int, beat0: Double, bpf: Double) {
        let end = beat0 + Double(n) * bpf
        let k = (Self.start(beat0, &clickEnd, end: end) - 1e-9).rounded(.up)
        guard k < end else { return }
        clickDelay = min(n - 1, max(0, Int(((k - beat0) / bpf).rounded())))
        clickPos = 0
        let downbeat = Int(k) % 4 == 0
        clickHz = downbeat ? 1600 : 1000
        clickAmp = downbeat ? 0.32 : 0.2
    }

    private func renderClick(_ n: Int) {
        guard clickPos >= 0 else { return }
        let len = Int(0.03 * sampleRate)
        var i = clickDelay
        clickDelay = 0
        while i < n, clickPos < len {
            let t = Double(clickPos) / sampleRate
            let v = Float(sin(2 * .pi * clickHz * t) * exp(-t * 160)) * clickAmp
            busL[i] += v
            busR[i] += v
            clickPos += 1
            i += 1
        }
        if clickPos >= len { clickPos = -1 }
    }

    /// Empieza una voz dentro de `delay` fotogramas. Corta (choke) las de su grupo y, si el
    /// pad ya tiene muchas voces, la más vieja de ese pad.
    @discardableResult
    private func trigger(pad: Int, vel: Float, semis: Int, delay: Int, bank: Int = 0) -> Int? {
        guard let kit = kits[bank], kit.pads.indices.contains(pad), kit.pads[pad] != nil else { return nil }
        counter += 1
        let group = kit.chokes[pad]
        var samePad = 0
        var oldestSame = -1
        for i in voices.indices where voices[i].active && voices[i].kit == bank {
            if group != 0, kit.chokes[voices[i].pad] == group {
                voices[i].releaseAt = min(voices[i].releaseAt, delay)
            } else if voices[i].pad == pad {
                samePad += 1
                if oldestSame < 0 || voices[i].age < voices[oldestSame].age { oldestSame = i }
            }
        }
        if samePad >= Self.voicesPerPad, oldestSame >= 0 { voices[oldestSame].releaseAt = min(voices[oldestSame].releaseAt, delay) }
        // Hueco libre, o la voz más vieja.
        var slot = voices.firstIndex { !$0.active } ?? -1
        if slot < 0 {
            slot = 0
            for i in voices.indices where voices[i].age < voices[slot].age { slot = i }
        }
        let st = semis + kit.semis[pad]
        // Curva de velocidad suave: a 0.5, unos -9 dB.
        let v = max(0, min(1, vel))
        voices[slot] = Voice(active: true, kit: bank, pad: pad, delay: delay, pos: 0,
                             step: st == 0 ? 1 : pow(2, Double(st) / 12), gain: v * v * kit.gains[pad] * 0.9 + 0.1 * v,
                             releaseAt: Int.max, env: 1, age: counter, vel: vel, semis: semis)
        return slot
    }

    private func renderVoice(_ v: Int, _ n: Int) {
        var voice = voices[v]
        guard let kit = kits[voice.kit], let clip = kit.pads[voice.pad] else {
            voices[v].active = false
            return
        }
        let L = clip.left, R = clip.right
        let len = clip.frames
        let lenD = Double(len)
        var i = voice.delay
        voice.delay = max(0, voice.delay - n)
        var pos = voice.pos
        var env = voice.env
        let exact = voice.step == 1
        while i < n {
            if pos >= lenD - 1 {
                guard voice.loop else { voice.active = false; break }
                // La vuelta dura justo lo que el sonido, ni una muestra menos: no se va del compás.
                if pos >= lenD {
                    pos -= lenD
                    voice.laps += 1
                    if i < voice.releaseAt {
                        mixer.emit(.drumHit(pad: voice.pad, velocity: voice.vel, semis: voice.semis,
                                            beat: now.playing ? now.beat + Double(i) * now.bpf : Self.stopped, live: true))
                    }
                } else {
                    busL[i] += L[len - 1] * voice.gain * env
                    busR[i] += R[len - 1] * voice.gain * env
                    pos += voice.step
                    i += 1
                    continue
                }
            }
            if i >= voice.releaseAt {
                env -= releaseStep
                if env <= 0 { voice.active = false; break }
            }
            let g = voice.gain * env
            if exact {
                let k = Int(pos)
                busL[i] += L[k] * g
                busR[i] += R[k] * g
            } else {
                let k = Int(pos)
                let f = Float(pos - Double(k))
                busL[i] += (L[k] + (L[k + 1] - L[k]) * f) * g
                busR[i] += (R[k] + (R[k + 1] - R[k]) * f) * g
            }
            pos += voice.step
            i += 1
        }
        voice.pos = pos
        voice.env = env
        if voice.releaseAt != Int.max { voice.releaseAt = max(0, voice.releaseAt - n) }
        voices[v] = voice
    }
}
