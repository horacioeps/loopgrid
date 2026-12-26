import Darwin
import Foundation
import Synchronization

/// Audio de un clip ya warpeado, listo para el hilo de audio. Inmutable.
public final class ClipBuffer: @unchecked Sendable {
    private static let counter = Atomic<Int>(0)

    public let id: Int
    public let left: UnsafeMutablePointer<Float>
    public let right: UnsafeMutablePointer<Float>
    public let frames: Int
    public let isLoop: Bool
    /// Longitud en tiempos (solo loops).
    public let beats: Double
    /// Tempo al que se renderizó: si el proyecto va a otro, el mezclador hace varispeed.
    public let renderedBpm: Double
    public let label: String

    public init(_ buffer: StereoBuffer, isLoop: Bool, beats: Double, renderedBpm: Double, label: String) {
        id = Self.counter.wrappingAdd(1, ordering: .relaxed).newValue
        let n = max(1, buffer.frames)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        l.initialize(repeating: 0, count: n)
        r.initialize(repeating: 0, count: n)
        if buffer.frames > 0 {
            buffer.left.withUnsafeBufferPointer { l.update(from: $0.baseAddress!, count: buffer.frames) }
            buffer.right.withUnsafeBufferPointer { r.update(from: $0.baseAddress!, count: buffer.frames) }
        }
        frames = n
        left = l
        right = r
        self.isLoop = isLoop
        self.beats = beats
        self.renderedBpm = renderedBpm
        self.label = label
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    var framesPerBeat: Double { beats > 0 ? Double(frames) / beats : 1 }
}

/// Lanzamiento de una escena: va en una sola orden para que todos los clips caigan en el mismo compás.
public final class SceneBatch: @unchecked Sendable {
    public struct Entry: Sendable {
        public var track: Int
        public var slot: Int
        /// nil: parar la pista (casilla vacía en la escena).
        public var clip: ClipBuffer?
        public init(track: Int, slot: Int, clip: ClipBuffer?) {
            self.track = track
            self.slot = slot
            self.clip = clip
        }
    }

    public let scene: Int
    public let entries: [Entry]
    /// Cuantización mínima en tiempos (4 = al compás siguiente aunque la sesión cuantice menos).
    public let minQuantum: Double
    /// Tiempo exacto en que entra (las secuencias por columna); nil: donde diga la cuantización.
    public let at: Double?
    public init(scene: Int, entries: [Entry], minQuantum: Double = 0, at: Double? = nil) {
        self.at = at
        self.scene = scene
        self.entries = entries
        self.minQuantum = minQuantum
    }
}

/// MORPHING: unas pistas pasan por una serie de clips (los pasos de una TRAVESÍA, o solo dos: un
/// fundido cruzado) con el clip que sale y el que entra sonando a la vez, como el crossfader de un DJ.
/// La posición va de 0 (lo que suena al empezar) a `steps − 1` (el último paso): entre el paso k y el
/// k+1, el de k baja con cos y el de k+1 sube con sin (potencia constante). Sola, avanza un paso cada
/// `stepBeats` tiempos desde el compás siguiente; a mano (`morphPosition`), sigue al dedo al momento.
/// Todo en fase: cada clip se lee en la posición que le toca por el tiempo musical.
public final class MorphBatch: @unchecked Sendable {
    public struct Lane: Sendable {
        public var track: Int
        /// Casilla y clip de cada paso (-1 / nil: callada). El paso 0 es solo informativo: el
        /// mezclador parte de lo que suena de verdad en la pista.
        public var slots: [Int]
        public var clips: [ClipBuffer?]
        public init(track: Int, slots: [Int], clips: [ClipBuffer?]) {
            self.track = track
            self.slots = slots
            self.clips = clips
        }
    }

    /// Para casar los eventos con el morphing que los causó (uno nuevo sustituye al anterior).
    public let id: Int
    public let lanes: [Lane]
    public let steps: Int
    public let stepBeats: Double
    /// Cuantización mínima del arranque (4 = en el compás siguiente).
    public let minQuantum: Double

    public init(id: Int, lanes: [Lane], steps: Int, stepBeats: Double, minQuantum: Double = 4) {
        self.id = id
        self.steps = max(2, steps)
        self.lanes = lanes.map { l in
            var l = l
            while l.clips.count < max(2, steps) { l.clips.append(l.clips.last ?? nil); l.slots.append(l.slots.last ?? -1) }
            return l
        }
        self.stepBeats = max(0.25, stepBeats)
        self.minQuantum = minQuantum
    }

    /// Fundido cruzado de `beats` tiempos de lo que suena a `entries` (como una escena: clip nil = callar).
    public convenience init(id: Int, crossfade entries: [SceneBatch.Entry], beats: Double, minQuantum: Double = 4) {
        self.init(id: id, lanes: entries.map { Lane(track: $0.track, slots: [-1, $0.clip == nil ? -1 : $0.slot], clips: [nil, $0.clip]) },
                  steps: 2, stepBeats: beats, minQuantum: minQuantum)
    }
}

/// Nuevo sitio de cada casilla de una pista al reordenarla: `map[vieja] = nueva`.
/// Tamaño fijo para cruzar al hilo de audio sin reservar ni liberar memoria allí.
public struct SlotMap: Sendable, Equatable {
    var values: (Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8) = (0, 1, 2, 3, 4, 5, 6, 7)

    public init() {}

    public subscript(i: Int) -> Int {
        get { withUnsafeBytes(of: values) { Int($0.load(fromByteOffset: i, as: Int8.self)) } }
        set { withUnsafeMutableBytes(of: &values) { $0.storeBytes(of: Int8(newValue), toByteOffset: i, as: Int8.self) } }
    }

    public static func == (a: SlotMap, b: SlotMap) -> Bool { (0..<8).allSatisfy { a[$0] == b[$0] } }
}

public enum MixerCommand: @unchecked Sendable {
    case launch(track: Int, slot: Int, clip: ClipBuffer)
    case launchScene(SceneBatch)
    case stopTrack(track: Int)
    case stopAll
    case play
    case setTempo(Double)
    case setVolume(track: Int, gain: Float)
    case setMute(track: Int, on: Bool)
    case setSolo(track: Int, on: Bool)
    case setMaster(gain: Float)
    /// En tiempos. 0 = sin cuantizar.
    case setQuantum(Double)
    /// Clip re-renderizado (tempo o tonalidad nuevos): si suena, se cambia en caliente con fundido cruzado.
    case replaceClip(track: Int, slot: Int, clip: ClipBuffer)
    /// Efecto del hueco `slot` (0...2) de la pista, y su mando (0...1).
    case setEffect(track: Int, slot: Int, kind: EffectKind)
    case setEffectAmount(track: Int, slot: Int, amount: Float)
    /// Las casillas de la pista cambian de sitio: lo que suena sigue sonando con su número nuevo.
    case remapSlots(track: Int, map: SlotMap)
    /// Pad mantenido con STUTTER encendido: la pista lee `clip` según el modo (`PerformMode`).
    case perform(track: Int, clip: ClipBuffer)
    case performOff(track: Int)
    /// Tamaño del trozo, en tiempos (0.25 = semicorchea). Se aplica también a lo que ya suena.
    case setPerformDivision(Double)
    case setPerformMode(PerformMode)
    /// Página PADS: banco, patrón, golpe del dedo (`early`: tiempos que se adelanta al grabarlo,
    /// lo que tardó en llegar por la red), pad mantenido con REPEAT y ajustes.
    case drumKit(DrumKitBuffer)
    case drumPattern(DrumPatternBuffer?)
    case drumHit(pad: Int, velocity: Float, semis: Int, early: Double)
    /// El teclado: sus sonidos y una nota (`Tones`).
    case drumTones(DrumKitBuffer)
    case drumTone(index: Int, velocity: Float, semis: Int)
    case drumHold(pad: Int, velocity: Float, semis: Int, on: Bool)
    /// Pad mantenido con LOOP: suena de principio a fin una y otra vez.
    case drumLoop(pad: Int, velocity: Float, semis: Int, on: Bool)
    case drumVolume(Float)
    case metronome(Bool)
    case drumRepeatDivision(Double)
    /// SELEC: la variación en varias pistas a la vez (clip nil = soltar). En una sola orden:
    /// todas empiezan, o se sueltan, en la misma muestra.
    case performBatch(PerformBatch)
    /// Superficie de SCRATCH (`Scratch.swift`).
    case scratch(ScratchInput)
    /// SEGUIR (`BeatFollower.swift`): el tempo efectivo es el de la sesión por este factor. Es el
    /// «nudge» de un DJ: acelera o frena un poco para cuadrar la fase, sin re-warpear nada.
    case setNudge(Double)
    /// SEGUIR con el transporte parado: arranca de forma que en la hora `hostTime` (de la máquina,
    /// en la salida de audio) el transporte vaya por `beat`. Con `beat` negativo, lo que se lance
    /// justo después cae en el tiempo 0, que es el «uno» de la música de fuera.
    case startAligned(beat: Double, hostTime: UInt64)
    /// Desplaza la rejilla de cuantización (en tiempos): los compases de LoopGrid caen en los de fuera.
    case setQuantumOffset(Double)
    /// JUNTOS: el transporte salta a ese tiempo (el del otro aparato), arrancando si hacía falta.
    case seek(beat: Double, hostTime: UInt64)
    /// JUNTOS: lo que suena en la pista entró en ese tiempo (mismo punto del loop en los dos).
    case setStart(track: Int, beat: Double)
    /// MORPHING (`MorphBatch`): sustituye al que hubiera (lo que suena en ese momento es su paso 0).
    case morph(MorphBatch)
    /// El crossfader a mano: posición 0...1 del camino entero. Se sigue al momento (suavizado 25 ms).
    case morphPosition(Double)
    /// Se suelta el crossfader: en el extremo A vuelve a A; si no, sigue solo hacia B.
    case morphRelease
    /// Se acaba el morphing donde esté: cada pista se queda con lo que más suena (fundido de 120 ms).
    case morphCancel
    /// AURICULARES (`PhonesRing.swift`): la pista entera sale por ellos y no por los altavoces.
    case setPhones(track: Int, on: Bool)
    /// Un clip solo por los auriculares, a compás, sin tocar lo que suena en su pista. nil: parar.
    case phonesClip(track: Int, slot: Int, clip: ClipBuffer?)
}

/// Qué hace un pad mantenido con STUTTER encendido. Mismos números que `PerformCatalog`.
public enum PerformMode: Int, Codable, CaseIterable, Sendable {
    /// Repite el trozo en curso.
    case stutter
    /// Suena hacia atrás desde donde iba.
    case reverse
    /// Se frena hasta pararse en 4 trozos (con 1/16, un tiempo).
    case tapeStop
    /// A media velocidad (una octava más grave).
    case halfTime
    /// Corta a ritmo: un trozo suena, el siguiente no.
    case gate
    /// Reordenar: los trozos de cada compás, del último al primero.
    case backwards
    /// Reordenar: un orden al azar, nuevo en cada compás.
    case shuffle
    /// Reordenar: el compás en cuartos, tocados 1-1-3-4.
    case pattern1134
    /// Reordenar: cada trozo al revés, en su sitio.
    case sliceReverse
}

/// Orden de hasta 16 trozos, de tamaño fijo para el hilo de audio.
struct Perm16 {
    var values: (Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8, Int8) =
        (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)

