import Combine
import Foundation
import LoopGridRemote

/// Se enciende un pad cada vez que suena (para pintarlo). Un objeto por pad: solo se redibuja ese.
public final class PadFlash: ObservableObject {
    @Published public private(set) var count = 0
    func bump() { count &+= 1 }
}

/// Lo que se guarda de la página PADS con la sesión.
public struct DrumFile: Codable, Equatable, Sendable {
    public var kit: String?
    /// Trozos de un clip de la parrilla: [pista, escena].
    public var slice: [Int]?
    public var notes: [DrumNote]
    public var length: Double
    public var quantize: Double
    public var swing: Double
    public var volumeDb: Double
    public var repeatDivision: Double?
    /// Los trozos de `slice` en partes iguales (sin valor: por ataques).
    public var sliceEven: Bool? = nil

    public static let empty = DrumFile(kit: nil, slice: nil, notes: [], length: 4, quantize: 0.25, swing: 0, volumeDb: -3,
                                       repeatDivision: nil)

    /// Sin patrón y con lo de serie no hace falta guardarlo (el banco solo, tampoco: se recuerda aparte).
    public var isEmpty: Bool {
        notes.isEmpty && slice == nil && length == 4 && quantize == 0.25 && swing == 0 && volumeDb == -3
            && (repeatDivision ?? 0.25) == 0.25
    }
}

/// La página PADS en el hilo principal: banco cargado, patrón grabado (con deshacer),
/// cuantización, swing, REPEAT, metrónomo y lecciones. Manda al mezclador (`DrumEngine`) y
/// convierte sus avisos de golpe en notas grabadas, luces y la nota de la lección.
public final class DrumController: ObservableObject {
    @Published public private(set) var kitNames: [String] = DrumKits.names()
    /// Banco pedido (y, cuando `loading` es false, el que suena).
    @Published public private(set) var kitName: String
    @Published public private(set) var padNames = [String](repeating: "", count: DrumCatalog.padCount)
    @Published public private(set) var padPitches = [Double?](repeating: nil, count: DrumCatalog.padCount)
    @Published public private(set) var loading = false
    @Published public private(set) var notes: [DrumNote] = []
    @Published public private(set) var length: Double = 4
    @Published public private(set) var quantize: Double = 0.25
    @Published public private(set) var swing: Double = 0
    @Published public private(set) var recording = false
    @Published public private(set) var metronome = false
    @Published public private(set) var volumeDb: Double = -3
    @Published public private(set) var repeatDivision: Double = 0.25
    /// LOOP: mantener un pad lo repite entero. Se enciende solo al trocear un clip y se apaga con un banco de batería.
    @Published public private(set) var holdLoop = false
    @Published public private(set) var lesson: Int?
    @Published public private(set) var lessonListen = false
    @Published public private(set) var stats = RemoteDrums.LessonStats()
    /// Clip de la parrilla troceado en los pads (si el banco son trozos).
    @Published public private(set) var sliceSource: SlotID?
    /// Clip armado en la parrilla: con `sliceArmed()` (botón TROCEAR, ⌘T) sus trozos pasan a los pads.
    @Published public private(set) var armed: SlotID?
    /// Dónde empieza cada trozo (en tiempos del clip; -1 = pad vacío), largo del clip en tiempos,
    /// si van en partes iguales y la forma de onda de cada uno.
    @Published public private(set) var sliceStarts: [Double] = []
    @Published public private(set) var sliceLength: Double = 0
    @Published public private(set) var sliceEven = false
    @Published public private(set) var padWaves: [[UInt8]] = []
    // Lección: tempo que empieza lento y sube solo, vueltas, golpes juzgados y progreso.
    @Published public private(set) var lessonTempo = LessonTempo.session
    @Published public private(set) var lessonRamp = true
    @Published public private(set) var lessonBpm: Double = 0
    @Published public private(set) var lessonTarget: Double = 0
    @Published public private(set) var passes = 0
    @Published public private(set) var lastPassScore: Int?
    @Published public private(set) var marks: [LessonMark] = []
    @Published public private(set) var progress: [LessonDay] = []
    /// Los sonidos del teclado ya se pidieron.
    var tonesAsked = false
    public let flashes = (0..<DrumCatalog.padCount).map { _ in PadFlash() }

    /// A qué tempo quiere llegar la lección: el de la sesión o el suyo.
    public enum LessonTempo: Int { case session = 0, lesson = 1 }
    /// La lección empieza a esta parte del tempo objetivo.
    public static let rampFloor = 0.65
    /// Nota de una vuelta para subir el tempo (y por debajo de la que, dos veces, baja).
    public static let rampUpScore = 90
    public static let rampDownScore = 60

