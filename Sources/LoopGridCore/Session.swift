import Combine
import Foundation

public struct SlotID: Hashable, Codable, Sendable {
    public var track: Int
    public var scene: Int
    public init(track: Int, scene: Int) {
        self.track = track
        self.scene = scene
    }
}

public enum SlotStatus: String, Codable, Sendable {
    case empty, loading, ready, failed
}

/// Otra versión del mismo loop para la misma casilla: el real y sus imitaciones (`Variants.swift`).
public struct ClipVariant: Codable, Equatable, Sendable {
    public var label: String
    public var path: String
    /// Intensidad del loop real: con ella se ordena la columna, suene la versión que suene.
    public var intensity: Double?
    public init(label: String, path: String, intensity: Double? = nil) {
        self.label = label
        self.path = path
        self.intensity = intensity
    }
}

public struct SlotInfo: Codable, Sendable {
    public var path: String?
    /// Versiones de este loop (la primera, el real); vacío si no hay más que la que suena.
    public var variants: [ClipVariant] = []
    public var name = ""
    public var status = SlotStatus.empty
    public var error: String?
    public var analysis: SampleAnalysis?
    public var plan: WarpPlan?
    public var kindOverride: SampleKind?
    public var autoPitch = true
    /// Grados de la escala de la sesión que se sube (o baja) el clip, además del ajuste automático.
    public var degree = 0
    /// Suena el original con varispeed mientras se estira en segundo plano (primera carga).
    public var provisional = false
    /// Forma de onda para la casilla: picos de 48 tramos, 0...255.
    public var wave: [UInt8]?
    /// Sube con cada carga: los resultados de una carga vieja que llegan tarde se descartan.
    public var generation = 0

    public init() {}
}

public struct TrackMix: Codable, Sendable, Equatable {
    public var name: String
    public var volumeDb: Double = 0
    public var mute = false
    public var solo = false
}

public func dbToGain(_ db: Double) -> Float {
    db <= -60 ? 0 : Float(pow(10, db / 20))
}

/// Nivel de un medidor, en dB enteros (-60...0). Un objeto por medidor: cuando cambia
/// uno, solo se redibuja ese medidor.
public final class MeterLevel: ObservableObject {
    @Published public private(set) var db = -60

    func set(_ peak: Float) {
        let v = peak > 0 ? max(-60, min(0, Int((20 * log10(Double(peak))).rounded()))) : -60
        if v != db { db = v }
    }
}

/// Lo que cambia muchas veces por segundo va aparte de la sesión, y solo se publica
/// si cambia de verdad: con el transporte parado no se redibuja nada.
public final class LiveState: ObservableObject {
    /// Posición en semicorcheas desde el inicio.
    @Published public private(set) var sixteenth = 0
    /// Carga del hilo de audio en el peor bloque, en %.
    @Published public private(set) var loadPct = 0
    public let meters = (0..<Mixer.trackCount).map { _ in MeterLevel() }
    public let master = MeterLevel()
    public private(set) var beat: Double = 0

    private var tick = 0

    func update(beat: Double, peaks: [Float], master peak: Float) {
        self.beat = beat
        let s = Int((max(0, beat) * 4).rounded(.down))
        if s != sixteenth { sixteenth = s }
        // Los medidores a 15 Hz bastan para el ojo y cuestan la mitad de redibujados.
        tick += 1
        guard tick % 2 == 0 else { return }
        for (m, p) in zip(meters, peaks) { m.set(p) }
        master.set(peak)
    }

    func update(load: Double) {
        let v = Int((load * 100).rounded())
        if v != loadPct { loadPct = v }
    }
}

/// La sesión: parrilla de 8×8, mezcla y transporte. Vive en el hilo principal.
///
/// Carga y analiza en segundo plano, warpea cada clip al tempo y tonalidad del
/// proyecto, manda órdenes al mezclador y convierte sus eventos en estado (y en
/// trazas). La interfaz solo llama a estos métodos; los escenarios de prueba
/// también, así que se prueba el mismo camino que usa la app.
public final class SessionController: ObservableObject {
    public static let tracks = Mixer.trackCount
    public static let scenes = 8

    @Published public private(set) var bpm: Double = 120
    @Published public private(set) var key = MusicalKey(tonic: 9, mode: .minor)
    /// Escala por la que se mueven los clips por grados.
    @Published public private(set) var scale = ScaleKind.natural
    @Published public private(set) var quantum: Double = 4
    @Published public private(set) var masterDb: Double = -3
    @Published public private(set) var slots: [[SlotInfo]]
    @Published public private(set) var mix: [TrackMix]
    /// Tres efectos por pista (ver `EffectKind`).
    @Published public private(set) var effects: [[EffectSetting]] =
        Array(repeating: EffectSetting.defaults, count: SessionController.tracks)
    @Published public private(set) var playingSlot = [Int?](repeating: nil, count: SessionController.tracks)
    @Published public private(set) var queuedSlot = [Int?](repeating: nil, count: SessionController.tracks)
    @Published public private(set) var transportPlaying = false
    /// En qué tiempo entró lo que suena en cada pista (JUNTOS lleva el otro aparato al mismo punto del loop).
    public private(set) var startBeats = [Double?](repeating: nil, count: SessionController.tracks)
    /// Cuándo se pidió lo que espera en cada pista y en qué tiempo entra.
    public private(set) var queuedBeats = [(from: Double, at: Double)?](repeating: nil, count: SessionController.tracks)
    /// Escena en stutter por pista (el dedo sigue en el pad).
    @Published public private(set) var stutterSlot = [Int?](repeating: nil, count: SessionController.tracks)
    /// Largo del trozo del stutter, en tiempos.
    @Published public private(set) var stutterDivision: Double = 0.25
    @Published public private(set) var performMode = PerformMode.stutter
    /// Ordenar las columnas por densidad cada vez que termina de cargar algo (se guarda con la sesión).
    @Published public private(set) var autoSort = false
    private var sortWhenIdle = false
    /// Columnas que salen por los auriculares, y el clip que se escucha suelto en ellos.
    @Published public private(set) var phonesTracks = [Bool](repeating: false, count: SessionController.tracks)
    @Published public private(set) var phonesSlot: SlotID?
    /// Filtros elegidos (`GridFilter.swift`). No se guardan: son para tocar, no de la canción.
    @Published public var filterWanted = GridFilter() {
        didSet {
            guard filterWanted != oldValue else { return }
            trace("ui", "filtro", ["bars": filterWanted.bars ?? 0, "level": filterWanted.level.map { "\($0)" } ?? "", "part": filterWanted.part ?? ""])
        }
    }