    subscript(i: Int) -> Int {
        get { withUnsafeBytes(of: values) { Int($0.load(fromByteOffset: i, as: Int8.self)) } }
        set { withUnsafeMutableBytes(of: &values) { $0.storeBytes(of: Int8(newValue), toByteOffset: i, as: Int8.self) } }
    }

    /// Barajado (Fisher-Yates) de los `n` primeros, con un azar fijado por `seed`.
    static func shuffled(_ n: Int, seed: UInt64) -> Perm16 {
        var p = Perm16()
        var x = seed | 1
        for i in stride(from: n - 1, to: 0, by: -1) {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            let j = Int(x % UInt64(i + 1))
            let a = p[i]; p[i] = p[j]; p[j] = a
        }
        return p
    }
}

public enum StopReason: Int, Sendable {
    case replaced, stopped, oneShotEnded, transportStopped
}

public struct Peaks8: Sendable {
    var values: (Float, Float, Float, Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0, 0, 0, 0)

    subscript(i: Int) -> Float {
        get { withUnsafeBytes(of: values) { $0.load(fromByteOffset: i * 4, as: Float.self) } }
        set { withUnsafeMutableBytes(of: &values) { $0.storeBytes(of: newValue, toByteOffset: i * 4, as: Float.self) } }
    }

    public var array: [Float] { (0..<8).map { self[$0] } }
}

public struct MixerStats: Sendable {
    public var renders: Int
    /// Tiempo de cálculo / tiempo del bloque. Por encima de ~0.7 hay riesgo de cortes.
    public var maxLoad: Double
    public var avgLoad: Double
    public var eventDrops: Int
    public var retireDrops: Int
    /// Muestras en las que actuó el limitador suave del master.
    public var clippedSamples: Int
    public var maxBlock: Int
}

public enum MixerEvent: Sendable {
    case transportStarted(frame: Int64)
    case transportStopped(frame: Int64, beat: Double)
    case launchQueued(track: Int, slot: Int, atBeat: Double, nowBeat: Double)
    case stopQueued(track: Int, atBeat: Double, nowBeat: Double)
    case clipStarted(track: Int, slot: Int, beat: Double, frame: Int64)
    case clipStopped(track: Int, slot: Int, beat: Double, frame: Int64, reason: StopReason)
    case clipSwapped(track: Int, slot: Int, beat: Double, frame: Int64)
    case loopWrapped(track: Int, slot: Int, beat: Double, frame: Int64)
    case tempoChanged(bpm: Double, beat: Double, frame: Int64)
    /// Hasta aquí, los eventos de la pista llevan los números de casilla de antes de reordenarla.
    case slotsRemapped(track: Int)
    case meters(beat: Double, frame: Int64, peaks: Peaks8, master: Float)
    case stats(MixerStats)
    /// Sonó un pad. `beat`: tiempo del transporte (`DrumEngine.stopped` si está parado; justo al
    /// arrancar puede ser algo negativo: un golpe adelantado al primer tiempo). `live`: lo tocó un dedo
    /// (o REPEAT), no el patrón grabado.
    case drumHit(pad: Int, velocity: Float, semis: Int, beat: Double, live: Bool)
    /// Un lanzamiento o parada en cola que ya no va a ocurrir (lo ha sustituido un morphing).
    case queueCleared(track: Int)
    /// MORPHING `id`: dónde va (0...`steps` − 1) y si va a mano. Con los medidores.
    case morphMoved(id: Int, x: Double, steps: Int, manual: Bool)
    /// Acabó en el paso `step` (0: volvió a A; `steps` − 1: llegó a B; -1: cortado o sustituido).
    case morphEnded(id: Int, step: Int)
    /// AURICULARES: el clip suelto (un golpe) se acabó solo.
    case phonesEnded
}

/// El mezclador: 8 pistas, un clip sonando por pista, lanzamiento cuantizado.
///
/// Todo lo que pasa aquí ocurre en el hilo de audio. Sin bloqueos y sin reservar
/// memoria: las órdenes llegan por `commands`, los eventos salen por `events` y los
/// clips que dejan de usarse se devuelven por `retired` para liberarse en el hilo
/// principal. El mismo código se ejecuta en tiempo real (AVAudioSourceNode) y en
/// diferido (pruebas y `render`), así que lo que se prueba es lo que suena.
///
/// La posición de cada loop se deriva del tiempo musical en cada bloque, no se
/// acumula: no hay deriva por muchas vueltas que dé.
public final class Mixer: @unchecked Sendable {
    public static let trackCount = 8
    public let sampleRate: Double
    public let maxBlock = 4096

    let commands = SPSCRing<MixerCommand>(capacity: 4096)
    public let events = SPSCRing<MixerEvent>(capacity: 32768)
    let retired = SPSCRing<AnyObject>(capacity: 4096)

    struct Voice {
        var clip: ClipBuffer
        var slot: Int
        var startBeat: Double
        var startFrame: Int64
        var pos: Double = 0
        var gain: Float = 0
        var gainStep: Float
    }

    enum Pending {
        case launch(slot: Int, clip: ClipBuffer, beat: Double)
        case stop(beat: Double)

        var beat: Double {
            switch self {
            case .launch(_, _, let b), .stop(let b): return b
            }
        }
    }

    /// Cómo se lee el clip mientras el dedo sigue en el pad.
    struct Reader {
        var mode: PerformMode
        /// Tiempo en que empezaría el clip (el de la voz que suena, o 0): de ahí sale la rejilla.
        var anchor: Double
        var div: Double
        /// Cuándo se pulsó y por dónde iba el clip (en tiempos).
        var t0: Double
        var from: Double
        /// Stutter: el trozo fijo, en fotogramas del clip.
        var start: Double = 0
        var len: Double = 64
        var pos: Double = 0
        var seed: UInt64 = 0
        var perm = Perm16()
        var permBar = Int.min
        var gate: Float = 1
    }

    /// Lo que hace un pad mantenido, encima de lo que suena.
    struct Perform {
        var clip: ClipBuffer
        var reader: Reader
        /// Lectura anterior, fundiéndose con la nueva al cambiar modo o tamaño (3 ms).
        var old: Reader?
        var oldGain: Float = 0
        var mix: Float = 0
        var on = true
    }

    private func makeReader(_ clip: ClipBuffer, mode: PerformMode, anchor: Double, now: Double, inPhase: Bool) -> Reader {
        let div = performDivision
        var r = Reader(mode: clip.isLoop ? mode : .stutter, anchor: anchor, div: div, t0: now, from: 0,
                       seed: UInt64(bitPattern: frame) &* 0x9E37_79B9_7F4A_7C15 &+ 1)
        guard clip.isLoop else {
            r.len = max(64, div * 60 / bpm * sampleRate)
            return r
        }
        var local = (now - anchor).truncatingRemainder(dividingBy: clip.beats)
        if local < 0 { local += clip.beats }
        let q = (local / div).rounded(.down) * div
        r.from = local
        r.start = q * clip.framesPerBeat
        r.len = max(64, div * clip.framesPerBeat)
        r.pos = inPhase ? (local - q) * clip.framesPerBeat : 0
        return r
    }