    unowned let session: SessionController
    private var mixer: Mixer { session.mixer }
    private var kitLoaded = false
    private var kitGeneration = 0
    /// Desde cuándo puede sonar cada nota (paralelo a `notes`): lo recién grabado ya sonó al tocarlo.
    private var armedFrom: [Double] = []
    private var undoStack: [[DrumNote]] = []
    private var lastPass = Int.min
    private var pendingSlice: SlotID?
    private var pendingSliceEven = false
    /// El clip del que salieron los trozos: si la parrilla lo cambia (otro tempo), se recortan.
    private var slicedClipID: Int?
    private var slicedGeneration = 0
    /// Veces que se han recortado los trozos (para las pruebas).
    private(set) var recutCount = 0
    private var remoteFlash = 0
    private var subscription: AnyCancellable?
    private static let kitKey = "drumKit"
    private static let tempoKey = "drumLessonTempo"
    private static let rampKey = "drumLessonRamp"
    private static let progressKey = "drumLessonProgress"

    // Lección
    private var lessonNotes: [(beat: Double, pad: Int, accent: Bool, vel: Double)] = []
    private var lessonStart = 4.0
    private var checkedUntil = 4.0
    private var matched = Set<Int>()
    private var meanSum = 0.0
    /// Tempo de la sesión antes de la lección (se devuelve al acabar).
    private var bpmBefore: Double?
    /// Por vuelta (desde `lessonStart`): aciertos, sin tocar y de más.
    private var passCounts: [Int: (hits: Int, missed: Int, extra: Int)] = [:]
    private var nextPass = 0
    private var goodPasses = 0
    private var badPasses = 0
    /// En pruebas no se guarda el progreso (ni se lee el de verdad).
    private var persistProgress: Bool { !session.synchronous }

    init(session: SessionController) {
        self.session = session
        let saved = UserDefaults.standard.string(forKey: Self.kitKey)
        let names = DrumKits.names()
        kitName = saved.flatMap { names.contains($0) ? $0 : nil }
            ?? (names.contains("808 Core Kit") ? "808 Core Kit" : DrumKits.synthName)
        if !session.synchronous {
            let d = UserDefaults.standard
            lessonTempo = LessonTempo(rawValue: d.integer(forKey: Self.tempoKey)) ?? .session
            if d.object(forKey: Self.rampKey) != nil { lessonRamp = d.bool(forKey: Self.rampKey) }
            if let data = d.data(forKey: Self.progressKey), let p = try? JSONDecoder().decode([LessonDay].self, from: data) {
                progress = p
            }
        }
        // Lo que cambia aquí también es un cambio de la sesión (el iPad y el guardado lo ven así).
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
        mixer.send(.drumVolume(dbToGain(volumeDb)))
    }

    public var canUndo: Bool { !undoStack.isEmpty }

    // MARK: - Bancos

    /// Carga el banco de serie si aún no hay ninguno (la primera vez que se abren los pads o se toca).
    public func ensureKit() {
        guard !kitLoaded, !loading else { return }
        if let id = pendingSlice ?? sliceSource { slice(id, even: pendingSliceEven) } else { selectKit(kitName) }
    }

    public func refreshKits() {
        let names = DrumKits.names()
        if names != kitNames { kitNames = names }
    }

    public func selectKit(_ name: String) {
        refreshKits()
        if name == kitName, kitLoaded || loading, sliceSource == nil { return }
        guard kitNames.contains(name) else {
            trace("warn", "banco de pads que no existe", ["kit": name])
            return
        }
        kitGeneration += 1
        let gen = kitGeneration
        if lesson == DrumCatalog.sliceLessonID { stopLesson() }
        kitName = name
        if sliceSource != nil { holdLoop = false }
        sliceSource = nil
        pendingSlice = nil
        clearSliceInfo()
        loading = true
        if !session.synchronous { UserDefaults.standard.set(name, forKey: Self.kitKey) } // las pruebas no tocan el de serie
        let sr = mixer.sampleRate
        let work = { () -> DrumKitBuffer? in
            do {
                let (kit, ms) = try measureMs { try DrumKits.load(name, sampleRate: sr) }
                trace("drums", "banco cargado", ["kit": name, "ms": ms, "pads": kit.pads.compactMap { $0 }.count])
                return kit
            } catch {
                trace("error", "banco de pads ilegible", ["kit": name, "error": "\(error)"])
                return nil
            }
        }
        let apply = { [self] (kit: DrumKitBuffer?) in
            guard gen == kitGeneration else { return }
            loading = false
            guard let kit else { return }
            install(kit)
        }
        if session.synchronous {
            apply(work())
        } else {
            DispatchQueue.global(qos: .userInitiated).async { let k = work(); DispatchQueue.main.async { apply(k) } }
        }
    }