    public let live = LiveState()
    public let mixer: Mixer
    /// Página PADS (finger drumming): bancos, patrón grabado, lecciones.
    public private(set) lazy var drums = DrumController(session: self)
    /// Superficie de SCRATCH: el clip elegido y el dedo en el disco.
    public private(set) lazy var scratch = ScratchController(session: self)
    /// AUTO: LoopGrid toca solo la sesión (auto impro en directo).
    public private(set) lazy var auto = AutoConductor(session: self)
    /// «¿Y ahora?»: dos o tres caminos para seguir con lo que suena (`Suggester`).
    public private(set) lazy var suggest = Suggester(session: self)
    /// PAISAJES: fotos de lo que ha sonado y las transiciones entre ellas (`LandscapeRecorder`).
    public private(set) lazy var scapes = LandscapeRecorder(session: self)
    /// Paisajes inventados con los clips de la sesión y caminos entre ellos.
    public private(set) lazy var generator = LandscapeGenerator(session: self)
    /// Secuencias de clips por columna (1-1-3-4).
    public private(set) lazy var sequences = ColumnSequencer(session: self)
    /// Fundido entre dos clips de la misma columna.
    public private(set) lazy var clipMorph = ClipMorpher(session: self)
    /// Clips casi iguales en una columna y «cambiar por uno distinto» (`NearDuplicateWatcher`).
    public private(set) lazy var dupes = NearDuplicateWatcher(session: self)
    /// En pruebas: cargas y warps en línea, para que el tiempo virtual sea determinista.
    public let synchronous: Bool
    /// Se llama con cada evento del mezclador (los escenarios lo usan para las comprobaciones).
    public var onEvent: ((MixerEvent) -> Void)?
    /// Se llama tras cada cambio que merece guardarse.
    public var onChange: (() -> Void)?

    private var sources: [SlotID: StereoBuffer] = [:]
    private var sourceFrames: [SlotID: Int] = [:]
    /// Caché en disco de análisis y clips. La app la usa; las pruebas no, para medir siempre el código actual.
    public var useCache = false
    private var clips: [SlotID: ClipBuffer] = [:]
    /// Cargas y re-warps con prioridad baja. Sonando, de dos en dos: con todos los núcleos a
    /// la vez, 56 loops ponían la máquina al 100 % unos segundos. Parado, con la mitad de los
    /// núcleos, para que la primera carga acabe antes.
    private let work: OperationQueue = {
        let q = OperationQueue()
        q.name = "loopgrid.work"
        q.maxConcurrentOperationCount = SessionController.workers(playing: false)
        q.qualityOfService = .utility
        return q
    }()

    static func workers(playing: Bool) -> Int {
        playing ? 2 : max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    }
    private var rewarpItem: DispatchWorkItem?
    /// Reordenaciones mandadas al mezclador que aún no ha confirmado, por pista. Los eventos
    /// que llegan antes de la confirmación llevan los números de casilla viejos.
    private var remapsInFlight = [[SlotMap]](repeating: [], count: SessionController.tracks)
    private var lastMeterTrace = 0.0
    private var pendingJobs = 0

    public init(mixer: Mixer, synchronous: Bool = false) {
        self.mixer = mixer
        self.synchronous = synchronous
        slots = (0..<Self.tracks).map { _ in (0..<Self.scenes).map { _ in SlotInfo() } }
        mix = (0..<Self.tracks).map { TrackMix(name: "\($0 + 1)") }
        for t in 0..<Self.tracks { mixer.send(.setVolume(track: t, gain: dbToGain(0))) }
        mixer.send(.setMaster(gain: dbToGain(masterDb)))
        for t in 0..<Self.tracks {
            for (slot, fx) in effects[t].enumerated() {
                mixer.send(.setEffect(track: t, slot: slot, kind: fx.kind))
                mixer.send(.setEffectAmount(track: t, slot: slot, amount: Float(fx.effectiveAmount)))
            }
        }
        mixer.send(.setTempo(bpm))
    }

    public var isBusy: Bool { pendingJobs > 0 }

    public func slot(_ id: SlotID) -> SlotInfo { slots[id.track][id.scene] }
    public func sourceBuffer(_ id: SlotID) -> StereoBuffer? { sources[id] }
    public func clipBuffer(_ id: SlotID) -> ClipBuffer? { clips[id] }

    // MARK: - Carga y warp