    /// Un clip del morphing, ya resuelto: qué clip, su casilla y desde qué tiempo se lee.
    struct MorphSrc {
        var clip: ClipBuffer?
        var slot: Int
        var start: Double
        var startFrame: Int64
        static let silent = MorphSrc(clip: nil, slot: -1, start: 0, startFrame: 0)

        init(clip: ClipBuffer?, slot: Int, start: Double, startFrame: Int64) {
            self.clip = clip
            self.slot = clip == nil ? -1 : slot
            self.start = start
            self.startFrame = startFrame
        }

        init(_ v: Voice) { self.init(clip: v.clip, slot: v.slot, start: v.startBeat, startFrame: v.startFrame) }

        /// Lo mismo sonando (mismo clip en la misma fase).
        func same(_ o: MorphSrc) -> Bool { clip === o.clip && (clip == nil || (start == o.start && startFrame == o.startFrame)) }

        /// Lo que lee el bucle de audio, sin referencias (sin retener ni soltar en cada muestra).
        var tap: MorphTap {
            guard let c = clip else { return MorphTap() }
            return MorphTap(left: c.left, right: c.right, frames: c.frames, loop: c.isLoop, beats: c.beats,
                            fpb: c.framesPerBeat, start: start, startFrame: startFrame)
        }
    }

    struct MorphTap {
        var left: UnsafeMutablePointer<Float>?
        var right: UnsafeMutablePointer<Float>?
        var frames = 1
        var loop = true
        var beats = 1.0
        var fpb = 1.0
        var start = 0.0
        var startFrame: Int64 = 0
    }

    /// Una pista dentro del morphing.
    struct MorphTrack {
        /// Carril del lote; -1: implícito (pista del morphing anterior que sigue hacia su destino).
        var lane: Int
        /// Lo que sonaba al empezar (el paso 0): hasta dos clips (si se cortó otro morphing a medias), con su nivel.
        var headA: MorphSrc = .silent
        var levelA: Float = 1
        var headB: MorphSrc = .silent
        var levelB: Float = 0
        /// Carril implícito: lo que suena del paso 1 en adelante.
        var target: MorphSrc = .silent
        /// Desde qué tiempo (y fotograma, los one-shots) se leen los clips que entran.
        var anchor: Double = 0
        var anchorFrame: Int64 = 0
        /// Casilla que se ha anunciado como la que suena (-1 ninguna).
        var reported: Int = -1
        /// Reordenaciones de la pista durante el morphing (las casillas del lote son las de antes).
        var slotMap = SlotMap()
    }

    struct Track {
        var main: Voice?
        var fading: Voice?
        /// Una segunda voz que se apaga: la anterior, si llega otro fundido antes de acabar.
        var fading2: Voice?
        var morph: MorphTrack?
        var pending: Pending?
        var perform: Perform?
        var volume: Float = 0.8
        var gain: Float = 0.8
        var mute = false
        var solo = false
        /// Por los auriculares: 0 no, 1 sí (`route` va de uno a otro en 10 ms).
        var phones = false
        var route: Float = 0
    }

    // Estado del hilo de audio.
    private var playing = false
    private var frame: Int64 = 0
    private var anchorFrame: Int64 = 0
    private var anchorBeat: Double = 0
    private var bpm: Double
    private var quantum: Double = 4
    /// SEGUIR: `bpm` = `baseBpm` · `nudge`; la rejilla de lanzar, corrida `quantumOffset` tiempos.
    private var baseBpm: Double
    private var nudge = 1.0
    private var quantumOffset = 0.0
    /// Hora de la máquina (s) del primer fotograma del bloque que se está calculando.
    private var chunkHost = 0.0
    /// Dónde va el transporte, para SEGUIR (se lee desde otro hilo sin bloqueos).
    public let clock = TransportClock()
    /// Copia mono de lo que sale, para que SEGUIR no se siga a sí mismo. Apagada no cuesta nada.
    public let monitor: SampleRing
    private var tracks = [Track](repeating: Track(), count: Mixer.trackCount)
    /// Tres efectos por pista, en serie, antes del volumen. Toda su memoria se reserva aquí.
    public static let effectSlots = 3
    private let effects: [[EffectUnit]]
    private var idleBeat: Double = 0
    private var performDivision: Double = 0.25
    private var performMode = PerformMode.stutter
    private let stutterSmoothing: Float
    private var masterTarget: Float = 0.8
    private var masterGain: Float = 0.8
    private let trackL: UnsafeMutablePointer<Float>
    private let trackR: UnsafeMutablePointer<Float>
    private let smoothing: Float
    private let fadeIn: Float
    private let fadeOut: Float

    private var peaks = Peaks8()
    private var masterPeak: Float = 0
    private var meterCountdown = 0
    private let meterInterval: Int
    private var statsCountdown = 0
    private let statsInterval: Int
    private var renders = 0
    private var maxLoad = 0.0
    private var sumLoad = 0.0
    private var eventDrops = 0
    private var retireDrops = 0
    private var clipped = 0
    private var biggestBlock = 0
    private let ticksToSeconds: Double
    /// Los pads de batería (página PADS): van al master como una pista más, después de las 8.
    private var drums: DrumEngine!
    /// El disco de la superficie de SCRATCH: va encima de lo que suena en su pista.
    private(set) var scratch: ScratchEngine!

    // AURICULARES: el clip que se escucha suelto, el que se va fundiendo y dónde está el reloj al que sigue.
    private var phonesVoice: Voice?
    private var phonesFading: Voice?
    private var phonesTrack = -1
    private var phonesPlaying = false
    private var phonesL: UnsafeMutablePointer<Float>?
    private var phonesR: UnsafeMutablePointer<Float>?

    // MORPHING (`MorphBatch`).
    private var morph: MorphBatch?
    /// Sola: x = base + dir · (tiempo − start) / stepBeats. A mano: x sigue a `morphTarget`.
    private var morphStart = 0.0
    private var morphBase = 0.0
    private var morphDir = 1.0
    private var morphManual = false
    private var morphTarget = 0.0
    private var morphX = 0.0
    /// La posición en cada muestra del bloque (la misma para todas las pistas).
    private let morphXBuf: UnsafeMutablePointer<Double>
    private let morphSmoothing: Double

    public init(sampleRate: Double, bpm: Double = 120) {
        self.sampleRate = sampleRate
        self.bpm = bpm
        baseBpm = bpm
        monitor = SampleRing(seconds: 3, sampleRate: sampleRate)
        _ = HostTime.now // la escala del reloj, calculada aquí y no en el hilo de audio
        trackL = .allocate(capacity: maxBlock)
        trackR = .allocate(capacity: maxBlock)
        morphXBuf = .allocate(capacity: maxBlock)
        morphXBuf.initialize(repeating: 0, count: maxBlock)
        morphSmoothing = 1 - exp(-1.0 / (0.025 * sampleRate))
        effects = (0..<Mixer.trackCount).map { _ in (0..<Mixer.effectSlots).map { _ in EffectUnit(sampleRate: sampleRate) } }
        smoothing = 1 - expf(Float(-1.0 / (0.01 * sampleRate)))
        fadeIn = 1 / Float(max(1, Int(0.0015 * sampleRate)))
        fadeOut = 1 / Float(max(1, Int(0.006 * sampleRate)))
        stutterSmoothing = 1 - expf(Float(-1.0 / (0.003 * sampleRate)))
        meterInterval = Int(sampleRate / 30)
        statsInterval = Int(sampleRate * 2)
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        ticksToSeconds = Double(info.numer) / Double(info.denom) / 1e9
        drums = DrumEngine(mixer: self, sampleRate: sampleRate, maxBlock: maxBlock)
        scratch = ScratchEngine(mixer: self, sampleRate: sampleRate)
    }

    deinit {
        trackL.deallocate()
        trackR.deallocate()
        morphXBuf.deallocate()
    }

    // MARK: - Lado del hilo principal

    public func send(_ command: MixerCommand) {
        if !commands.push(command) {
            trace("error", "cola de órdenes llena; orden descartada", ["command": "\(command)"])
        }
    }

    /// Suelta en el hilo principal los clips que el audio ya no usa.
    public func drainRetired() {
        while retired.pop() != nil {}
    }

    // MARK: - Hilo de audio

    /// `hostTime`: hora de la máquina (ticks) en que sale la primera muestra; 0 = ahora.
    /// `phones`: ahí se SUMA lo de los auriculares, antes del volumen general. nil: sale con lo demás.
    public func render(frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       phones: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>)? = nil, hostTime: UInt64 = 0) {
        let host0 = HostTime.seconds(hostTime != 0 ? hostTime : mach_absolute_time())
        var done = 0
        while done < n {
            let chunk = min(maxBlock, n - done)
            chunkHost = host0 + Double(done) / sampleRate
            phonesL = phones.map { $0.0 + done }
            phonesR = phones.map { $0.1 + done }
            renderChunk(chunk, left + done, right + done)
            done += chunk
        }
        clock.publish(frame: frame, beat: playing ? beatAt(frame) : 0, bpm: bpm,
                      host: host0 + Double(n) / sampleRate, playing: playing)
        monitor.write(left, right, n, host: host0)
    }

    @inline(__always) private func beatAt(_ f: Int64) -> Double {
        anchorBeat + Double(f - anchorFrame) * bpm / 60 / sampleRate
    }

    @inline(__always) func emit(_ e: MixerEvent) {
        if !events.push(e) { eventDrops += 1 }
    }