    /// Trocea un clip de la parrilla en los pads, en orden: por sus ataques (hasta 16) o, con
    /// `even`, en 16 partes iguales. Sin ataques claros también salen partes iguales.
    public func slice(_ id: SlotID, even: Bool = false) {
        guard let clip = session.clipBuffer(id), session.slot(id).status == .ready else {
            // Al abrir una sesión, el clip aún se está cargando: se trocea cuando esté.
            pendingSlice = id
            pendingSliceEven = even
            return
        }
        if lesson == DrumCatalog.sliceLessonID { stopLesson() }
        kitGeneration += 1
        let gen = kitGeneration
        pendingSlice = nil
        let name = SlotInfo.displayName(session.slot(id).name)
        let sr = mixer.sampleRate
        let beats = clip.lengthBeats(bpm: session.bpm, sampleRate: sr)
        kitName = DrumKits.slicePrefix + name
        if sliceSource != id { holdLoop = true }
        sliceSource = id
        loading = true
        let work = { () -> (kit: DrumKitBuffer, waves: [[UInt8]], cuts: [Int], even: Bool, ms: Double) in
            let (r, ms) = measureMs { () -> Slicer.Result in
                let bf = Double(clip.frames) / beats
                return even ? Slicer.even(frames: clip.frames, beatFrames: bf)
                    : Slicer.attacks(clip.mono, sampleRate: sr, beatFrames: bf)
            }
            let made = DrumKits.sliceKit(of: clip, cuts: r.cuts, name: name, sampleRate: sr)
            return (made.kit, made.waves, r.cuts, r.even, ms)
        }
        let apply = { [self] (w: (kit: DrumKitBuffer, waves: [[UInt8]], cuts: [Int], even: Bool, ms: Double)) in
            guard gen == kitGeneration else { return }
            loading = false
            slicedClipID = clip.id
            slicedGeneration = session.slot(id).generation
            sliceLength = beats
            sliceEven = w.even
            let per = Double(clip.frames) / beats
            sliceStarts = (0..<DrumCatalog.padCount).map { $0 < w.cuts.count ? Double(w.cuts[$0]) / per : -1 }
            padWaves = w.waves
            install(w.kit)
            trace("drums", "clip troceado en los pads", ["slot": "\(id.track),\(id.scene)", "name": name, "trozos": w.cuts.count,
                                                         "iguales": w.even, "ms": w.ms])
            session.onChange?()
        }
        if session.synchronous {
            apply(work())
        } else {
            DispatchQueue.global(qos: .userInitiated).async { let w = work(); DispatchQueue.main.async { apply(w) } }
        }
    }

    /// Arma (o desarma) un clip de la parrilla para trocearlo luego con `sliceArmed()`.
    public func arm(_ id: SlotID, _ on: Bool = true) {
        let ok = (0..<SessionController.tracks).contains(id.track) && (0..<SessionController.scenes).contains(id.scene)
        let new: SlotID? = on && ok && session.slot(id).status == .ready ? id : (armed == id ? nil : armed)
        guard new != armed else { return }
        armed = new
        trace("ui", "pads: clip armado", ["slot": new.map { "\($0.track),\($0.scene)" } ?? "ninguno"])
    }

    public func toggleArm(_ id: SlotID) { arm(id, armed != id) }

    /// La tecla de activación: los trozos del clip armado pasan a los pads (y se desarma).
    @discardableResult
    public func sliceArmed() -> Bool {
        guard let id = armed else { return false }
        armed = nil
        slice(id)
        return true
    }

    private func clearSliceInfo() {
        slicedClipID = nil
        sliceStarts = []
        sliceLength = 0
        sliceEven = false
        padWaves = []
    }

    /// El clip troceado cambió en la parrilla (otro tempo u otra tonalidad): se vuelve a cortar
    /// en los mismos tiempos, sin volver a buscar ataques. Así la lección sigue valiendo.
    private func recutIfClipChanged() {
        guard let id = sliceSource, !loading, let old = slicedClipID, let clip = session.clipBuffer(id), clip.id != old,
              session.slot(id).status == .ready, !sliceStarts.isEmpty else { return }
        // Otro sample en la casilla: sus ataques son otros, se vuelve a trocear entero.
        if session.slot(id).generation != slicedGeneration {
            slice(id, even: sliceEven)
            return
        }
        let sr = mixer.sampleRate
        let starts = sliceStarts.filter { $0 >= 0 }
        let beats = clip.isLoop && clip.beats > 0 ? clip.beats : sliceLength
        let (made, ms) = measureMs { () -> (kit: DrumKitBuffer, waves: [[UInt8]]) in
            let cuts = Slicer.frames(atBeats: starts, frames: clip.frames, beats: beats)
            return DrumKits.sliceKit(of: clip, cuts: cuts, name: SlotInfo.displayName(session.slot(id).name), sampleRate: sr)
        }
        slicedClipID = clip.id
        recutCount += 1
        padWaves = made.waves
        mixer.send(.drumKit(made.kit))
        trace("drums", "trozos recortados al nuevo clip", ["slot": "\(id.track),\(id.scene)", "bpm": session.bpm, "ms": ms])
    }

    private func install(_ kit: DrumKitBuffer) {
        mixer.send(.drumKit(kit))
        kitLoaded = true
        padNames = kit.names
        padPitches = kit.pitches
        rebuildLessonNotes()
        sendPattern()
    }