    /// `variants`: el real y sus imitaciones, si `url` es uno de ellos. `keeping`: la casilla sigue como
    /// está (sonando, si suena) hasta que el nuevo esté listo, y entonces se funde en el mismo punto.
    public func load(_ url: URL, into id: SlotID, kindOverride: SampleKind? = nil, autoPitch: Bool = true, degree: Int = 0,
                     variants: [ClipVariant] = [], keeping: Bool = false) {
        var info = SlotInfo()
        info.path = url.path
        // «x.wav.flac» (copia FLAC del hub en el iPad) se llama «x», como el original.
        let bare = url.deletingPathExtension()
        info.name = (url.pathExtension.lowercased() == "flac" && !bare.pathExtension.isEmpty ? bare.deletingPathExtension() : bare).lastPathComponent
        info.status = .loading
        info.kindOverride = kindOverride
        info.autoPitch = autoPitch
        info.degree = degree
        info.variants = variants
        if keeping {
            let old = slots[id.track][id.scene]
            (info.status, info.analysis, info.plan, info.wave) = (old.status, old.analysis, old.plan, old.wave)
            // El original de antes ya no vale: un cambio de tempo a mitad no puede volver a estirarlo.
            sources[id] = nil
            sourceFrames[id] = nil
        }
        info.generation = slots[id.track][id.scene].generation + 1
        slots[id.track][id.scene] = info
        let generation = info.generation
        let bpm = self.bpm, key = self.key, sr = mixer.sampleRate
        let shift = scale.semitones(degree: degree, key: key)
        trace("load", "cargando", ["slot": "\(id.track),\(id.scene)", "path": url.path])

        let useCache = self.useCache
        run { [self] in
            do {
                let fileKey = useCache ? ClipCache.fileKey(url, sampleRate: sr) : nil
                var source: StereoBuffer?
                var readMs = 0.0
                let analysis: SampleAnalysis
                let frames: Int
                var cached: [String] = []
                if let k = fileKey, let hit = ClipCache.analysis(k, kind: kindOverride) {
                    (analysis, frames) = hit
                    cached.append("análisis")
                } else {
                    let (buffer, ms) = try measureMs { try AudioIO.load(url: url, targetRate: sr) }
                    source = buffer
                    readMs = ms
                    analysis = Analyzer.analyze(buffer, name: url.lastPathComponent, forcedKind: kindOverride)
                    frames = buffer.frames
                    if let k = fileKey { ClipCache.storeAnalysis(k, kind: kindOverride, analysis: analysis, frames: frames) }
                }
                let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: frames, sampleRate: sr,
                                            targetBpm: bpm, targetKey: key, autoPitch: autoPitch, shift: shift)
                let label = info.name
                if let k = fileKey, let warped = ClipCache.clip(k, plan: plan, sampleRate: sr) {
                    cached.append("clip")
                    trace("load", "listo", ["slot": "\(id.track),\(id.scene)", "name": label, "readMs": readMs,
                                            "frames": frames, "plan": plan, "cache": cached])
                    return finish(id, generation, source: source, frames: frames, analysis: analysis, plan: plan,
                                  clip: Self.clipBuffer(warped, plan: plan, label: label))
                }
                if source == nil { source = try AudioIO.load(url: url, targetRate: sr) }
                let original = source!

                // Sin caché, estirar un loop cuesta ~1 s. Mientras, suena el original con el
                // varispeed del mezclador (a tempo, sin transponer) y se estira en segundo plano.
                if !synchronous, plan.kind == .loop, !plan.isIdentity, let srcBpm = plan.sourceBpm {
                    let quick = ClipBuffer(original.slice(0..<plan.sourceFrames), isLoop: true, beats: plan.beats,
                                           renderedBpm: srcBpm, label: label)
                    trace("load", "provisional", ["slot": "\(id.track),\(id.scene)", "name": label, "readMs": readMs,
                                                  "sourceBpm": srcBpm, "targetBpm": plan.targetBpm])
                    let installQuick = finish(id, generation, source: original, frames: frames, analysis: analysis,
                                              plan: plan, clip: quick, provisional: true)
                    return { [self] in
                        installQuick()
                        guard slots[id.track][id.scene].generation == generation else { return }
                        run(urgent: isAudible(id)) { [self] in
                            do {
                                let (clip, warpMs) = try measureMs { try warpedClip(original, plan: plan, fileKey: fileKey, label: label) }
                                trace("load", "listo", ["slot": "\(id.track),\(id.scene)", "name": label, "warpMs": warpMs,
                                                        "frames": frames, "plan": plan, "cache": cached])
                                return finish(id, generation, source: original, frames: frames, analysis: analysis,
                                              plan: plan, clip: clip)
                            } catch {
                                trace("error", "warp fallido; sigue el provisional", ["slot": "\(id.track),\(id.scene)", "error": "\(error)"])
                                return {}
                            }
                        }
                    }
                }

                let (clip, warpMs) = try measureMs { try warpedClip(original, plan: plan, fileKey: fileKey, label: label) }
                trace("load", "listo", [
                    "slot": "\(id.track),\(id.scene)", "name": label, "readMs": readMs, "warpMs": warpMs,
                    "frames": frames, "plan": plan, "cache": cached,
                ])
                return finish(id, generation, source: original, frames: frames, analysis: analysis, plan: plan, clip: clip)
            } catch {
                trace("error", "carga fallida", ["slot": "\(id.track),\(id.scene)", "path": url.path, "error": "\(error)"])
                return { [self] in
                    guard slots[id.track][id.scene].generation == generation else { return }
                    slots[id.track][id.scene].status = .failed
                    slots[id.track][id.scene].error = "\(error)"
                }
            }
        }
    }

    /// Picos por tramo, con raíz para que lo flojo se vea, y relativos al pico del clip.
    static func waveform(_ clip: ClipBuffer, points: Int = 48) -> [UInt8] {
        let n = clip.frames
        var peaks = [Float](repeating: 0, count: points)
        for p in 0..<points {
            let a = p * n / points, b = max(a + 1, (p + 1) * n / points)
            var m: Float = 0
            var i = a
            while i < min(b, n) {
                m = max(m, abs(clip.left[i]), abs(clip.right[i]))
                i += 4 // basta con uno de cada cuatro
            }
            peaks[p] = m
        }
        let top = max(peaks.max() ?? 0, 1e-6)
        return peaks.map { UInt8(min(255, (sqrt($0 / top) * 255).rounded())) }
    }

    private func warpedClip(_ source: StereoBuffer, plan: WarpPlan, fileKey: String?, label: String) throws -> ClipBuffer {
        let warped = try Warper.render(source: source, plan: plan)
        if let k = fileKey { ClipCache.storeClip(k, plan: plan, buffer: warped) }
        return Self.clipBuffer(warped, plan: plan, label: label)
    }

    /// Lo que se aplica en el hilo principal al terminar una carga (o su versión provisional).
    private func finish(_ id: SlotID, _ generation: Int, source: StereoBuffer?, frames: Int, analysis: SampleAnalysis,
                        plan: WarpPlan, clip: ClipBuffer, provisional: Bool = false) -> () -> Void {
        let wave = Self.waveform(clip)
        return { [self] in
            guard slots[id.track][id.scene].generation == generation else { return }
            sources[id] = source
            sourceFrames[id] = frames
            clips[id] = clip
            slots[id.track][id.scene].analysis = analysis
            slots[id.track][id.scene].plan = plan
            slots[id.track][id.scene].status = .ready
            slots[id.track][id.scene].provisional = provisional
            slots[id.track][id.scene].wave = wave
            if let i = slots[id.track][id.scene].variantIndex, i == 0 { slots[id.track][id.scene].variants[0].intensity = analysis.intensity }
            mixer.send(.replaceClip(track: id.track, slot: id.scene, clip: clip))
            // Si el tempo o la tonalidad cambiaron mientras se cargaba, se rehace.
            if !provisional, plan.targetBpm != self.bpm || plan.targetKey != self.key || (plan.shift ?? 0) != degreeShift(id) { scheduleRewarp() }
            onChange?()
        }
    }

    static func clipBuffer(_ warped: StereoBuffer, plan: WarpPlan, label: String) -> ClipBuffer {
        ClipBuffer(warped, isLoop: plan.kind == .loop, beats: plan.beats, renderedBpm: plan.targetBpm, label: label)
    }


    /// Trabajo en segundo plano que devuelve lo que hay que aplicar en el hilo principal.
    private func run(urgent: Bool = false, _ job: @escaping () -> (() -> Void)) {
        pendingJobs += 1
        if synchronous {
            job()()
            pendingJobs -= 1
            if pendingJobs == 0 { becameIdle() }
            return
        }
        let op = BlockOperation {
            let apply = job()
            DispatchQueue.main.async {
                apply()
                self.pendingJobs -= 1
                if self.pendingJobs == 0 { self.becameIdle() }
            }
        }
        // Lo que está sonando o en cola para sonar va primero.
        op.queuePriority = urgent ? .veryHigh : .normal
        if urgent { op.qualityOfService = .userInitiated }
        work.addOperation(op)
    }

    private func isAudible(_ id: SlotID) -> Bool {
        playingSlot[id.track] == id.scene || queuedSlot[id.track] == id.scene || phonesSlot == id
    }

    public func clear(_ id: SlotID) {
        let gen = slots[id.track][id.scene].generation + 1
        slots[id.track][id.scene] = SlotInfo()
        slots[id.track][id.scene].generation = gen
        sources[id] = nil
        sourceFrames[id] = nil
        clips[id] = nil
        if phonesSlot == id { listen(nil) }
        if playingSlot[id.track] == id.scene { stopTrack(id.track) }
        trace("load", "casilla vaciada", ["slot": "\(id.track),\(id.scene)"])
        if !isBusy { dupes.refresh() }
        onChange?()
    }

    public func setKindOverride(_ kind: SampleKind?, for id: SlotID) {
        guard let path = slots[id.track][id.scene].path else { return }
        load(URL(fileURLWithPath: path), into: id, kindOverride: kind, autoPitch: slots[id.track][id.scene].autoPitch,
             degree: slots[id.track][id.scene].degree, variants: slots[id.track][id.scene].variants)
    }

    public func setAutoPitch(_ on: Bool, for id: SlotID) {
        slots[id.track][id.scene].autoPitch = on
        rewarp(only: [id])
        onChange?()
    }

    /// Sube o baja el clip por grados de la escala de la sesión (0: como lo deja el ajuste automático).
    public func setDegree(_ degree: Int, for id: SlotID) {
        let r = scale.range(for: key), d = min(r.upperBound, max(r.lowerBound, degree))
        guard slots[id.track][id.scene].path != nil, d != slots[id.track][id.scene].degree else { return }
        slots[id.track][id.scene].degree = d
        trace("ui", "grado del clip", ["slot": "\(id.track),\(id.scene)", "degree": d, "scale": scale.rawValue, "semitones": degreeShift(id)])
        rewarp(only: [id])
        onChange?()
    }

    public func setScale(_ s: ScaleKind) {
        guard s != scale else { return }
        scale = s
        // Una escala con menos notas (pentatónica) tiene menos grados: los de más se recortan.
        let r = s.range(for: key)
        for t in 0..<Self.tracks {
            for c in 0..<Self.scenes where slots[t][c].degree != 0 { slots[t][c].degree = min(r.upperBound, max(r.lowerBound, slots[t][c].degree)) }
        }
        trace("ui", "escala", ["scale": s.rawValue])
        scheduleRewarp()
        onChange?()
    }

    /// Vuelve a warpear al tempo y tonalidad actuales. Con debounce: un deslizador de tempo
    /// manda decenas de cambios por segundo.
    private func scheduleRewarp() {
        rewarpItem?.cancel()
        if synchronous {
            rewarp(only: nil)
            return
        }
        let item = DispatchWorkItem { [weak self] in self?.rewarp(only: nil) }
        rewarpItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    private func rewarp(only ids: [SlotID]?) {
        let bpm = self.bpm, key = self.key, sr = mixer.sampleRate
        let targets = ids ?? Array(sourceFrames.keys)
        let useCache = self.useCache
        for id in targets {
            let info = slots[id.track][id.scene]
            guard info.status == .ready, let analysis = info.analysis, let frames = sourceFrames[id],
                  let path = info.path else { continue }
            let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: frames, sampleRate: sr,
                                        targetBpm: bpm, targetKey: key, autoPitch: info.autoPitch, shift: degreeShift(id))
            if plan == info.plan { continue }
            let generation = info.generation
            var source = sources[id]
            let url = URL(fileURLWithPath: path)
            run(urgent: isAudible(id)) {
                do {
                    let fileKey = useCache ? ClipCache.fileKey(url, sampleRate: sr) : nil
                    var fromCache = false
                    let (clip, ms) = try measureMs { () throws -> ClipBuffer in
                        if let k = fileKey, let warped = ClipCache.clip(k, plan: plan, sampleRate: sr) {
                            fromCache = true
                            return Self.clipBuffer(warped, plan: plan, label: info.name)
                        }
                        // Con la caché, el original no se lee al arrancar: se lee aquí si hace falta.
                        if source == nil { source = try AudioIO.load(url: url, targetRate: sr) }
                        let warped = try Warper.render(source: source!, plan: plan)
                        if let k = fileKey { ClipCache.storeClip(k, plan: plan, buffer: warped) }
                        return Self.clipBuffer(warped, plan: plan, label: info.name)
                    }
                    trace("warp", "re-warp", ["slot": "\(id.track),\(id.scene)", "ms": ms, "plan": plan, "cache": fromCache])
                    let loadedSource = source
                    return { [self] in
                        guard slots[id.track][id.scene].generation == generation else { return }
                        // Si mientras tanto llegó otro cambio, este render ya no vale.
                        guard plan.targetBpm == self.bpm, plan.targetKey == self.key,
                              slots[id.track][id.scene].autoPitch == info.autoPitch, (plan.shift ?? 0) == degreeShift(id) else { return }
                        if sources[id] == nil { sources[id] = loadedSource }
                        clips[id] = clip
                        slots[id.track][id.scene].plan = plan
                        mixer.send(.replaceClip(track: id.track, slot: id.scene, clip: clip))
                    }
                } catch {
                    trace("error", "re-warp fallido", ["slot": "\(id.track),\(id.scene)", "error": "\(error)"])
                    return {}
                }
            }
        }
    }

    // MARK: - Transporte y lanzamiento

    public func launch(_ id: SlotID) {
        guard let clip = clips[id], slots[id.track][id.scene].status == .ready else {
            trace("ui", "lanzar casilla sin clip", ["slot": "\(id.track),\(id.scene)"])
            return
        }
        trace("ui", "lanzar clip", ["slot": "\(id.track),\(id.scene)", "name": clip.label])
        mixer.send(.launch(track: id.track, slot: id.scene, clip: clip))
    }

    public func launchScene(_ scene: Int) {
        let pass = filterPass()
        let entries = (0..<Self.tracks).map { t -> SceneBatch.Entry in
            let s = Self.nearest(scene, track: t, in: pass)
            let ready = s.map { slots[t][$0].status == .ready } ?? false
            return SceneBatch.Entry(track: t, slot: s ?? scene, clip: ready ? s.flatMap { clips[SlotID(track: t, scene: $0)] } : nil)
        }
        trace("ui", "lanzar escena", ["scene": scene, "clips": entries.filter { $0.clip != nil }.count])
        mixer.send(.launchScene(SceneBatch(scene: scene, entries: entries)))
    }

    public func stopTrack(_ t: Int) {
        trace("ui", "parar pista", ["track": t])
        mixer.send(.stopTrack(track: t))
    }

    public func stopAll() {
        trace("ui", "parar todo")
        lastStopAll = Date()
        mixer.send(.stopAll)
    }

    /// Cuándo se paró todo: hasta que el audio lo confirma, `playingSlot` aún dice lo de antes.
    private var lastStopAll = Date.distantPast

    /// Ese clip ya suena y va a seguir: lanzarlo otra vez no haría falta.
    func keepsPlaying(_ t: Int, _ scene: Int) -> Bool {
        playingSlot[t] == scene && queuedSlot[t] == nil && Date().timeIntervalSince(lastStopAll) > 0.5
    }

    public func play() {
        trace("ui", "play")
        mixer.send(.play)
    }

    public func setBpm(_ value: Double) {
        let v = (min(220, max(40, value)) * 100).rounded() / 100
        guard v != bpm else { return }
        bpm = v
        trace("ui", "tempo", ["bpm": v])
        mixer.send(.setTempo(v))
        scheduleRewarp()
        onChange?()
    }

    public func setKey(_ k: MusicalKey) {
        guard k != key else { return }
        key = k
        trace("ui", "tonalidad", ["key": k.short])
        scheduleRewarp()
        onChange?()
    }

    /// JUNTOS: lo que suena en la pista pasa a contar desde ese tiempo.
    public func alignStart(_ t: Int, to beat: Double) {
        startBeats[t] = beat
        mixer.send(.setStart(track: t, beat: beat))
    }

    public func setQuantum(_ beats: Double) {
        quantum = beats
        mixer.send(.setQuantum(beats))
        onChange?()
    }

    public func setVolume(_ t: Int, db: Double) {
        mix[t].volumeDb = db
        mixer.send(.setVolume(track: t, gain: dbToGain(db)))
        onChange?()
    }

    public func setMute(_ t: Int, _ on: Bool) {
        mix[t].mute = on
        trace("ui", "mute", ["track": t, "on": on])
        mixer.send(.setMute(track: t, on: on))
        onChange?()
    }

    // MARK: Auriculares (`PhonesRing.swift`)

    /// La columna sale por los auriculares en vez de por los altavoces. No se guarda con la sesión.
    public func setPhones(_ t: Int, _ on: Bool) {
        guard phonesTracks[t] != on else { return }
        phonesTracks[t] = on
        trace("ui", "columna a los auriculares", ["track": t, "on": on])
        mixer.send(.setPhones(track: t, on: on))
    }

    /// Ese clip, solo por los auriculares y a compás: lo que suena en su columna sigue igual. nil: parar.
    public func listen(_ id: SlotID?) {
        guard let id, let clip = clips[id], slots[id.track][id.scene].status == .ready else {
            if phonesSlot != nil { mixer.send(.phonesClip(track: 0, slot: 0, clip: nil)) }
            phonesSlot = nil
            return
        }
        phonesSlot = id
        trace("ui", "clip en los auriculares", ["slot": "\(id.track),\(id.scene)", "name": clip.label])
        mixer.send(.phonesClip(track: id.track, slot: id.scene, clip: clip))
    }

    public func toggleListen(_ id: SlotID) { listen(phonesSlot == id ? nil : id) }

    public func setSolo(_ t: Int, _ on: Bool) {
        mix[t].solo = on
        trace("ui", "solo", ["track": t, "on": on])
        mixer.send(.setSolo(track: t, on: on))
        onChange?()
    }

    public func setMaster(db: Double) {
        masterDb = db
        mixer.send(.setMaster(gain: dbToGain(db)))
        onChange?()
    }

    public func setEffect(_ t: Int, slot: Int, kind: EffectKind) {
        guard (0..<Self.tracks).contains(t), (0..<Mixer.effectSlots).contains(slot), effects[t][slot].kind != kind else { return }
        effects[t][slot].kind = kind
        trace("ui", "efecto", ["track": t, "slot": slot, "kind": kind.title])
        mixer.send(.setEffect(track: t, slot: slot, kind: kind))
        onChange?()
    }

    public func setEffectAmount(_ t: Int, slot: Int, amount: Double) {
        guard (0..<Self.tracks).contains(t), (0..<Mixer.effectSlots).contains(slot) else { return }
        let a = min(1, max(0, amount))
        guard a != effects[t][slot].amount else { return }
        effects[t][slot].amount = a
        mixer.send(.setEffectAmount(track: t, slot: slot, amount: Float(effects[t][slot].effectiveAmount)))
        onChange?()
    }

    /// Encender o apagar un hueco sin perder su mando.
    public func setEffectOn(_ t: Int, slot: Int, on: Bool) {
        guard (0..<Self.tracks).contains(t), (0..<Mixer.effectSlots).contains(slot), effects[t][slot].on != on else { return }
        effects[t][slot].on = on
        trace("ui", "efecto encendido", ["track": t, "slot": slot, "on": on])
        mixer.send(.setEffectAmount(track: t, slot: slot, amount: Float(effects[t][slot].effectiveAmount)))
        onChange?()
    }

    // MARK: - Stutter

    /// Con el dedo en un pad: la pista repite el trozo en curso de ese clip hasta soltar.
    public func stutter(_ id: SlotID, on: Bool) {
        guard (0..<Self.tracks).contains(id.track) else { return }
        if on {
            guard let clip = clips[id] else { return }
            stutterSlot[id.track] = id.scene
            mixer.send(.perform(track: id.track, clip: clip))
        } else if stutterSlot[id.track] == id.scene {
            // Si otro dedo tomó la pista después, soltar el primero no la para.
            stutterSlot[id.track] = nil
            mixer.send(.performOff(track: id.track))
        }
    }

    public func setStutterDivision(_ beats: Double) {
        let d = max(1.0 / 32, min(4, beats))
        guard d != stutterDivision else { return }
        stutterDivision = d
        mixer.send(.setPerformDivision(d))
    }

    /// Qué hace un pad mantenido con STUTTER: repetir, al revés, frenar, reordenar…
    public func setPerformMode(_ m: PerformMode) {
        guard m != performMode else { return }
        performMode = m
        trace("ui", "modo de actuación", ["mode": "\(m)"])
        mixer.send(.setPerformMode(m))
    }

    public func setAutoSort(_ on: Bool) {
        guard on != autoSort else { return }
        autoSort = on
        // Apagarlo cancela también la ordenación que esperaba a que acabaran de cargar.
        if on { sortByDensity() } else { sortWhenIdle = false }
        onChange?()
    }

    /// Al quedar sin trabajos: el orden pedido mientras cargaba, o el automático.
    private func becameIdle() {
        dupes.refresh()
        guard sortWhenIdle || autoSort else { return }
        sortWhenIdle = false
        sortByDensity()
    }

    public func renameTrack(_ t: Int, _ name: String) {
        mix[t].name = name
        onChange?()
    }

    // MARK: - Eventos del mezclador

    /// Vacía la cola de eventos del audio. La app lo llama ~30 veces por segundo;
    /// los escenarios en diferido, tras cada bloque.
    public func pump() {
        while let raw = mixer.events.pop() {
            let e = renumbered(raw)
            onEvent?(e)
            auto.handle(e)
            sequences.handle(e)
            switch e {
            case .drumHit:
                drums.handle(e)
            case .transportStarted(let frame):
                drums.handle(e)
                transportPlaying = true
                work.maxConcurrentOperationCount = Self.workers(playing: true)
                trace("audio", "transporte en marcha", ["frame": frame])
            case .transportStopped(let frame, let beat):
                drums.handle(e)
                transportPlaying = false
                work.maxConcurrentOperationCount = Self.workers(playing: false)
                playingSlot = playingSlot.map { _ in nil }
                queuedSlot = queuedSlot.map { _ in nil }
                trace("audio", "transporte parado", ["frame": frame, "beat": beat])
            case .launchQueued(let t, let slot, let at, let now):
                queuedSlot[t] = slot
                queuedBeats[t] = (now, at)
                trace("audio", "lanzamiento en cola", ["track": t, "slot": slot, "atBeat": at, "nowBeat": now,
                                                       "waitBeats": at - now])
            case .stopQueued(let t, let at, let now):
                queuedSlot[t] = -1
                queuedBeats[t] = (now, at)
                trace("audio", "parada en cola", ["track": t, "atBeat": at, "nowBeat": now])
            case .clipStarted(let t, let slot, let beat, let frame):
                playingSlot[t] = slot
                startBeats[t] = beat
                if queuedSlot[t] == slot { queuedSlot[t] = nil }
                trace("audio", "clip arranca", ["track": t, "slot": slot, "beat": beat, "frame": frame])
            case .clipStopped(let t, let slot, let beat, let frame, let reason):
                if playingSlot[t] == slot { playingSlot[t] = nil }
                if reason == .stopped, queuedSlot[t] == -1 { queuedSlot[t] = nil }
                trace("audio", "clip para", ["track": t, "slot": slot, "beat": beat, "frame": frame,
                                             "reason": "\(reason)"])
            case .clipSwapped(let t, let slot, let beat, let frame):
                trace("audio", "clip re-warpeado en caliente", ["track": t, "slot": slot, "beat": beat, "frame": frame])
            case .loopWrapped(let t, let slot, let beat, let frame):
                trace("audio", "vuelta de loop", ["track": t, "slot": slot, "beat": beat, "frame": frame])
            case .tempoChanged(let bpm, let beat, let frame):
                trace("audio", "tempo aplicado", ["bpm": bpm, "beat": beat, "frame": frame])
            case .slotsRemapped(let t):
                if !remapsInFlight[t].isEmpty { remapsInFlight[t].removeFirst() }
            case .queueCleared(let t):
                queuedSlot[t] = nil
            case .phonesEnded: phonesSlot = nil
            case .morphMoved(let id, _, _, _), .morphEnded(let id, _):
                // Los fundidos entre clips llevan id negativo; los de PAISAJES, positivo.
                if id < 0 { clipMorph.handle(e) } else { scapes.travel.morphEvent(e) }
            case .meters(let beat, _, let peaks, let master):
                live.update(beat: beat, peaks: peaks.array, master: master)
                let now = Date().timeIntervalSince1970
                if now - lastMeterTrace > 1, transportPlaying {
                    lastMeterTrace = now
                    trace("meter", "niveles", ["beat": beat, "peaks": peaks.array.map { Double($0) },
                                               "master": Double(master)])
                }
            case .stats(let s):
                live.update(load: s.maxLoad)
                trace("stats", "hilo de audio", [
                    "renders": s.renders, "maxLoad": s.maxLoad, "avgLoad": s.avgLoad, "eventDrops": s.eventDrops,
                    "retireDrops": s.retireDrops, "clippedSamples": s.clippedSamples, "maxBlock": s.maxBlock,
                ])
                // La carga se mide con tiempo de reloj: si macOS aparca el hilo, cuenta como lento
                // aunque no haya trabajo. Solo es un problema si está sonando algo.
                let sounding = transportPlaying || playingSlot.contains { $0 != nil }
                if s.maxLoad > 0.7 {
                    trace(sounding ? "error" : "warn", sounding ? "hilo de audio al límite" : "hilo de audio retrasado (sin sonar)",
                          ["maxLoad": s.maxLoad])
                }
                if s.clippedSamples > 0 { trace("warn", "limitador del master actuando", ["samples": s.clippedSamples]) }
            }
        }
        drums.tick(now: live.beat, playing: transportPlaying)
        auto.tick(now: live.beat, playing: transportPlaying)
        scapes.tick(now: live.beat, playing: transportPlaying)
        sequences.tick(now: live.beat, playing: transportPlaying)
        mixer.drainRetired()
    }

    /// Pasa a los números de casilla actuales un evento emitido antes de reordenar su pista.
    private func renumbered(_ e: MixerEvent) -> MixerEvent {
        func fix(_ t: Int, _ s: Int) -> Int { remapsInFlight[t].reduce(s) { $1[$0] } }
        switch e {
        case .launchQueued(let t, let s, let at, let now) where !remapsInFlight[t].isEmpty:
            return .launchQueued(track: t, slot: fix(t, s), atBeat: at, nowBeat: now)
        case .clipStarted(let t, let s, let b, let f) where !remapsInFlight[t].isEmpty:
            return .clipStarted(track: t, slot: fix(t, s), beat: b, frame: f)
        case .clipStopped(let t, let s, let b, let f, let r) where !remapsInFlight[t].isEmpty:
            return .clipStopped(track: t, slot: fix(t, s), beat: b, frame: f, reason: r)
        case .clipSwapped(let t, let s, let b, let f) where !remapsInFlight[t].isEmpty:
            return .clipSwapped(track: t, slot: fix(t, s), beat: b, frame: f)
        case .loopWrapped(let t, let s, let b, let f) where !remapsInFlight[t].isEmpty:
            return .loopWrapped(track: t, slot: fix(t, s), beat: b, frame: f)
        default:
            return e
        }
    }

    // MARK: - Ordenar

    /// Ordena cada columna por intensidad (`SampleAnalysis.intensity`): arriba el clip más suave,
    /// luego lo que no tiene medida (golpes sueltos, fallos) y al final las casillas vacías.
    /// Lo que suena sigue sonando en su sitio nuevo. Devuelve cuántas casillas se movieron,
    /// o nil si hay cargas o re-warps a medias (llevan apuntada la casilla de destino).
    @discardableResult
    public func sortByDensity(tracks only: [Int]? = nil) -> Int? {
        guard !isBusy else {
            // Se ordena en cuanto acaben las cargas.
            sortWhenIdle = true
            trace("ui", "ordenar por intensidad: al terminar de cargar")
            return nil
        }
        var moved = 0
        for t in only ?? Array(0..<Self.tracks) {
            let column = slots[t]
            func rank(_ s: Int) -> (Int, Double, Int) {
                if column[s].status == .empty { return (2, 0, s) }
                if let d = column[s].variants.first?.intensity ?? column[s].analysis?.intensity { return (0, d, s) }
                return (1, 0, s)
            }
            let order = (0..<Self.scenes).sorted { rank($0) < rank($1) } // order[nueva] = vieja
            guard order != Array(0..<Self.scenes) else { continue }
            var map = SlotMap()
            for (new, old) in order.enumerated() { map[old] = new }

            slots[t] = order.map { column[$0] }
            var newSources: [SlotID: StereoBuffer] = [:], newFrames: [SlotID: Int] = [:], newClips: [SlotID: ClipBuffer] = [:]
            for (new, old) in order.enumerated() {
                let from = SlotID(track: t, scene: old), to = SlotID(track: t, scene: new)
                newSources[to] = sources.removeValue(forKey: from)
                newFrames[to] = sourceFrames.removeValue(forKey: from)
                newClips[to] = clips.removeValue(forKey: from)
            }
            sources.merge(newSources) { $1 }
            sourceFrames.merge(newFrames) { $1 }
            clips.merge(newClips) { $1 }
            if let p = playingSlot[t] { playingSlot[t] = map[p] }
            if let q = queuedSlot[t], q >= 0 { queuedSlot[t] = map[q] }
            remapsInFlight[t].append(map)
            sequences.remap(t, map)
            if let p = phonesSlot, p.track == t { phonesSlot = SlotID(track: t, scene: map[p.scene]) }
            clipMorph.remap(t, map)
            mixer.send(.remapSlots(track: t, map: map))

            let n = order.enumerated().filter { $0.offset != $0.element && column[$0.element].status != .empty }.count
            moved += n
            trace("ui", "columna ordenada por intensidad", [
                "track": t, "moved": n,
                "order": slots[t].map { $0.status == .empty ? "-" : "\($0.name) \(String(format: "%.2f", $0.analysis?.intensity ?? 0))" },
            ])
        }
        if moved > 0 { dupes.refresh(); onChange?() }
        return moved
    }

    // MARK: - Guardar y abrir

    public struct File: Codable, Equatable {
        public var bpm: Double
        public var key: String
        public var quantum: Double
        public var masterDb: Double
        public var tracks: [TrackMix]
        public var slots: [SlotEntry]
        /// Efectos por pista; las sesiones de antes no los traen (se abren con los de serie).
        public var effects: [[EffectSetting]]? = nil
        /// Columnas siempre ordenadas por intensidad (las sesiones sacadas de canciones).
        public var autoSort: Bool? = nil
        /// Página PADS: banco y patrón grabado. Sin patrón no se guarda.
        public var drums: DrumFile? = nil
        /// Escala de los grados (nil: la natural de la tonalidad).
        public var scale: ScaleKind? = nil
        /// Secuencias favoritas de cada columna (nil: ninguna).
        public var sequences: [[ColumnSequence]]? = nil

        /// Mismo contenido, mismo orden: las casillas por pista y escena, y el tipo de ajuste explícito.
        public func normalized() -> File {
            var f = self
            f.slots = slots.map { var e = $0; e.autoPitch = e.autoPitch ?? true
                // La intensidad se mide al cargar: no es un cambio de quien toca.
                e.variants = e.variants.map { $0.map { ClipVariant(label: $0.label, path: $0.path) } }
                return e }
                .sorted { ($0.track, $0.scene) < ($1.track, $1.scene) }
            if let k = MusicalKey.parse(key) { f.key = k.short }
            if f.effects == nil { f.effects = Array(repeating: EffectSetting.defaults, count: SessionController.tracks) }
            if f.drums?.isEmpty == true { f.drums = nil }
            if f.scale == .natural { f.scale = nil }
            if f.sequences?.allSatisfy(\.isEmpty) == true { f.sequences = nil }
            return f
        }

        /// Para saber si hay cambios sin guardar (no para guardar).
        public func comparable() -> File {
            var f = normalized()
            // Con las columnas ordenadas solas, en qué fila cae cada clip no es un cambio: si no, abrir la sesión ya la «edita».
            if autoSort == true {
                var row: [Int: Int] = [:]
                f.slots.sort { ($0.track, $0.path, $0.scene) < ($1.track, $1.path, $1.scene) }
                for i in f.slots.indices { f.slots[i].scene = row[f.slots[i].track, default: 0]; row[f.slots[i].track, default: 0] += 1 }
            }
            return f
        }

        public struct SlotEntry: Codable, Equatable {
            public var track: Int
            public var scene: Int
            public var path: String
            public var kind: SampleKind?
            public var autoPitch: Bool?
            /// Grados de escala (nil: 0).
            public var degree: Int? = nil
            /// El loop real y sus imitaciones; `path` es la que suena (nil: solo hay una).
            public var variants: [ClipVariant]? = nil
        }
    }

    /// Restaura y vuelve a sacar el fichero: tiene que salir lo mismo (lo usa el selftest).
    public static func roundTrip(_ file: File, sampleRate: Double = 48000) -> File {
        let s = SessionController(mixer: Mixer(sampleRate: sampleRate), synchronous: true)
        s.restore(file)
        return s.snapshot()
    }

    public func snapshot() -> File {
        var entries: [File.SlotEntry] = []
        for t in 0..<Self.tracks {
            for s in 0..<Self.scenes {
                if let p = slots[t][s].path {
                    entries.append(.init(track: t, scene: s, path: p, kind: slots[t][s].kindOverride,
                                         autoPitch: slots[t][s].autoPitch, degree: slots[t][s].degree == 0 ? nil : slots[t][s].degree,
                                         variants: slots[t][s].variants.isEmpty ? nil : slots[t][s].variants))
                }
            }
        }
        let d = drums.fileState()
        // Con una lección en marcha, el tempo es el de la lección: se guarda el de la sesión.
        return File(bpm: drums.sessionBpm ?? bpm, key: key.short, quantum: quantum, masterDb: masterDb, tracks: mix, slots: entries,
                    effects: effects, autoSort: autoSort ? true : nil, drums: d.isEmpty ? nil : d,
                    scale: scale == .natural ? nil : scale, sequences: sequences.file)
    }

    public func restore(_ file: File) {
        auto.stop(reason: "apagado al abrir otra sesión")
        listen(nil)
        for t in 0..<Self.tracks { setPhones(t, false) }
        setAutoSort(file.autoSort ?? false)
        setBpm(file.bpm)
        if let k = MusicalKey.parse(file.key) { setKey(k) }
        setScale(file.scale ?? .natural)
        sequences.restore(file.sequences)
        setQuantum(file.quantum)
        setMaster(db: file.masterDb)
        for (t, m) in file.tracks.prefix(Self.tracks).enumerated() {
            renameTrack(t, m.name)
            setVolume(t, db: m.volumeDb)
            setMute(t, m.mute)
            setSolo(t, m.solo)
        }
        let fx = file.effects ?? Array(repeating: EffectSetting.defaults, count: Self.tracks)
        for (t, row) in fx.prefix(Self.tracks).enumerated() {
            for (slot, e) in row.prefix(Mixer.effectSlots).enumerated() {
                setEffect(t, slot: slot, kind: e.kind)
                setEffectAmount(t, slot: slot, amount: e.amount)
                setEffectOn(t, slot: slot, on: e.on)
            }
        }
        for e in file.slots where e.track < Self.tracks && e.scene < Self.scenes {
            let url = URL(fileURLWithPath: e.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                trace("error", "fichero de la sesión no encontrado", ["path": e.path])
                continue
            }
            load(url, into: SlotID(track: e.track, scene: e.scene), kindOverride: e.kind, autoPitch: e.autoPitch ?? true,
                 degree: e.degree ?? 0, variants: e.variants ?? [])
        }
        drums.restore(file.drums)
    }
}
