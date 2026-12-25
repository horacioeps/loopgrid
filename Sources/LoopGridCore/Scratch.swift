import Darwin
import Foundation
import Synchronization

/// Órdenes de la superficie de SCRATCH para el hilo de audio (`MixerCommand.scratch`).
/// `t`: hora del aparato del dedo, en segundos; `d`: cuánto se ha movido el disco desde
/// que se tocó, en fracciones del clip (ver `ScratchCommand`).
public enum ScratchInput: @unchecked Sendable {
    case arm(track: Int, clip: ClipBuffer)
    case grab(t: Double, fader: Float, delay: Double)
    case move(t: Double, d: Double, fader: Float)
    case release(t: Double)
    case fader(Float)
    case disarm
}

/// El disco: una sola cabeza de lectura sobre el clip elegido, movida por el dedo.
///
/// - El dedo llega como puntos (hora, desplazamiento). Se reproducen con un retraso fijo desde
///   el primero (el del toque) y se unen con rectas: los puntos que llegan a trompicones suenan
///   con el ritmo del dedo. Si uno llega tarde, el retraso crece lo justo, sin saltos.
/// - La posición sigue a esa recta con dos polos de 4 ms (un muelle sin rebote): ni la posición
///   ni la velocidad dan escalones, así que no hay clics aunque el dedo dé tirones.
/// - Lectura cúbica (Hermite) a velocidad variable, también hacia atrás; despacio, paso bajo
///   (como un vinilo a pocas vueltas) y mudo si el disco está parado.
/// - Al soltar, se funde (~6 ms) con lo que suena debajo, que siguió a tempo: «slip», como
///   en los platos de DJ. El eje Y es un corte de volumen (crossfader) que vale también sin dedo.
///
/// Todo en el hilo de audio, sin reservar memoria: los puntos van a un anillo fijo.
final class ScratchEngine {
    struct Point {
        var f: Double
        var d: Double
        var fader: Float
    }

    unowned let mixer: Mixer
    let sampleRate: Double
    /// Velocidad máxima de lectura (×). Un tirón de dedo más rápido se queda en esto.
    static let maxSpeed = 6.0

    private let ring: UnsafeMutablePointer<Point>
    private let capacity = 512
    private var ringHead = 0
    private var ringCount = 0
    /// El último punto alcanzado; de él a el siguiente de la cola, en recta.
    private var cur = Point(f: 0, d: 0, fader: 1)
    private var lastT = 0.0

    /// Pista del clip elegido (-1: ninguno).
    private(set) var track = -1
    private var clip: ClipBuffer?
    /// Clip elegido mientras aún sonaba el anterior: entra al acabar su fundido.
    private var hasNext = false
    private var nextClip: ClipBuffer?
    private var nextTrack = -1

    private var grabbed = false
    private var needInit = false
    /// La cabeza suena (con dedo o fundiéndose al soltar).
    private var active = false
    private var mix: Float = 0
    private var y1 = 0.0
    private var y2 = 0.0
    private(set) var velocity = 0.0
    private var grabPos = 0.0
    private var base = 0.0
    private var releaseAt = Double.infinity
    private var faderTarget: Float = 1
    /// El corte sin dedo en el disco (botón CORTE): manda en cuanto se suelta.
    private var freeFader: Float = 1
    private var fader: Float = 1
    private var lpL1: Float = 0, lpL2: Float = 0, lpR1: Float = 0, lpR2: Float = 0
    private var parked = 0.0

    private let spring: Double
    /// El corte del dedo va retrasado lo que tarda el muelle en dar la vuelta (~6,5 ms): así
    /// cae justo cuando el disco cambia de sentido, como lo hizo el dedo (chirp, transformer).
    private let faderHist: UnsafeMutablePointer<Float>
    private let faderMask = 1023
    private var faderWrite = 0
    private let faderLag: Int
    private let mixIn: Float
    private let mixOut: Float
    private let faderSmooth: Float
    private let twoPiOverSr: Float

    /// Dónde va la cabeza, en fracción del clip (0...1), para pintarla desde el hilo principal.
    private let headBits = Atomic<UInt64>(0)
    var head: Double { Double(bitPattern: headBits.load(ordering: .relaxed)) }
    /// Pruebas: la cabeza en fotogramas del clip, sin dar la vuelta (para medir velocidades).
    var headFrames: Double { y2 }
    var isActive: Bool { active }