    // MARK: - Tocar

    /// Un golpe del dedo. `latencyMs`: lo que tardó en llegar (por la red): se graba adelantado eso.
    public func hit(pad: Int, velocity: Double = 0.85, semis: Int = 0, latencyMs: Double = 0) {
        guard (0..<DrumCatalog.padCount).contains(pad) else { return }
        ensureKit()
        let early = max(0, min(0.25, latencyMs / 1000 * session.bpm / 60))
        mixer.send(.drumHit(pad: pad, velocity: Float(max(0, min(1, velocity))), semis: max(-48, min(48, semis)), early: early))
    }

    /// Pad mantenido con REPEAT: repite a `repeatDivision` hasta soltar.
    public func hold(pad: Int, semis: Int = 0, on: Bool, velocity: Double = 0.85) {
        guard (0..<DrumCatalog.padCount).contains(pad) else { return }
        ensureKit()
        mixer.send(.drumHold(pad: pad, velocity: Float(velocity), semis: semis, on: on))
    }

    /// Pad mantenido con LOOP: suena entero una y otra vez hasta soltar.
    public func loop(pad: Int, semis: Int = 0, on: Bool, velocity: Double = 0.85) {
        guard (0..<DrumCatalog.padCount).contains(pad) else { return }
        ensureKit()
        mixer.send(.drumLoop(pad: pad, velocity: Float(velocity), semis: max(-48, min(48, semis)), on: on))
    }

    public func setHoldLoop(_ on: Bool) { if on != holdLoop { holdLoop = on } }

    // MARK: - Grabar y editar

    public func setRecording(_ on: Bool) {
        guard on != recording else { return }
        recording = on
        lastPass = Int.min
        trace("ui", "pads: grabar", ["on": on])
        if on, !session.transportPlaying {
            // Grabar sin nada sonando no tiene referencia: arranca con metrónomo.
            setMetronome(true)
            session.play()
        }
    }

    public func setMetronome(_ on: Bool) {
        guard on != metronome else { return }
        metronome = on
        mixer.send(.metronome(on))
    }

    public func setQuantize(_ q: Double) {
        let v = max(0, min(1, q))
        guard v != quantize else { return }
        quantize = v
        sendPattern() // el swing depende de la rejilla
        session.onChange?()
    }

    public func setSwing(_ s: Double) {
        let v = (max(0, min(1, s)) * 100).rounded() / 100
        guard v != swing else { return }
        swing = v
        sendPattern()
        session.onChange?()
    }

    public func setLength(_ beats: Double) {
        let v = [4.0, 8, 16].min { abs($0 - beats) < abs($1 - beats) } ?? 4
        guard v != length else { return }
        length = v
        lastPass = Int.min
        sendPattern()
        session.onChange?()
    }

    public func setVolume(db: Double) {
        let v = min(6, max(-60, db))
        guard v != volumeDb else { return }
        volumeDb = v
        mixer.send(.drumVolume(dbToGain(v)))
        session.onChange?()
    }

    public func setRepeatDivision(_ d: Double) {
        let v = max(1.0 / 32, min(1, d))
        guard v != repeatDivision else { return }
        repeatDivision = v
        mixer.send(.drumRepeatDivision(v))
    }

    private func pushUndo() {
        undoStack.append(notes)
        if undoStack.count > 50 { undoStack.removeFirst() }
    }

    private func setNotes(_ n: [DrumNote], armed: [Double]? = nil) {
        notes = n
        armedFrom = armed ?? Array(repeating: 0, count: n.count)
        sendPattern()
        session.onChange?()
    }

    public func undo() {
        guard let last = undoStack.popLast() else { return }
        lastPass = Int.min
        setNotes(last)
        trace("ui", "pads: deshacer", ["notes": notes.count])
    }

    public func clear() {
        guard !notes.isEmpty else { return }
        pushUndo()
        setNotes([])
        trace("ui", "pads: borrar patrón")
    }

    public func erase(pad: Int) {
        guard notes.contains(where: { $0.pad == pad }) else { return }
        pushUndo()
        let keep = notes.indices.filter { notes[$0].pad != pad }
        setNotes(keep.map { notes[$0] }, armed: keep.map { armedFrom[$0] })
    }

    /// Lleva todo lo grabado a la rejilla de cuantización actual.
    public func requantize() {
        guard quantize > 0, !notes.isEmpty else { return }
        pushUndo()
        setNotes(notes.map { n in
            var n = n
            n.pos = quantized(n.pos).pos
            return n
        })
    }

    /// Dobla el patrón copiando lo que hay (para variar el segundo compás).
    public func duplicate() {
        guard length < 16 else { return }
        pushUndo()
        let copy = notes.filter { $0.pos < length }.map { n -> DrumNote in var n = n; n.pos += length; return n }
        length *= 2
        setNotes(notes + copy, armed: armedFrom + Array(repeating: 0, count: copy.count))
    }