    @inline(__always) func retire(_ object: AnyObject) {
        if !retired.push(object) { retireDrops += 1 }
    }

    private func quantize(_ now: Double, atLeast minQ: Double = 0) -> Double {
        let q = max(quantum, minQ)
        guard q > 0 else { return now }
        let off = quantumOffset.truncatingRemainder(dividingBy: q)
        return ((now - off) / q - 1e-9).rounded(.up) * q + off
    }

    private func startTransport() {
        // Plato B: el transporte es el del A. Se le pide que arranque (`DeckBus`) y lo lanzado
        // aquí, en cola para el tiempo 0, entra con él.
        guard leader == nil else { wantsStart = true; return }
        playing = true
        anchorFrame = frame
        anchorBeat = 0
        emit(.transportStarted(frame: frame))
    }

    private func setPending(_ t: Int, _ p: Pending?) {
        if case .launch(_, let old, _)? = tracks[t].pending { retire(old) }
        tracks[t].pending = p
    }

    private func queueLaunch(_ t: Int, slot: Int, clip: ClipBuffer, at beat: Double, now: Double) {
        setPending(t, .launch(slot: slot, clip: clip, beat: beat))
        emit(.launchQueued(track: t, slot: slot, atBeat: beat, nowBeat: now))
    }

    private func queueStop(_ t: Int, at beat: Double, now: Double) {
        guard tracks[t].main != nil || tracks[t].pending != nil || tracks[t].morph != nil else { return }
        setPending(t, .stop(beat: beat))
        emit(.stopQueued(track: t, atBeat: beat, nowBeat: now))
    }

    /// La voz principal pasa a fundirse.
    private func fadeMain(_ t: Int) {
        guard var v = tracks[t].main else { return }
        v.gainStep = -fadeOut
        pushFade(t, v)
        tracks[t].main = nil
    }

    /// Una voz más que se apaga: la que se estaba apagando sigue en la segunda (solo se corta una
    /// tercera, que ya casi no suena).
    private func pushFade(_ t: Int, _ v: Voice) {
        if let old = tracks[t].fading2 { retire(old.clip) }
        tracks[t].fading2 = tracks[t].fading
        tracks[t].fading = v
    }

    private func applyCommands() {
        while let command = commands.pop() {
            switch command {
            case .launch(let t, let slot, let clip):
                if !playing { startTransport() }
                let now = beatAt(frame)
                queueLaunch(t, slot: slot, clip: clip, at: quantize(now), now: now)

            case .launchScene(let batch):
                if !playing { startTransport() }
                let now = beatAt(frame)
                let q = batch.at.map { max(now, $0) } ?? quantize(now, atLeast: batch.minQuantum)
                for e in batch.entries {
                    if let clip = e.clip {
                        queueLaunch(e.track, slot: e.slot, clip: clip, at: q, now: now)
                    } else {
                        queueStop(e.track, at: q, now: now)
                    }
                }
                retire(batch)

            case .stopTrack(let t):
                guard playing else { break }
                let now = beatAt(frame)
                queueStop(t, at: quantize(now), now: now)

            case .stopAll:
                let beat = playing ? beatAt(frame) : 0
                endMorph(step: -1, x: morphX, at: 0, ramp: 0)
                stopVoices()
                // Plato B: para sus clips, pero el transporte sigue siendo el del A.
                guard leader == nil else { break }
                if playing { emit(.transportStopped(frame: frame, beat: beat)) }
                playing = false

            case .play:
                if !playing { startTransport() }

            case .setTempo(let newBpm):
                if playing {
                    anchorBeat = beatAt(frame)
                    anchorFrame = frame
                }
                baseBpm = newBpm
                bpm = baseBpm * nudge
                emit(.tempoChanged(bpm: newBpm, beat: playing ? anchorBeat : 0, frame: frame))

            case .setVolume(let t, let g): tracks[t].volume = g
            case .setMute(let t, let on): tracks[t].mute = on
            case .setSolo(let t, let on): tracks[t].solo = on
            case .setMaster(let g): masterTarget = g
            case .setPhones(let t, let on): tracks[t].phones = on
            case .phonesClip(let t, let slot, let clip):
                fadePhones()
                phonesVoice = nil
                guard let clip else { break }
                phonesTrack = t
                phonesPlaying = playing
                // En marcha, como si hubiera entrado al empezar este compás; parado, desde el principio.
                let start = playing ? (beatAt(frame) / 4).rounded(.down) * 4 : idleBeat
                phonesVoice = Voice(clip: clip, slot: slot, startBeat: start, startFrame: frame, gainStep: fadeIn)
            case .setQuantum(let q): quantum = q
            case .setEffect(let t, let slot, let kind): effects[t][slot].set(kind: kind)
            case .setEffectAmount(let t, let slot, let amount): effects[t][slot].set(amount: amount)

            case .replaceClip(let t, let slot, let clip):
                var adopted = false
                if var v = tracks[t].main, v.slot == slot {
                    // Fundido cruzado entre el render viejo y el nuevo, en la misma posición musical.
                    fadeMain(t)
                    v.clip = clip
                    v.gain = 0
                    v.gainStep = fadeOut
                    tracks[t].main = v
                    adopted = true
                    emit(.clipSwapped(track: t, slot: slot, beat: beatAt(frame), frame: frame))
                }
                if case .launch(let pslot, let old, let beat)? = tracks[t].pending, pslot == slot {
                    retire(old)
                    tracks[t].pending = .launch(slot: slot, clip: clip, beat: beat)
                    adopted = true
                }
                if phonesTrack == t, var v = phonesVoice, v.slot == slot {
                    // El que se escucha en los auriculares, también con su tempo y su tono nuevos.
                    fadePhones()
                    v.clip = clip
                    v.gain = 0
                    v.gainStep = fadeOut
                    phonesVoice = v
                    adopted = true
                }
                if !adopted { retire(clip) }

            case .perform(let t, let clip):
                // Desde la división en curso del clip, en el mismo sitio en que sonaría.
                let now = playing ? beatAt(frame) : idleBeat
                let anchor = tracks[t].main.map { $0.clip === clip ? $0.startBeat : 0 } ?? 0
                let mix = tracks[t].perform?.mix ?? 0
                if let old = tracks[t].perform { retire(old.clip) }
                tracks[t].perform = Perform(clip: clip, reader: makeReader(clip, mode: performMode, anchor: anchor, now: now,
                                                                           inPhase: false), mix: mix)
            case .performOff(let t):
                tracks[t].perform?.on = false
            case .setPerformDivision(let d):
                performDivision = max(1.0 / 32, min(4, d))
                relaunchPerforms()
            case .setPerformMode(let m):
                performMode = m
                relaunchPerforms()

            case .drumKit(let k): drums.setKit(k)
            case .drumPattern(let p): drums.setPattern(p)
            case .drumHit(let pad, let vel, let semis, let early):
                drums.hit(pad: pad, velocity: vel, semis: semis, beat: playing ? beatAt(frame) - early : DrumEngine.stopped)
            case .drumTones(let k): drums.setTones(k)
            case .drumTone(let i, let vel, let semis): drums.tone(i, velocity: vel, semis: semis)
            case .drumHold(let pad, let vel, let semis, let on): drums.hold(pad: pad, semis: semis, velocity: vel, on: on)
            case .drumLoop(let pad, let vel, let semis, let on):
                drums.loop(pad: pad, velocity: vel, semis: semis, on: on, beat: playing ? beatAt(frame) : DrumEngine.stopped)
            case .drumVolume(let g): drums.setVolume(g)
            case .metronome(let on): drums.setMetronome(on)
            case .drumRepeatDivision(let d): drums.setRepeatDivision(d)
            case .scratch(let c): scratch.apply(c, frame: frame)

            case .setNudge(let k):
                if playing {
                    anchorBeat = beatAt(frame)
                    anchorFrame = frame
                }
                nudge = min(1.25, max(0.8, k))
                bpm = baseBpm * nudge
            case .startAligned(let beat, let hostTime):
                guard !playing else { break }
                startTransport()
                anchorBeat = beat + (chunkHost - HostTime.seconds(hostTime)) * bpm / 60
            case .setQuantumOffset(let off):
                quantumOffset = off
            case .seek(let beat, let hostTime):
                guard leader == nil else { break }
                if !playing { startTransport() }
                anchorFrame = frame
                anchorBeat = max(0, beat + (chunkHost - HostTime.seconds(hostTime)) * bpm / 60)
            case .setStart(let t, let beat):
                tracks[t].main?.startBeat = beat

            case .remapSlots(let t, let map):
                if var v = tracks[t].main { v.slot = map[v.slot]; tracks[t].main = v }
                if var v = tracks[t].fading { v.slot = map[v.slot]; tracks[t].fading = v }
                if var v = tracks[t].fading2 { v.slot = map[v.slot]; tracks[t].fading2 = v }
                if var m = tracks[t].morph {
                    func fix(_ s: Int) -> Int { s >= 0 && s < 8 ? map[s] : s }
                    m.headA.slot = fix(m.headA.slot)
                    m.headB.slot = fix(m.headB.slot)
                    m.target.slot = fix(m.target.slot)
                    m.reported = fix(m.reported)
                    for i in 0..<8 { m.slotMap[i] = fix(m.slotMap[i]) }
                    tracks[t].morph = m
                }
                if case .launch(let slot, let clip, let beat)? = tracks[t].pending {
                    tracks[t].pending = .launch(slot: map[slot], clip: clip, beat: beat)
                }
                if phonesTrack == t, let s = phonesVoice?.slot { phonesVoice?.slot = map[s] }
                emit(.slotsRemapped(track: t))

            case .performBatch(let batch):
                // Como `.perform`, pero todas las pistas con el mismo `now`.
                let now = playing ? beatAt(frame) : idleBeat
                for e in batch.entries {
                    let t = e.track
                    guard let clip = e.clip else { tracks[t].perform?.on = false; continue }
                    let anchor = tracks[t].main.map { $0.clip === clip ? $0.startBeat : 0 } ?? 0
                    let mix = tracks[t].perform?.mix ?? 0
                    if let old = tracks[t].perform { retire(old.clip) }
                    tracks[t].perform = Perform(clip: clip, reader: makeReader(clip, mode: performMode, anchor: anchor, now: now,
                                                                               inPhase: false), mix: mix)
                }
                retire(batch)

            case .morph(let batch):
                startMorph(batch)
            case .morphPosition(let f):
                guard let batch = morph else { break }
                morphManual = true
                morphTarget = max(0, min(1, f)) * Double(batch.steps - 1)
            case .morphRelease:
                guard morph != nil, morphManual else { break }
                morphManual = false
                morphBase = morphX
                morphStart = beatAt(frame)
                // Soltado en A: vuelve a A. En cualquier otro sitio: sigue solo hacia B.
                morphDir = morphTarget <= 0.02 ? -1 : 1
            case .morphCancel:
                endMorph(step: -1, x: morphX, at: 0, ramp: Float(0.12 * sampleRate))
            }
        }
    }