    init(mixer: Mixer, sampleRate: Double) {
        self.mixer = mixer
        self.sampleRate = sampleRate
        ring = .allocate(capacity: capacity)
        ring.initialize(repeating: Point(f: 0, d: 0, fader: 1), count: capacity)
        spring = 1 - exp(-1 / (0.004 * sampleRate))
        mixIn = 1 - expf(Float(-1 / (0.002 * sampleRate)))
        mixOut = 1 - expf(Float(-1 / (0.006 * sampleRate)))
        faderSmooth = 1 - expf(Float(-1 / (0.0008 * sampleRate)))
        twoPiOverSr = Float(2 * Double.pi / sampleRate)
        faderHist = .allocate(capacity: faderMask + 1)
        faderHist.initialize(repeating: 1, count: faderMask + 1)
        faderLag = min(faderMask, Int(0.0065 * sampleRate))
    }

    deinit {
        ring.deallocate()
        faderHist.deallocate()
    }

    /// Pruebas: el corte que se aplica ahora (0 cerrado, 1 abierto).
    var faderNow: Float { fader }

    // MARK: - Órdenes (hilo de audio, al principio del bloque)

    private func push(_ p: Point) {
        if ringCount == capacity { // lleno: se pierde el más viejo
            ringHead = (ringHead + 1) % capacity
            ringCount -= 1
        }
        ring[(ringHead + ringCount) % capacity] = p
        ringCount += 1
    }

    /// Último punto conocido (el de la cola, o el tramo en curso).
    private var lastPoint: Point { ringCount > 0 ? ring[(ringHead + ringCount - 1) % capacity] : cur }

    func apply(_ c: ScratchInput, frame: Int64) {
        let now = Double(frame)
        switch c {
        case .arm(let t, let newClip):
            if track == t, clip === newClip, !hasNext {
                mixer.retire(newClip)
            } else if active {
                if hasNext, let old = nextClip { mixer.retire(old) }
                hasNext = true
                nextClip = newClip
                nextTrack = t
            } else {
                switchTo(newClip, track: t)
            }

        case .disarm:
            if active {
                grabbed = false
                if hasNext, let old = nextClip { mixer.retire(old) }
                hasNext = true
                nextClip = nil
                nextTrack = -1
            } else {
                switchTo(nil, track: -1)
            }

        case .grab(let t, let f, let delay):
            guard clip != nil else { break }
            grabbed = true
            needInit = true
            releaseAt = .infinity
            base = now + max(0, delay) * sampleRate - t * sampleRate
            ringCount = 0
            let p = Point(f: now + max(0, delay) * sampleRate, d: 0, fader: f)
            cur = Point(f: now, d: 0, fader: f)
            faderHist.update(repeating: f, count: faderMask + 1)
            push(p)
            lastT = t

        case .move(let t, let d, let f):
            guard grabbed else { break }
            let last = lastPoint
            var at = t * sampleRate + base
            if at < now {
                // Llegó tarde: se mantiene lo de ahora y el punto entra con la misma separación
                // que tenía con el anterior. El retraso crece lo justo para el resto del gesto.
                let gap = min(max(0, t - lastT), 0.05) * sampleRate
                if ringCount == 0, cur.f < now { push(Point(f: now, d: cur.d, fader: cur.fader)) }
                at = max(now, lastPoint.f) + gap
                base = at - t * sampleRate
            }
            at = max(at, last.f)
            push(Point(f: at, d: d, fader: f))
            lastT = t

        case .release(let t):
            guard grabbed else { break }
            releaseAt = max(t * sampleRate + base, lastPoint.f, now)

        case .fader(let f):
            freeFader = max(0, min(1, f))
            if !grabbed { faderTarget = freeFader }
        }
    }

    private func switchTo(_ newClip: ClipBuffer?, track t: Int) {
        if let old = clip { mixer.retire(old) }
        clip = newClip
        track = newClip == nil ? -1 : t
        parked = 0
        grabbed = false
        needInit = false
        ringCount = 0
        faderTarget = 1
        freeFader = 1
        fader = 1
        headBits.store(0, ordering: .relaxed)
    }

    // MARK: - Audio

    @inline(__always)
    static func hermite(_ x: UnsafeMutablePointer<Float>, _ i0: Int, _ frac: Float, _ n: Int, loop: Bool) -> Float {
        @inline(__always) func at(_ i: Int) -> Float {
            if loop { var k = i % n; if k < 0 { k += n }; return x[k] }
            return x[min(n - 1, max(0, i))]
        }
        let xm1 = at(i0 - 1), x0 = at(i0), x1 = at(i0 + 1), x2 = at(i0 + 2)
        let c1 = 0.5 * (x1 - xm1)
        let c2 = xm1 - 2.5 * x0 + 2 * x1 - 0.5 * x2
        let c3 = 0.5 * (x2 - xm1) + 1.5 * (x0 - x1)
        return ((c3 * frac + c2) * frac + c1) * frac + x0
    }