    /// Paso de semicorchea `step` del pad: si tiene nota, se quita; si no, se pone.
    public func toggleStep(_ step: Int, pad: Int) {
        guard (0..<DrumCatalog.padCount).contains(pad), step >= 0, Double(step) * 0.25 < length else { return }
        pushUndo()
        let center = Double(step) * 0.25
        let inStep = notes.indices.filter { notes[$0].pad == pad && abs(notes[$0].pos - center) < 0.125 - 1e-9 }
        if inStep.isEmpty {
            setNotes(notes + [DrumNote(pos: center, pad: pad, vel: 0.85)], armed: armedFrom + [0])
        } else {
            let keep = notes.indices.filter { !inStep.contains($0) }
            setNotes(keep.map { notes[$0] }, armed: keep.map { armedFrom[$0] })
        }
    }

    /// Posición en la rejilla y cuánto queda hasta ella (positivo: el sitio aún no ha pasado).
    private func quantized(_ pos: Double) -> (pos: Double, delta: Double) {
        guard quantize > 0 else { return (pos, 0) }
        var q = (pos / quantize).rounded() * quantize
        let delta = q - pos
        if q >= length - 1e-9 { q -= length }
        return (max(0, q), delta)
    }

    private func record(pad: Int, velocity: Double, semis: Int, beat: Double) {
        // Un golpe un pelo antes del primer tiempo (al arrancar, o por la red) es de la vuelta 0.
        let pass = max(0, Int((beat / length).rounded(.down)))
        // Cada vuelta del patrón es un paso de deshacer.
        if pass != lastPass {
            pushUndo()
            lastPass = pass
        }
        var pos = beat - Double(pass) * length
        if pos < 0 && quantize == 0 { pos += length }
        let (q0, delta) = quantized(pos)
        let q = q0 < 0 ? q0 + length : q0
        // Si el sitio cuantizado aún no ha llegado en esta vuelta, que no suene otra vez ahora.
        let armed = delta > 1e-9 ? beat + delta + 1e-6 : 0
        var n = notes, a = armedFrom
        // El mismo pad en el mismo sitio: se queda el último golpe (no dos voces juntas).
        if let i = n.firstIndex(where: { $0.pad == pad && $0.semis == semis && abs($0.pos - q) < 1e-6 }) {
            n[i].vel = velocity
            a[i] = max(a[i], armed)
        } else {
            n.append(DrumNote(pos: q, pad: pad, vel: velocity, semis: semis))
            a.append(armed)
        }
        setNotes(n, armed: a)
    }

    /// Manda al mezclador lo que tiene que sonar en bucle: la demostración de la lección o el
    /// patrón grabado, con el swing aplicado.
    private func sendPattern() {
        if lessonListen, let l = currentLesson {
            // La vuelta de la lección empieza en `lessonStart`: la demostración, en fase con ella.
            let len = l.beats
            var phase = lessonStart.truncatingRemainder(dividingBy: len)
            if phase < 0 { phase += len }
            let ns = lessonNotes.map { n -> DrumPatternBuffer.Note in
                let pos = (n.beat + phase).truncatingRemainder(dividingBy: len)
                return DrumPatternBuffer.Note(pos: pos, pad: n.pad, vel: Float(n.vel), semis: 0, armedFrom: 0)
            }
            mixer.send(.drumPattern(DrumPatternBuffer(length: len, notes: ns)))
            return
        }
        let grid = quantize >= 0.5 ? 0.5 : 0.25
        let ns = notes.indices.compactMap { i -> DrumPatternBuffer.Note? in
            let n = notes[i]
            guard n.pos < length else { return nil }
            var pos = n.pos
            let k = pos / grid
            if swing > 0, abs(k - k.rounded()) < 1e-6, Int(k.rounded()) % 2 == 1 { pos += swing * grid / 3 }
            return .init(pos: pos, pad: n.pad, vel: Float(n.vel), semis: n.semis, armedFrom: armedFrom[i])
        }
        mixer.send(.drumPattern(ns.isEmpty ? nil : DrumPatternBuffer(length: length, notes: ns)))
    }

    /// Por semicorchea, los pads con nota (máscara de 16 bits).
    public var stepMasks: [Int] {
        var m = [Int](repeating: 0, count: Int(length * 4))
        for n in notes where n.pos < length {
            let s = Int((n.pos * 4).rounded()) % m.count
            m[s] |= 1 << n.pad
        }
        return m
    }

    // MARK: - Lecciones

    /// La lección en marcha (también la de reconstruir el clip troceado).
    public var currentLesson: DrumCatalog.Lesson? { lessonFor(lesson) }

    private func lessonFor(_ id: Int?) -> DrumCatalog.Lesson? {
        if id == DrumCatalog.sliceLessonID {
            guard sliceSource != nil, !sliceStarts.isEmpty else { return nil }
            let name = kitName.hasPrefix(DrumKits.slicePrefix) ? String(kitName.dropFirst(DrumKits.slicePrefix.count)) : kitName
            return DrumCatalog.sliceLesson(starts: sliceStarts, length: sliceLength, name: name, bpm: bpmBefore ?? session.bpm)
        }
        return DrumCatalog.lesson(id)
    }