    // MARK: - Morphing

    typealias Weighted = (src: MorphSrc, w: Float)

    /// Las tres fuentes de más a menos peso (sin reservar memoria).
    private static func ranked(_ m: MorphMix, audibleOnly: Bool) -> (Weighted, Weighted, Weighted) {
        func w(_ s: MorphSrc, _ x: Float) -> Float { audibleOnly && s.clip == nil ? 0 : x }
        var a: Weighted = (m.s1, w(m.s1, m.w1)), b: Weighted = (m.s2, w(m.s2, m.w2)), c: Weighted = (m.s3, w(m.s3, m.w3))
        if b.w > a.w { swap(&a, &b) }
        if c.w > a.w { swap(&a, &c) }
        if c.w > b.w { swap(&b, &c) }
        return (a, b, c)
    }

    /// Suelta (en el hilo principal) los clips que guarda una pista del morphing.
    private func retireMorph(_ m: MorphTrack) {
        if let c = m.headA.clip { retire(c) }
        if let c = m.headB.clip { retire(c) }
        if let c = m.target.clip { retire(c) }
    }

    /// Arranca un morphing. Lo que suena en cada pista del lote es su paso 0; si había otro morphing,
    /// su mezcla de ese momento (hasta dos clips) es el paso 0 y sus pistas que no están en el lote
    /// siguen hacia su destino.
    private func startMorph(_ batch: MorphBatch) {
        if !playing { startTransport() }
        let now = beatAt(frame)
        let q = quantize(now, atLeast: batch.minQuantum)
        let qFrame = frame + Int64(max(0, (q - now) * 60 / bpm * sampleRate))
        // La fase de lo que entra: la de lo que ya suena (de la misma pista o, si no, de otra).
        var anchor = q
        for t in 0..<Mixer.trackCount {
            if let v = tracks[t].main { anchor = v.startBeat; break }
            if let m = tracks[t].morph, m.headA.clip != nil { anchor = m.headA.start; break }
        }
        let old = morph
        for t in 0..<Mixer.trackCount {
            var lane = -1
            for (i, l) in batch.lanes.enumerated() where l.track == t { lane = i; break }
            if let m = tracks[t].morph, let old {
                // Lo que suena ahora mismo de ese morphing, congelado como paso 0.
                let r = Self.ranked(morphMix(m, old, x: morphX), audibleOnly: true)
                var n = MorphTrack(lane: lane)
                if r.0.w > 1e-4 { n.headA = r.0.src; n.levelA = r.0.w }
                if r.1.w > 1e-4 { n.headB = r.1.src; n.levelB = r.1.w }
                // Un tercero que aún sonaba un poco: se apaga aparte.
                if r.2.w > 1e-4, let c = r.2.src.clip { pushFade(t, fadeVoice(r.2.src, clip: c, gain: r.2.w, beat: now, ramp: 0)) }
                if lane < 0 { n.target = morphStep(m, old.steps - 1, old) }
                n.anchor = n.headA.clip != nil ? n.headA.start : anchor
                n.anchorFrame = qFrame
                n.reported = m.reported
                n.slotMap = m.slotMap
                retireMorph(m)
                tracks[t].morph = n
            } else if lane >= 0 {
                var n = MorphTrack(lane: lane)
                if let v = tracks[t].main {
                    n.headA = MorphSrc(v)
                    n.levelA = max(0, min(1, v.gain))
                    n.reported = v.slot
                    tracks[t].main = nil
                }
                n.anchor = n.headA.clip != nil ? n.headA.start : anchor
                n.anchorFrame = qFrame
                // Lo que estaba en cola en esta pista ya no va a ocurrir.
                if tracks[t].pending != nil {
                    setPending(t, nil)
                    emit(.queueCleared(track: t))
                }
                tracks[t].morph = n
            }
        }
        if let old {
            emit(.morphEnded(id: old.id, step: -1))
            retire(old)
        }
        morph = batch
        morphStart = q
        morphBase = 0
        morphDir = 1
        morphManual = false
        morphTarget = 0
        morphX = 0
    }

    /// Una voz normal que se apaga en `ramp` muestras (0: en 6 ms), desde una fuente del morphing,
    /// en la posición en que va.
    private func fadeVoice(_ s: MorphSrc, clip: ClipBuffer, gain: Float, beat: Double, ramp: Float, at off: Int = 0) -> Voice {
        var pos: Double
        if clip.isLoop {
            var local = (beat - s.start).truncatingRemainder(dividingBy: clip.beats)
            if local < 0 { local += clip.beats }
            pos = local * clip.framesPerBeat
        } else {
            pos = Double(frame + Int64(off) - s.startFrame)
        }
        pos = max(0, pos)
        return Voice(clip: clip, slot: s.slot, startBeat: s.start, startFrame: s.startFrame, pos: pos, gain: gain,
                     gainStep: ramp > 0 ? -gain / ramp : -fadeOut)
    }

    /// El clip del paso `k` (≥ 1) de una pista. El que ya sonaba al empezar sigue en su fase.
    private func morphStep(_ m: MorphTrack, _ k: Int, _ batch: MorphBatch) -> MorphSrc {
        if m.lane < 0 { return m.target }
        let lane = batch.lanes[m.lane]
        let i = max(0, min(k, lane.clips.count - 1))
        guard let clip = lane.clips[i] else { return .silent }
        let raw = lane.slots[i]
        let slot = raw >= 0 && raw < 8 ? m.slotMap[raw] : raw
        if m.headA.clip === clip { return MorphSrc(clip: clip, slot: slot, start: m.headA.start, startFrame: m.headA.startFrame) }
        if m.headB.clip === clip { return MorphSrc(clip: clip, slot: slot, start: m.headB.start, startFrame: m.headB.startFrame) }
        return MorphSrc(clip: clip, slot: slot, start: m.anchor, startFrame: m.anchorFrame)
    }

    /// Las tres fuentes de una pista en el tramo de `x` y su peso (amplitud): s1 (y s2, en el primer
    /// tramo si se partió de una mezcla) bajan con cos; s3 sube con sin. Si s3 es lo mismo que ya
    /// suena, no se suma dos veces: sube su nivel hasta 1.
    struct MorphMix {
        var seg: Int
        var s1: MorphSrc, s2: MorphSrc, s3: MorphSrc
        var w1: Float, w2: Float, w3: Float
    }

    private func morphMix(_ m: MorphTrack, _ batch: MorphBatch, x: Double) -> MorphMix {
        let seg = min(batch.steps - 2, max(0, Int(x)))
        let s1 = seg == 0 ? m.headA : morphStep(m, seg, batch)
        let s2 = seg == 0 ? m.headB : .silent
        let s3 = morphStep(m, seg + 1, batch)
        let (w1, w2, w3) = Self.morphWeights(p: Float(x - Double(seg)), l1: seg == 0 ? m.levelA : 1, l2: seg == 0 ? m.levelB : 0,
                                             same1: s3.same(s1), same2: !s3.same(s1) && s3.same(s2))
        return MorphMix(seg: seg, s1: s1, s2: s2, s3: s3, w1: w1, w2: w2, w3: w3)
    }

    @inline(__always)
    static func morphWeights(p: Float, l1: Float, l2: Float, same1: Bool, same2: Bool) -> (Float, Float, Float) {
        let a = max(0, min(1, p)) * Float.pi / 2
        let c = cosf(a), s = sinf(a)
        if same1 { return (l1 + (1 - l1) * s * s, l2 * c, 0) }
        if same2 { return (l1 * c, l2 + (1 - l2) * s * s, 0) }
        return (l1 * c, l2 * c, s)
    }