    /// Mezcla el disco en la pista `track`, ya renderizada en `L`/`R` (lo de debajo). `main`: la
    /// voz que suena en la pista tras este bloque; `bpf`: tiempos por fotograma.
    func render(_ L: UnsafeMutablePointer<Float>, _ R: UnsafeMutablePointer<Float>, _ n: Int, frame: Int64,
                main: Mixer.Voice?, bpf: Double) {
        guard let clip else { return }
        let frames = Double(clip.frames)
        let loop = clip.isLoop
        let mainIsClip = main.map { $0.clip === clip } ?? false
        let mainStep = loop ? clip.framesPerBeat * bpf : 1

        if needInit {
            needInit = false
            // El dedo para el disco: arranca donde va y a su velocidad, y se frena en ~12 ms
            // (el punto de reposo queda por delante lo que recorre al frenar: sin vaivén).
            var p: Double, s: Double
            if active {
                p = y2; s = velocity
            } else if mainIsClip, let m = main {
                p = m.pos - Double(n) * mainStep; s = mainStep
            } else {
                p = parked; s = 0
            }
            if loop { p = p.truncatingRemainder(dividingBy: frames); if p < 0 { p += frames } }
            y2 = p
            y1 = p + s / spring
            grabPos = p + 2 * s / spring
            velocity = s
            if !active {
                let i0 = Int(p.rounded(.down))
                let fr = Float(p - Double(i0))
                lpL1 = Self.hermite(clip.left, i0, fr, clip.frames, loop: loop); lpL2 = lpL1
                lpR1 = Self.hermite(clip.right, i0, fr, clip.frames, loop: loop); lpR2 = lpR1
            }
            active = true
        }

        if active {
            let lastFrame = frames - 1
            for i in 0..<n {
                let f = Double(frame) + Double(i)
                while ringCount > 0, ring[ringHead].f <= f {
                    cur = ring[ringHead]
                    ringHead = (ringHead + 1) % capacity
                    ringCount -= 1
                }
                var d = cur.d
                let fd = cur.fader
                if ringCount > 0 {
                    let next = ring[ringHead]
                    if next.f > cur.f { d += (next.d - cur.d) * (f - cur.f) / (next.f - cur.f) }
                }
                if grabbed {
                    faderHist[faderWrite & faderMask] = fd
                    faderTarget = faderHist[(faderWrite - faderLag) & faderMask]
                    faderWrite &+= 1
                    if f >= releaseAt {
                        grabbed = false
                        faderTarget = freeFader
                    }
                }
                var target = grabPos + d * frames
                if !loop { target = min(lastFrame, max(0, target)) }
                y1 += (target - y1) * spring
                let v = min(Self.maxSpeed, max(-Self.maxSpeed, (y1 - y2) * spring))
                y2 += v
                velocity = v

                let i0 = Int(y2.rounded(.down))
                let fr = Float(y2 - Double(i0))
                let sl = Self.hermite(clip.left, i0, fr, clip.frames, loop: loop)
                let sr = Self.hermite(clip.right, i0, fr, clip.frames, loop: loop)
                // Vinilo: a poca velocidad, menos agudos (corte a 18 kHz × velocidad); parado, mudo.
                let sp = Float(abs(v))
                let fc = 18000 * sp
                let c: Float = fc >= 16000 ? 1 : 1 - expf(-twoPiOverSr * max(60, fc))
                lpL1 += (sl - lpL1) * c; lpL2 += (lpL1 - lpL2) * c
                lpR1 += (sr - lpR1) * c; lpR2 += (lpR1 - lpR2) * c
                let still = min(1, sp / 0.05)
                mix += ((grabbed ? 1 : 0) - mix) * (grabbed ? mixIn : mixOut)
                fader += (faderTarget - fader) * faderSmooth
                L[i] = (L[i] * (1 - mix) + lpL2 * still * mix) * fader
                R[i] = (R[i] * (1 - mix) + lpR2 * still * mix) * fader
            }
            if !grabbed && mix < 0.0005 {
                active = false
                mix = 0
                parked = y2
                if !loop { parked = min(lastFrame, max(0, parked)) }
            }
        } else if fader != 1 || faderTarget != 1 {
            // Sin dedo: el corte vale también para lo que suena (transformer con el botón CORTE).
            for i in 0..<n {
                fader += (faderTarget - fader) * faderSmooth
                L[i] *= fader
                R[i] *= fader
            }
            if faderTarget == 1 && fader > 0.9999 { fader = 1 }
        }

        if !active, mainIsClip, let m = main { parked = m.pos }
        var h = (active ? y2 : parked) / frames
        if loop { h -= h.rounded(.down) } else { h = min(1, max(0, h)) }
        headBits.store(h.bitPattern, ordering: .relaxed)

        if !active && hasNext {
            hasNext = false
            let c = nextClip
            nextClip = nil
            switchTo(c, track: nextTrack)
        }
    }
}