    /// Tempo del que parte la lección (65 % del objetivo).
    public var lessonFloor: Double { max(40, (lessonTarget * Self.rampFloor).rounded()) }

    /// Tempo de la sesión mientras una lección pone el suyo (es el que se guarda con la sesión).
    public var sessionBpm: Double? { lesson != nil ? bpmBefore : nil }

    public func startLesson(_ id: Int) {
        if lesson == nil { bpmBefore = session.bpm }
        guard let l = lessonFor(id) else { stopLesson(); return }
        lesson = id
        lessonListen = false
        stats = .init()
        meanSum = 0
        matched = []
        passes = 0
        lastPassScore = nil
        ensureKit()
        rebuildLessonNotes()
        // Los trozos van al tempo del clip (el de la sesión); las demás, al elegido.
        let sessionBpm = bpmBefore ?? session.bpm
        lessonTarget = id == DrumCatalog.sliceLessonID || lessonTempo == .session ? sessionBpm : l.bpm
        lessonBpm = lessonRamp ? lessonFloor : lessonTarget
        session.setBpm(lessonBpm)
        lessonBpm = session.bpm
        setMetronome(true)
        if session.transportPlaying {
            // Desde el compás siguiente al que viene: uno para escuchar.
            lessonStart = (session.live.beat / 4).rounded(.up) * 4 + 4
        } else {
            lessonStart = 4
            session.play()
        }
        resetPasses()
        sendPattern()
        trace("ui", "pads: lección", ["lesson": l.title, "bpm": lessonBpm, "objetivo": lessonTarget])
    }

    public func stopLesson() {
        guard lesson != nil else { return }
        lesson = nil
        lessonListen = false
        // El tempo vuelve al de antes si nadie lo ha tocado a mano durante la lección.
        if let b = bpmBefore, abs(session.bpm - lessonBpm) < 0.01 { session.setBpm(b) }
        bpmBefore = nil
        sendPattern()
    }

    public func setLessonListen(_ on: Bool) {
        guard lesson != nil, on != lessonListen else { return }
        lessonListen = on
        if !on {
            // Al volver a tocar, se cuenta desde el compás siguiente.
            lessonStart = (session.live.beat / 4).rounded(.up) * 4
            resetPasses()
        }
        sendPattern()
    }

    /// El tempo objetivo: el de la sesión o el de la lección. Se aplica al empezar una lección.
    public func setLessonTempo(_ t: LessonTempo) {
        guard t != lessonTempo else { return }
        lessonTempo = t
        if persistProgress { UserDefaults.standard.set(t.rawValue, forKey: Self.tempoKey) }
        if let id = lesson { startLesson(id) }
    }

    /// Que el tempo empiece lento y suba solo (o que vaya directo al objetivo).
    public func setLessonRamp(_ on: Bool) {
        guard on != lessonRamp else { return }
        lessonRamp = on
        if persistProgress { UserDefaults.standard.set(on, forKey: Self.rampKey) }
        if let id = lesson { startLesson(id) }
    }

    private func resetPasses() {
        checkedUntil = lessonStart
        matched = []
        passCounts = [:]
        nextPass = 0
        goodPasses = 0
        badPasses = 0
        marks = []
    }

    private func rebuildLessonNotes() {
        guard let l = currentLesson else { lessonNotes = []; return }
        lessonNotes = l.notes.map { ($0.beat, $0.pad(names: padNames), $0.accent, $0.velocity) }
    }

    public var lessonSteps: [Int]? { currentLesson?.stepMasks(names: padNames) }

    private var msPerBeat: Double { 60000 / session.bpm }

    private func addMark(_ m: LessonMark) {
        var all = marks
        all.append(m)
        if all.count > 96 { all.removeFirst(all.count - 96) }
        marks = all
    }

    /// Vuelta (desde `lessonStart`) a la que pertenece un tiempo.
    private func passIndex(_ beat: Double, len: Double) -> Int { max(0, Int(((beat - lessonStart) / len).rounded(.down))) }