    /// Una muestra de una fuente en el tiempo `beat` (el fotograma `f`, para los one-shots).
    @inline(__always)
    private func tapSample(_ s: MorphTap, beat: Double, f: Int64, bpf: Double) -> (Float, Float) {
        guard let L = s.left, let R = s.right else { return (0, 0) }
        let len = s.frames
        let pos: Double
        let step: Double
        if s.loop {
            var local = (beat - s.start).truncatingRemainder(dividingBy: s.beats)
            if local < 0 { local += s.beats }
            pos = local * s.fpb
            step = s.fpb * bpf
        } else {
            pos = Double(f - s.startFrame)
            if pos < 0 || pos >= Double(len) { return (0, 0) }
            step = 1
        }
        // Como `renderVoice`: a velocidad 1, la muestra más cercana.
        if abs(step - 1) < 1e-9 {
            var idx = Int(pos + 0.5)
            if idx >= len { idx = s.loop ? idx - len : len - 1 }
            return (L[idx], R[idx])
        }
        let i0 = min(len - 1, Int(pos))
        let frac = Float(pos - Double(i0))
        let i1 = i0 + 1 < len ? i0 + 1 : (s.loop ? 0 : i0)
        return (L[i0] + (L[i1] - L[i0]) * frac, R[i0] + (R[i1] - R[i0]) * frac)
    }

    /// La posición en cada muestra del bloque.
    private func advanceMorph(_ n: Int, beat0: Double, bpf: Double) {
        guard let batch = morph else { return }
        let last = Double(batch.steps - 1)
        for i in 0..<n {
            if morphManual {
                morphX += (morphTarget - morphX) * morphSmoothing
            } else {
                let b = beat0 + Double(i) * bpf
                morphX = max(0, min(last, morphBase + morphDir * max(0, b - morphStart) / batch.stepBeats))
            }
            morphXBuf[i] = morphX
        }
    }

    private func renderMorph(_ t: Int, _ from: Int, _ to: Int, beat0: Double, bpf: Double) {
        guard let batch = morph, let m = tracks[t].morph, from < to else { return }
        var seg = -1
        var a = MorphTap(), b = MorphTap(), c = MorphTap()
        var l1: Float = 1, l2: Float = 0
        var same1 = false, same2 = false
        for i in from..<to {
            let x = morphXBuf[i]
            let s = min(batch.steps - 2, max(0, Int(x)))
            if s != seg {
                seg = s
                let mix = morphMix(m, batch, x: Double(s))
                a = mix.s1.tap
                b = mix.s2.tap
                c = mix.s3.tap
                l1 = s == 0 ? m.levelA : 1
                l2 = s == 0 ? m.levelB : 0
                same1 = mix.s3.same(mix.s1)
                same2 = !same1 && mix.s3.same(mix.s2)
            }
            let (w1, w2, w3) = Self.morphWeights(p: Float(x - Double(s)), l1: l1, l2: l2, same1: same1, same2: same2)
            let beat = beat0 + Double(i) * bpf
            let f = frame + Int64(i)
            var l: Float = 0, r: Float = 0
            if w1 > 0, a.left != nil { let v = tapSample(a, beat: beat, f: f, bpf: bpf); l += v.0 * w1; r += v.1 * w1 }
            if w2 > 0, b.left != nil { let v = tapSample(b, beat: beat, f: f, bpf: bpf); l += v.0 * w2; r += v.1 * w2 }
            if w3 > 0, c.left != nil { let v = tapSample(c, beat: beat, f: f, bpf: bpf); l += v.0 * w3; r += v.1 * w3 }
            trackL[i] += l
            trackR[i] += r
        }
    }

    /// La pista sale del morphing en la posición `x`: lo que más suena pasa a ser la voz principal (y
    /// sube a 1 en `ramp` muestras) y lo demás se apaga en `ramp` (o en 6 ms, con `ramp` 0). Con
    /// `keep` false, todo se apaga.
    private func collapseMorph(_ t: Int, x: Double, at off: Int, ramp: Float, keep: Bool) {
        guard let batch = morph, let m = tracks[t].morph else { return }
        let r = Self.ranked(morphMix(m, batch, x: x), audibleOnly: false)
        let beat = playing ? beatAt(frame + Int64(off)) : 0
        let dominant = keep && r.0.w > 1e-3 ? r.0.src.slot : -1
        func place(_ e: Weighted, top: Bool) {
            guard e.w > 1e-4, let clip = e.src.clip else { return }
            if top && keep {
                var v = fadeVoice(e.src, clip: clip, gain: e.w, beat: beat, ramp: ramp, at: off)
                v.gainStep = e.w >= 0.999 || ramp <= 0 ? fadeIn : (1 - e.w) / ramp
                tracks[t].main = v
            } else {
                pushFade(t, fadeVoice(e.src, clip: clip, gain: e.w, beat: beat, ramp: ramp, at: off))
            }
        }
        place(r.0, top: true)
        place(r.1, top: false)
        place(r.2, top: false)
        report(t, m.reported, dominant, at: off)
        retireMorph(m)
        tracks[t].morph = nil
    }

    /// Anuncia que en la pista suena otra casilla (para la parrilla y los paisajes).
    private func report(_ t: Int, _ old: Int, _ new: Int, at off: Int) {
        guard old != new else { return }
        let f = frame + Int64(off)
        let beat = playing ? beatAt(f) : 0
        if old >= 0 { emit(.clipStopped(track: t, slot: old, beat: beat, frame: f, reason: new >= 0 ? .replaced : .stopped)) }
        if new >= 0 { emit(.clipStarted(track: t, slot: new, beat: beat, frame: f)) }
    }

    /// Fin del morphing en la posición `x`. `step` ≥ 0: cada pista se queda con su paso `step` (el
    /// morphing ya está ahí: sin saltos). -1: cada pista se queda con lo que más suene (en `ramp`
    /// muestras) o, con `ramp` 0, todo se apaga en 6 ms (parar todo).
    private func endMorph(step: Int, x: Double, at off: Int, ramp: Float) {
        guard let batch = morph else { return }
        let beat = beatAt(frame + Int64(off))
        let slow = Float(0.12 * sampleRate)
        for t in 0..<Mixer.trackCount {
            guard let m = tracks[t].morph else { continue }
            if step < 0 {
                collapseMorph(t, x: x, at: off, ramp: ramp, keep: ramp > 0)
                continue
            }
            let s: MorphSrc
            var level: Float = 1
            if step == 0 {
                s = m.headA
                level = m.levelA
                if let c = m.headB.clip, m.levelB > 1e-4 { pushFade(t, fadeVoice(m.headB, clip: c, gain: m.levelB, beat: beat, ramp: slow, at: off)) }
            } else {
                s = morphStep(m, step, batch)
            }
            if let clip = s.clip {
                var v = fadeVoice(s, clip: clip, gain: level, beat: beat, ramp: 0, at: off)
                v.gainStep = level >= 0.999 ? fadeIn : (1 - level) / slow
                tracks[t].main = v
            }
            report(t, m.reported, s.slot, at: off)
            retireMorph(m)
            tracks[t].morph = nil
        }
        emit(.morphEnded(id: batch.id, step: step))
        retire(batch)
        morph = nil
        morphManual = false
    }

    /// Fin de bloque: quién suena en cada pista (si cambia, se anuncia), si ya ha llegado y, con los
    /// medidores, por dónde va.
    private func morphBlockEnd(_ n: Int, meters: Bool) {
        guard let batch = morph else { return }
        var any = false
        for t in 0..<Mixer.trackCount {
            guard var m = tracks[t].morph else { continue }
            any = true
            let r = Self.ranked(morphMix(m, batch, x: morphX), audibleOnly: false)
            let now = r.0.w > 1e-3 ? r.0.src.slot : -1
            if now != m.reported {
                report(t, m.reported, now, at: n)
                m.reported = now
                tracks[t].morph = m
            }
        }
        // Todas las pistas han salido (lanzadas a mano): se acabó.
        if !any {
            emit(.morphEnded(id: batch.id, step: -1))
            retire(batch)
            morph = nil
            morphManual = false
            return
        }
        if meters { emit(.morphMoved(id: batch.id, x: morphX, steps: batch.steps, manual: morphManual)) }
        let last = Double(batch.steps - 1)
        if !morphManual {
            if morphDir > 0 && morphX >= last - 1e-9 {
                endMorph(step: batch.steps - 1, x: morphX, at: n, ramp: 0)
            } else if morphDir < 0 && morphX <= 1e-9 {
                endMorph(step: 0, x: morphX, at: n, ramp: 0)
            }
        }
    }

    private func stopVoices() {
        let beat = playing ? beatAt(frame) : 0
        for t in 0..<Mixer.trackCount {
            if let slot = tracks[t].main?.slot {
                emit(.clipStopped(track: t, slot: slot, beat: beat, frame: frame, reason: .transportStopped))
            }
            fadeMain(t)
            setPending(t, nil)
        }
    }

    // MARK: - Dos platos (`Decks.swift`)

    /// Plato B: su transporte es el de este mezclador (el A), copiado al empezar cada bloque.
    /// Se pone antes de conectarlo al audio (`DeckBus`) y no cambia después.
    var leader: Mixer?
    /// Transporte del último bloque, para el plato que lo sigue (solo hilo de audio).
    struct ChunkTransport {
        var beat = 0.0, bpm = 120.0, playing = false, quantumOffset = 0.0
    }
    private(set) var lastChunk = ChunkTransport()
    /// Plato B parado al que le llega un lanzamiento o un play: el bus arranca el A.
    var wantsStart = false
    /// El bus pide arrancar en el siguiente bloque, como un `.play` (solo hilo de audio).
    var startRequested = false