    private func evaluate(pad: Int, beat: Double) {
        guard let l = currentLesson, !lessonListen, beat >= lessonStart - 0.25 else { return }
        let len = l.beats
        var best: (pass: Int, i: Int, err: Double)?
        for (i, n) in lessonNotes.enumerated() where n.pad == pad {
            let p = ((beat - lessonStart - n.beat) / len).rounded()
            guard p >= 0 else { continue }
            let err = beat - (lessonStart + p * len + n.beat)
            if best == nil || abs(err) < abs(best!.err) { best = (Int(p), i, err) }
        }
        var s = stats
        if let b = best, abs(b.err * msPerBeat) <= 120, !matched.contains(b.pass * 256 + b.i) {
            matched.insert(b.pass * 256 + b.i)
            let ms = b.err * msPerBeat
            s.hits += 1
            let kind: LessonMark.Kind
            if abs(ms) <= 20 { s.perfect += 1; kind = .perfect } else if ms < 0 { s.early += 1; kind = .early } else { s.late += 1; kind = .late }
            meanSum += ms
            s.meanMs = (meanSum / Double(s.hits) * 10).rounded() / 10
            s.streak += 1
            s.best = max(s.best, s.streak)
            passCounts[b.pass, default: (0, 0, 0)].hits += 1
            addMark(LessonMark(beat: beat - b.err, pad: pad, kind: kind, ms: Int(ms.rounded())))
        } else {
            s.extra += 1
            s.streak = 0
            passCounts[passIndex(beat, len: len), default: (0, 0, 0)].extra += 1
            addMark(LessonMark(beat: beat, pad: pad, kind: .extra))
        }
        stats = s
    }

    /// Notas de la lección que ya pasaron sin golpe, vueltas acabadas (nota y tempo) y trozos
    /// que hay que recortar. Se llama en cada vuelta de `pump`.
    func tick(now: Double, playing: Bool) {
        if let id = pendingSlice, session.clipBuffer(id) != nil, session.slot(id).status == .ready { slice(id, even: pendingSliceEven) }
        recutIfClipChanged()
        guard lesson != nil else { return }
        // Un cambio de tempo a mano durante la lección manda: la subida sigue desde ahí.
        if abs(session.bpm - lessonBpm) > 0.01 { lessonBpm = session.bpm }
        guard let l = currentLesson, playing, !lessonNotes.isEmpty else { return }
        let until = now - 120 / msPerBeat
        guard until > checkedUntil else { return }
        if lessonListen {
            checkedUntil = until
            return
        }
        let len = l.beats
        let from = max(checkedUntil, lessonStart)
        var s = stats
        var missed = 0
        if until > from {
            for p in passIndex(from, len: len)...passIndex(until, len: len) {
                for (i, n) in lessonNotes.enumerated() {
                    let at = lessonStart + Double(p) * len + n.beat
                    if at >= from, at < until, !matched.contains(p * 256 + i) {
                        missed += 1
                        passCounts[p, default: (0, 0, 0)].missed += 1
                        addMark(LessonMark(beat: at, pad: n.pad, kind: .missed))
                    }
                }
            }
        }
        checkedUntil = until
        let oldest = passIndex(until, len: len) - 1
        matched = matched.filter { $0 / 256 >= oldest }
        if missed > 0 {
            s.missed += missed
            s.streak = 0
            stats = s
        }
        // Vueltas acabadas: todo su tiempo ya está juzgado.
        while until >= lessonStart + Double(nextPass + 1) * len {
            finishPass(nextPass, lesson: l)
            nextPass += 1
        }
    }

    /// Nota de una vuelta: sube el tempo si va bien (dos compases seguidos al 90 % o más) y lo
    /// baja si va mal dos veces (por debajo del 60 %), sin salirse de suelo y objetivo.
    private func finishPass(_ p: Int, lesson l: DrumCatalog.Lesson) {
        let c = passCounts.removeValue(forKey: p) ?? (0, 0, 0)
        let total = c.hits + c.missed + c.extra
        guard total > 0 else { return }
        let score = Int((Double(c.hits) / Double(total) * 100).rounded())
        passes += 1
        lastPassScore = score
        recordProgress(lesson: l.id, passScore: score)
        guard lessonRamp else { return }
        let step = max(2, (lessonTarget * 0.05).rounded())
        if score >= Self.rampUpScore {
            badPasses = 0
            goodPasses += 1
            // Vueltas de un compás: hacen falta dos buenas seguidas.
            if goodPasses * l.bars >= 2, lessonBpm < lessonTarget - 0.01 {
                goodPasses = 0
                changeLessonBpm(min(lessonTarget, lessonBpm + step))
            }
        } else {
            goodPasses = 0
            if score < Self.rampDownScore {
                badPasses += 1
                if badPasses >= 2, lessonBpm > lessonFloor + 0.01 {
                    badPasses = 0
                    changeLessonBpm(max(lessonFloor, lessonBpm - step))
                }
            } else {
                badPasses = 0
            }
        }
    }

    private func changeLessonBpm(_ v: Double) {
        session.setBpm(v)
        lessonBpm = session.bpm
        trace("drums", "lección: tempo", ["bpm": lessonBpm, "objetivo": lessonTarget])
    }

    // MARK: - Progreso por días