    /// Mismo tiempo, tempo y rejilla que el líder en este bloque. Si el líder arranca o para, este también.
    private func followLeader(_ l: Mixer) {
        let c = l.lastChunk
        if c.playing != playing {
            if c.playing {
                playing = true
                emit(.transportStarted(frame: frame))
            } else {
                stopVoices()
                emit(.transportStopped(frame: frame, beat: beatAt(frame)))
                playing = false
            }
        }
        anchorFrame = frame
        anchorBeat = c.playing ? c.beat : 0
        bpm = c.bpm
        quantumOffset = c.quantumOffset
    }

    private func renderChunk(_ n: Int, _ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>) {
        let t0 = mach_absolute_time()
        if startRequested {
            startRequested = false
            if !playing { startTransport() }
        }
        if let l = leader { followLeader(l) }
        applyCommands()
        if let l = leader { followLeader(l) } // lo que hayan tocado las órdenes (tempo propio, SEGUIR) no cuenta
        lastChunk = ChunkTransport(beat: playing ? beatAt(frame) : 0, bpm: bpm, playing: playing, quantumOffset: quantumOffset)
        outL.update(repeating: 0, count: n)
        outR.update(repeating: 0, count: n)

        let bpf = bpm / 60 / sampleRate
        let beat0 = playing ? beatAt(frame) : 0
        let anySolo = tracks.contains { $0.solo }
        // Los efectos a tempo siguen el compás; con el transporte parado, un reloj propio.
        let fxBeat = playing ? beat0 : idleBeat
        idleBeat += Double(n) * bpf
        if morph != nil { advanceMorph(n, beat0: beat0, bpf: bpf) }
        let headL = phonesL ?? outL, headR = phonesR ?? outR

        for t in 0..<Mixer.trackCount {
            trackL.update(repeating: 0, count: n)
            trackR.update(repeating: 0, count: n)
            var cursor = 0
            while cursor < n {
                var segEnd = n
                if playing, let p = tracks[t].pending {
                    let off = Int(((p.beat - beat0) / bpf - 1e-7).rounded(.up))
                    if off < n { segEnd = max(cursor, off) }
                }
                if segEnd > cursor { renderVoices(t, cursor, segEnd, beat0: beat0, bpf: bpf) }
                if segEnd < n {
                    firePending(t, at: segEnd)
                }
                cursor = segEnd
                if segEnd >= n { break }
            }

            if tracks[t].perform != nil { renderPerform(t, n, beat: fxBeat, bpf: bpf) }
            if t == scratch.track { scratch.render(trackL, trackR, n, frame: frame, main: tracks[t].main, bpf: bpf) }
            for fx in effects[t] { fx.process(trackL, trackR, n, bpm: bpm, beat: fxBeat) }

            let audible = !tracks[t].mute && (!anySolo || tracks[t].solo)
            let target: Float = audible ? tracks[t].volume : 0
            var g = tracks[t].gain
            var pk = peaks[t]
            var route = tracks[t].route
            let toPhones: Float = tracks[t].phones ? 1 : 0
            for i in 0..<n {
                g += (target - g) * smoothing
                let l = trackL[i] * g
                let r = trackR[i] * g
                route += (toPhones - route) * smoothing
                outL[i] += l * (1 - route)
                outR[i] += r * (1 - route)
                headL[i] += l * route
                headR[i] += r * route
                pk = max(pk, abs(l), abs(r))
            }
            tracks[t].gain = g
            tracks[t].route = abs(route - toPhones) < 1e-4 ? toPhones : route
            peaks[t] = pk
        }
        renderPhonesClip(n, headL, headR, beat: fxBeat, bpf: bpf)
        drums.render(n, out: outL, outR, playing: playing, beat0: beat0, clock: fxBeat, bpf: bpf)
        if morph != nil { morphBlockEnd(n, meters: meterCountdown - n <= 0) }

        var mg = masterGain
        for i in 0..<n {
            mg += (masterTarget - mg) * smoothing
            let l = outL[i] * mg
            let r = outR[i] * mg
            let a = max(abs(l), abs(r))
            if a > masterPeak { masterPeak = a }
            // Por encima de -2 dBFS entra una curva suave que nunca pasa de 1: ocho loops
            // normalizados sumados saturan seguro, y el recorte digital suena mucho peor.
            if a > Mixer.kneeStart { clipped += 1 }
            outL[i] = Mixer.softClip(l)
            outR[i] = Mixer.softClip(r)
        }
        masterGain = mg

        frame += Int64(n)

        meterCountdown -= n
        if meterCountdown <= 0 {
            meterCountdown = meterInterval
            emit(.meters(beat: playing ? beatAt(frame) : 0, frame: frame, peaks: peaks, master: masterPeak))
            peaks = Peaks8()
            masterPeak = 0
        }

        let load = Double(mach_absolute_time() - t0) * ticksToSeconds / (Double(n) / sampleRate)
        renders += 1
        sumLoad += load
        if load > maxLoad { maxLoad = load }
        if n > biggestBlock { biggestBlock = n }
        statsCountdown -= n
        if statsCountdown <= 0 {
            statsCountdown = statsInterval
            emit(.stats(MixerStats(renders: renders, maxLoad: maxLoad, avgLoad: sumLoad / Double(max(renders, 1)),
                                   eventDrops: eventDrops, retireDrops: retireDrops, clippedSamples: clipped,
                                   maxBlock: biggestBlock)))
            renders = 0
            maxLoad = 0
            sumLoad = 0
            clipped = 0
        }
    }

    /// Lo que se escucha suelto pasa a fundirse (6 ms).
    private func fadePhones() {
        guard var v = phonesVoice else { return }
        if let old = phonesFading { retire(old.clip) }
        v.gainStep = -fadeOut
        phonesFading = v
        phonesVoice = nil
    }

    private func renderPhonesClip(_ n: Int, _ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, beat: Double, bpf: Double) {
        guard phonesVoice != nil || phonesFading != nil else { return }
        // Arrancó o paró la música: el clip se coloca en el reloj nuevo.
        if playing != phonesPlaying {
            phonesPlaying = playing
            if var v = phonesVoice, v.clip.isLoop {
                fadePhones()
                v.startBeat = playing ? 0 : beat
                v.gain = 0
                v.gainStep = fadeIn
                phonesVoice = v
            }
        }
        trackL.update(repeating: 0, count: n)
        trackR.update(repeating: 0, count: n)
        func run(_ v: inout Voice, own: Bool) -> (ended: Bool, silent: Bool) {
            let step: Double
            if v.clip.isLoop {
                if own {
                    var local = (beat - v.startBeat).truncatingRemainder(dividingBy: v.clip.beats)
                    if local < 0 { local += v.clip.beats }
                    v.pos = local * v.clip.framesPerBeat
                }
                step = v.clip.framesPerBeat * bpf
            } else {
                step = 1
            }
            let e = renderVoice(&v, step: step, 0, n)
            return (e.ended, e.silent)
        }
        if var v = phonesFading {
            let e = run(&v, own: false)
            phonesFading = v
            if e.ended || e.silent { retire(v.clip); phonesFading = nil }
        }
        if var v = phonesVoice {
            let e = run(&v, own: true)
            phonesVoice = v
            if e.ended { retire(v.clip); phonesVoice = nil; emit(.phonesEnded) }
        }
        for i in 0..<n {
            outL[i] += trackL[i]
            outR[i] += trackR[i]
        }
    }

    static let kneeStart: Float = 0.8

    @inline(__always) static func softClip(_ x: Float) -> Float {
        let a = abs(x)
        guard a > kneeStart else { return x }
        let range = 1 - kneeStart
        let y = kneeStart + range * tanhf((a - kneeStart) / range)
        return x < 0 ? -y : y
    }

    private func firePending(_ t: Int, at off: Int) {
        guard let p = tracks[t].pending else { return }
        tracks[t].pending = nil
        // Lanzar o parar a mano una pista del morphing: sale de él desde donde iba.
        if tracks[t].morph != nil { collapseMorph(t, x: morphXBuf[max(0, min(maxBlock - 1, off))], at: off, ramp: 0, keep: true) }
        let f = frame + Int64(off)
        switch p {
        case .launch(let slot, let clip, let beat):
            if let old = tracks[t].main {
                emit(.clipStopped(track: t, slot: old.slot, beat: beat, frame: f, reason: .replaced))
            }
            fadeMain(t)
            tracks[t].main = Voice(clip: clip, slot: slot, startBeat: beat, startFrame: f, gain: 0, gainStep: fadeIn)
            emit(.clipStarted(track: t, slot: slot, beat: beat, frame: f))
        case .stop(let beat):
            if let old = tracks[t].main {
                emit(.clipStopped(track: t, slot: old.slot, beat: beat, frame: f, reason: .stopped))
            }
            fadeMain(t)
        }
    }