    static func dayString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Hoy: mejor nota del intento (con dos vueltas o más), tempo más alto con una vuelta al
    /// 90 % y vueltas tocadas. Se guarda en las preferencias (no en la sesión).
    private func recordProgress(lesson id: Int, passScore: Int) {
        let day = Self.dayString()
        var all = progress
        var entry = all.first { $0.lesson == id && $0.day == day } ?? LessonDay(lesson: id, day: day, score: 0, bpm: 0, passes: 0)
        entry.passes += 1
        if passes >= 2 { entry.score = max(entry.score, stats.score) }
        if passScore >= Self.rampUpScore { entry.bpm = max(entry.bpm, lessonBpm) }
        if let i = all.firstIndex(where: { $0.lesson == id && $0.day == day }) { all[i] = entry } else { all.append(entry) }
        if all.count > 3000 { all.removeFirst(all.count - 3000) }
        progress = all
        if persistProgress, let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: Self.progressKey)
        }
    }

    /// Lo que viaja al iPad: los últimos 21 días con práctica.
    public var recentProgress: [LessonDay] {
        let days = Array(Set(progress.map(\.day))).sorted().suffix(21)
        return progress.filter { days.contains($0.day) }
    }

    // MARK: - Eventos del mezclador

    func handle(_ e: MixerEvent) {
        switch e {
        case .drumHit(let pad, let vel, let semis, let beat, let live):
            guard flashes.indices.contains(pad) else { return }
            flashes[pad].bump()
            remoteFlash |= 1 << pad
            guard live, beat > DrumEngine.stopped else { return }
            if recording { record(pad: pad, velocity: Double(vel), semis: semis, beat: beat) }
            if lesson != nil { evaluate(pad: pad, beat: beat) }
        case .transportStarted:
            lastPass = Int.min
            // Cada nota recién grabada tenía su "no antes de" en tiempos de la vuelta anterior.
            if armedFrom.contains(where: { $0 > 0 }) {
                armedFrom = Array(repeating: 0, count: notes.count)
                sendPattern()
            }
            if lesson != nil {
                lessonStart = 4
                resetPasses()
                if lessonListen { sendPattern() }
            }
        case .transportStopped:
            if recording { recording = false }
        default:
            break
        }
    }

    /// Pads que sonaron desde la última vez (para el iPad). Lee y pone a cero.
    public func takeRemoteFlashes() -> Int {
        let f = remoteFlash
        remoteFlash = 0
        return f
    }

    // MARK: - Guardar y abrir

    public func fileState() -> DrumFile {
        var f = DrumFile(kit: sliceSource == nil ? kitName : nil, slice: sliceSource.map { [$0.track, $0.scene] }, notes: notes,
                         length: length, quantize: quantize, swing: swing, volumeDb: volumeDb,
                         repeatDivision: repeatDivision == 0.25 ? nil : repeatDivision)
        if sliceSource != nil, sliceEven { f.sliceEven = true }
        return f
    }

    public func restore(_ file: DrumFile?) {
        let f = file ?? .empty
        // La sesión nueva ya puso su tempo: la lección no devuelve el de la anterior.
        bpmBefore = nil
        stopLesson()
        recording = false
        undoStack = []
        armed = nil
        pendingSliceEven = f.sliceEven ?? false
        if f.slice != nil || file == nil { clearSliceInfo() }
        length = f.length
        quantize = f.quantize
        swing = f.swing
        setVolume(db: f.volumeDb)
        setRepeatDivision(f.repeatDivision ?? 0.25)
        notes = f.notes
        armedFrom = Array(repeating: 0, count: notes.count)
        if let s = f.slice, s.count == 2 {
            sliceSource = nil
            pendingSlice = SlotID(track: s[0], scene: s[1])
            kitLoaded = false
            kitName = DrumKits.slicePrefix + "…"
        } else if let k = f.kit, k != kitName || !kitLoaded, DrumKits.names().contains(k) {
            selectKit(k)
        } else if sliceSource != nil, file == nil {
            // Sesión nueva: los trozos eran de la sesión de antes.
            sliceSource = nil
            kitLoaded = false
            kitName = UserDefaults.standard.string(forKey: Self.kitKey) ?? DrumKits.synthName
        }
        sendPattern()
    }

    // MARK: - Para el iPad

    /// Trozos y clip armado (nil si no hay ninguna de las dos cosas).
    public var remoteSlices: RemoteSlices? {
        guard armed != nil || sliceSource != nil else { return nil }
        let name = kitName.hasPrefix(DrumKits.slicePrefix) ? String(kitName.dropFirst(DrumKits.slicePrefix.count)) : nil
        return RemoteSlices(armed: armed.map { [$0.track, $0.scene] },
                            armedName: armed.map { SlotInfo.displayName(session.slot($0).name) },
                            source: sliceSource.map { [$0.track, $0.scene] }, name: name, even: sliceEven,
                            starts: sliceStarts, length: sliceLength,
                            waves: padWaves.map { $0.isEmpty ? "" : Data($0).base64EncodedString() })
    }

    public var remoteCoach: RemoteCoach {
        RemoteCoach(bpm: lessonBpm, target: lessonTarget, floor: lessonFloor, start: lessonStart,
                    tempoMode: lessonTempo.rawValue, ramp: lessonRamp, passes: passes, lastPass: lastPassScore,
                    marks: lesson == nil ? [] : marks, progress: recentProgress)
    }
}