    private func renderVoices(_ t: Int, _ from: Int, _ to: Int, beat0: Double, bpf: Double) {
        if var v = tracks[t].main {
            let step: Double
            if v.clip.isLoop {
                // Posición derivada del tiempo musical: sin deriva acumulada.
                var local = (beat0 + Double(from) * bpf - v.startBeat).truncatingRemainder(dividingBy: v.clip.beats)
                if local < 0 { local += v.clip.beats }
                v.pos = local * v.clip.framesPerBeat
                step = v.clip.framesPerBeat * bpf
            } else {
                v.pos = Double(frame + Int64(from) - v.startFrame)
                step = 1
            }
            let (ended, _, wrapAt) = renderVoice(&v, step: step, from, to)
            if let w = wrapAt, playing {
                emit(.loopWrapped(track: t, slot: v.slot, beat: beat0 + Double(w) * bpf, frame: frame + Int64(w)))
            }
            if ended {
                retire(v.clip)
                tracks[t].main = nil
                emit(.clipStopped(track: t, slot: v.slot, beat: beat0 + Double(to) * bpf, frame: frame + Int64(to),
                                  reason: .oneShotEnded))
            } else {
                tracks[t].main = v
            }
        }
        if var f = tracks[t].fading {
            let step = f.clip.isLoop ? f.clip.framesPerBeat * bpf : 1
            let (ended, silent, _) = renderVoice(&f, step: step, from, to)
            if ended || silent {
                retire(f.clip)
                tracks[t].fading = nil
            } else {
                tracks[t].fading = f
            }
        }
        if var f = tracks[t].fading2 {
            let step = f.clip.isLoop ? f.clip.framesPerBeat * bpf : 1
            let (ended, silent, _) = renderVoice(&f, step: step, from, to)
            if ended || silent {
                retire(f.clip)
                tracks[t].fading2 = nil
            } else {
                tracks[t].fading2 = f
            }
        }
        if tracks[t].morph != nil { renderMorph(t, from, to, beat0: beat0, bpf: bpf) }
    }

    /// Con pads pulsados, un cambio de modo o de tamaño se oye al momento: la lectura nueva
    /// arranca donde toca y la vieja se funde con ella en 3 ms.
    private func relaunchPerforms() {
        let now = playing ? beatAt(frame) : idleBeat
        for t in 0..<Mixer.trackCount {
            guard var pf = tracks[t].perform, pf.on else { continue }
            pf.old = pf.reader
            pf.oldGain = 1
            pf.reader = makeReader(pf.clip, mode: performMode, anchor: pf.reader.anchor, now: now, inPhase: true)
            tracks[t].perform = pf
        }
    }

    @inline(__always)
    private func clipSample(_ clip: ClipBuffer, _ frameD: Double, _ env: Float) -> (Float, Float) {
        let frames = Double(clip.frames)
        var p = frameD.truncatingRemainder(dividingBy: frames)
        if p < 0 { p += frames }
        let i0 = min(clip.frames - 1, Int(p))
        let frac = Float(p - Double(i0))
        let i1 = i0 + 1 < clip.frames ? i0 + 1 : 0
        return ((clip.left[i0] + (clip.left[i1] - clip.left[i0]) * frac) * env,
                (clip.right[i0] + (clip.right[i1] - clip.right[i0]) * frac) * env)
    }

    /// Una muestra de la lectura `r` en el tiempo `now`. Los cortes llevan fundidos de 2 ms.
    @inline(__always)
    private func readerSample(_ r: inout Reader, _ clip: ClipBuffer, now: Double, step: Double, ramp: Double) -> (Float, Float) {
        let fpb = clip.framesPerBeat
        var src: Double
        var env: Float = 1
        switch r.mode {
        case .stutter:
            let p = r.start + r.pos
            env = Float(max(0, min(1, r.pos / ramp, (r.len - r.pos) / ramp)))
            r.pos += step
            if r.pos >= r.len { r.pos -= r.len }
            return clipSample(clip, p, env)
        case .reverse:
            src = r.from - (now - r.t0)
            env = Float(min(1, (now - r.t0) * fpb / ramp))
        case .halfTime:
            src = r.from + (now - r.t0) / 2
        case .tapeStop:
            // La velocidad baja en línea recta hasta 0 en 4 trozos; luego, silencio.
            let d = 4 * r.div, e = now - r.t0
            if e >= d { return (0, 0) }
            src = r.from + e - e * e / (2 * d)
            env = Float(min(1, (d - e) / (0.1 * d)))
        case .gate:
            src = now - r.anchor
            var ph = ((now - r.anchor) / (2 * r.div)).truncatingRemainder(dividingBy: 1)
            if ph < 0 { ph += 1 }
            r.gate += ((ph < 0.5 ? 1 : 0) - r.gate) * stutterSmoothing
            env = r.gate
        case .backwards, .shuffle, .pattern1134, .sliceReverse:
            let barLen = min(4, clip.beats)
            let rel = now - r.anchor
            var local = rel.truncatingRemainder(dividingBy: clip.beats)
            if local < 0 { local += clip.beats }
            let bar = (local / barLen).rounded(.down) * barLen
            let inBar = local - bar
            let n = max(1, min(16, Int((barLen / r.div).rounded())))
            let k = min(n - 1, Int(inBar / r.div))
            let phase = inBar - Double(k) * r.div
            var m = k, ph = phase
            switch r.mode {
            case .backwards:
                m = n - 1 - k
            case .shuffle:
                let barIndex = Int((rel / barLen).rounded(.down))
                if barIndex != r.permBar {
                    r.permBar = barIndex
                    r.perm = Perm16.shuffled(n, seed: r.seed &+ UInt64(bitPattern: Int64(barIndex)) &* 0xBF58_476D_1CE4_E5B9)
                }
                m = r.perm[k]
            case .pattern1134:
                if n >= 4 {
                    let q = n / 4, g = k / q
                    m = (g == 1 ? 0 : g) * q + k % q
                }
            default:
                ph = r.div - phase
            }
            src = bar + Double(m) * r.div + ph
            env = Float(max(0, min(1, phase * fpb / ramp, (r.div - phase) * fpb / ramp)))
        }
        return clipSample(clip, src * fpb, env)
    }

    /// Lo que hace el pad mantenido entra y sale en 3 ms sobre lo que suena; lo de debajo sigue
    /// avanzando, así que al soltar la pista vuelve a tempo.
    private func renderPerform(_ t: Int, _ n: Int, beat: Double, bpf: Double) {
        guard var pf = tracks[t].perform else { return }
        let clip = pf.clip
        let step = clip.isLoop ? clip.framesPerBeat * bpf : 1
        let ramp = max(1, 0.002 * sampleRate * step)
        let target: Float = pf.on ? 1 : 0
        for i in 0..<n {
            let now = beat + Double(i) * bpf
            var (l, r) = readerSample(&pf.reader, clip, now: now, step: step, ramp: ramp)
            if var o = pf.old {
                let (ol, or) = readerSample(&o, clip, now: now, step: step, ramp: ramp)
                l = l * (1 - pf.oldGain) + ol * pf.oldGain
                r = r * (1 - pf.oldGain) + or * pf.oldGain
                pf.oldGain -= stutterSmoothing
                pf.old = pf.oldGain > 0 ? o : nil
            }
            pf.mix += (target - pf.mix) * stutterSmoothing
            trackL[i] = trackL[i] * (1 - pf.mix) + l * pf.mix
            trackR[i] = trackR[i] * (1 - pf.mix) + r * pf.mix
        }
        if !pf.on && pf.mix < 0.001 {
            retire(pf.clip)
            tracks[t].perform = nil
        } else {
            tracks[t].perform = pf
        }
    }

    /// Mezcla una voz en el buffer de la pista. Devuelve si terminó (one-shot), si ya
    /// no suena (fundido completo) y el fotograma donde el loop dio la vuelta.
    @inline(__always)
    private func renderVoice(_ v: inout Voice, step: Double, _ from: Int, _ to: Int) -> (ended: Bool, silent: Bool, wrapAt: Int?) {
        let clip = v.clip
        let len = clip.frames
        let lenD = Double(len)
        let L = clip.left, R = clip.right
        var pos = v.pos
        var g = v.gain
        let gs = v.gainStep
        var wrapAt: Int?
        // A velocidad 1 se lee la muestra más cercana: interpolar con un desfase
        // fraccionario fijo sería un filtro paso bajo gratuito.
        let exact = abs(step - 1) < 1e-9
        for i in from..<to {
            if pos >= lenD {
                if clip.isLoop {
                    pos -= lenD
                    if wrapAt == nil { wrapAt = i }
                } else {
                    v.pos = pos
                    v.gain = g
                    return (true, false, wrapAt)
                }
            }
            let l: Float, r: Float
            if exact {
                var idx = Int(pos + 0.5)
                if idx >= len { idx = clip.isLoop ? idx - len : len - 1 }
                l = L[idx]
                r = R[idx]
            } else {
                let i0 = Int(pos)
                let frac = Float(pos - Double(i0))
                let i1 = i0 + 1 < len ? i0 + 1 : (clip.isLoop ? 0 : i0)
                l = L[i0] + (L[i1] - L[i0]) * frac
                r = R[i0] + (R[i1] - R[i0]) * frac
            }
            trackL[i] += l * g
            trackR[i] += r * g
            g = min(1, max(0, g + gs))
            pos += step
        }
        v.pos = pos
        v.gain = g
        return (false, gs < 0 && g <= 0, wrapAt)
    }
}
