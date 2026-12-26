import Foundation

/// Protocolo entre LoopGrid (Mac) y LoopGrid Pad (iPad).
///
/// JSON, un mensaje por línea, sobre TCP en la red local; el Mac se anuncia por Bonjour.
/// El iPad manda órdenes (lo mismo que se puede hacer con el ratón) y el Mac le devuelve
/// el estado completo cuando cambia y los medidores 15 veces por segundo.
///
/// Pensado para crecer sin romper: `param` es una orden genérica (destino + valor) para
/// los efectos, y `Hello.mode` distingue el modo Mando ("control") del Autónomo
/// ("standalone"). En Autónomo, el iPad solo usa al Mac para copiarse sesiones y samples:
/// `syncRequest` → `syncManifest`, y luego `fetchFile` → `fileChunk` trozo a trozo.
public enum RemoteProtocol {
    public static let serviceType = "_loopgrid._tcp"
    public static let version = 1
    public static let defaultPort: UInt16 = 47_820
}

public struct RemoteHello: Codable, Sendable, Equatable {
    public var version: Int
    /// "mac" o "pad"
    public var role: String
    public var name: String
    /// "control" (el Mac suena, el iPad manda) o "standalone" (el iPad suena por su cuenta).
    public var mode: String
    /// Para CONEXIONES: «LoopGrid Pad 0.9.6 (25)», «iPadOS 18.5» y «iPad13,4». Las apps viejas no lo mandan.
    public var app: String?
    public var system: String?
    public var model: String?

    public init(version: Int = RemoteProtocol.version, role: String, name: String, mode: String = "control",
                app: String? = nil, system: String? = nil, model: String? = nil) {
        self.app = app
        self.system = system
        self.model = model
        self.version = version
        self.role = role
        self.name = name
        self.mode = mode
    }
}

/// Todo lo que el iPad necesita para pintar la parrilla y el mezclador.
public struct RemoteState: Codable, Sendable, Equatable {
    public var title: String
    public var dirty: Bool
    public var bpm: Double
    public var keyTonic: Int
    public var keyMinor: Bool
    public var quantum: Double
    public var masterDb: Double
    public var playing: Bool
    public var tracks: [Track]
    /// [pista][escena]
    public var slots: [[Slot]]
    /// Nombres de las sesiones guardadas, para abrirlas desde el iPad.
    public var sessions: [String]
    /// [pista][hueco]: efecto (EffectKind.rawValue: 0 ninguno, 1 filtro, 2 delay, 3 reverb,
    /// 4 distorsión, 5 chorus) y mando 0...1. Se cambian con `param("fx/<pista>/<hueco>/kind|amount")`.
    public var effects: [[Effect]]? = nil
    /// Largo del trozo del stutter, en tiempos (`param("stutter/div")`).
    public var stutterDivision: Double? = nil
    /// Qué hace un pad mantenido con STUTTER (`PerformCatalog`, `param("perform/mode")`).
    public var performMode: Int? = nil
    /// Columnas siempre ordenadas por densidad (`param("session/autosort")`).
    public var autoSort: Bool? = nil
    /// La escala por la que se mueven los clips, y la secuencia que suena en cada pista («1-1-3-4»).
    public var scale: String? = nil
    public var sequences: [String?]? = nil
    /// Página PADS (finger drumming). Sin valor: un Mac de antes, sin pads.
    public var drums: RemoteDrums? = nil
    /// Superficie de SCRATCH abierta: el clip elegido (`ScratchCommand`).
    public var scratch: RemoteScratch? = nil
    /// AUTO (auto impro en directo). Sin valor: un Mac de antes, sin AUTO.
    public var auto: RemoteAuto? = nil
    /// «¿Y ahora?»: caminos para seguir (`RemoteSuggestions`). Sin valor: un Mac de antes.
    public var suggestions: RemoteSuggestions? = nil
    /// PAISAJES: lo que ha sonado y las transiciones con su nota (`RemoteLandscapes`). Sin valor: un Mac de antes.
    public var landscapes: RemoteLandscapes? = nil
    /// Lo último de «Cambiar por uno distinto» (`param("dupes/replace/<pista>/<escena>")`): qué se
    /// puso o por qué no. Sin valor: nada que decir (o un Mac de antes).
    public var dupesNotice: String? = nil

    public struct Effect: Codable, Sendable, Equatable {
        public var kind: Int
        public var amount: Double
        /// Apagado sin perder el mando (`param("fx/<pista>/<hueco>/on")`). Sin valor: encendido.
        public var on: Bool?
        public init(kind: Int, amount: Double, on: Bool? = nil) {
            self.kind = kind
            self.amount = amount
            self.on = on
        }
        public var isOn: Bool { on ?? true }
    }

    public struct Track: Codable, Sendable, Equatable {
        public var name: String
        public var volumeDb: Double
        public var mute: Bool
        public var solo: Bool
        public var playingSlot: Int?
        /// Escena en cola; -1 si lo que está en cola es parar la pista.
        public var queuedSlot: Int?

        public init(name: String, volumeDb: Double, mute: Bool, solo: Bool, playingSlot: Int?, queuedSlot: Int?) {
            self.name = name
            self.volumeDb = volumeDb
            self.mute = mute
            self.solo = solo
            self.playingSlot = playingSlot
            self.queuedSlot = queuedSlot
        }
    }

    public struct Slot: Codable, Sendable, Equatable {
        public var name: String
        public var detail: String
        /// "empty" | "loading" | "ready" | "failed"
        public var status: String
        /// Forma de onda: 48 picos de 0 a 255, en base64 (64 caracteres).
        public var wave: String?
        /// Casi igual a otro clip de antes en la misma columna: su escena y el parecido en %.
        /// Sin valor: distinto (o un Mac de antes, que no lo mide).
        public var nearDuplicateOf: Int? = nil
        public var nearDuplicatePct: Int? = nil
        /// Grados que está movido dentro de la escala (nil: en su sitio) y parte de la canción de la que sale.
        public var degree: Int? = nil
        public var part: String? = nil

        public init(name: String, detail: String, status: String, wave: String? = nil) {
            self.name = name
            self.detail = detail
            self.status = status
            self.wave = wave
        }

        public var waveBytes: [UInt8] { wave.flatMap { Data(base64Encoded: $0) }.map(Array.init) ?? [] }
    }

    public init(title: String, dirty: Bool, bpm: Double, keyTonic: Int, keyMinor: Bool, quantum: Double, masterDb: Double,
                playing: Bool, tracks: [Track], slots: [[Slot]], sessions: [String]) {
        self.title = title
        self.dirty = dirty
        self.bpm = bpm
        self.keyTonic = keyTonic
        self.keyMinor = keyMinor
        self.quantum = quantum
        self.masterDb = masterDb
        self.playing = playing
        self.tracks = tracks
        self.slots = slots
        self.sessions = sessions
    }
}

/// La página PADS: banco, patrón grabado, cuantización y lección. Los golpes van por
/// `drumHit`/`drumHold`; lo demás por `param("drums/…")` (ver `RemoteAdapter`).
public struct RemoteDrums: Codable, Sendable, Equatable {
    /// Bancos disponibles (el primero, «Sintético», no necesita ficheros).
    public var kits: [String]
    /// Banco cargado; «Trozos: <clip>» si son los trozos de un clip de la parrilla.
    public var kit: String
    /// 16 nombres de pad ("" = vacío). El 0 es el de abajo a la izquierda.
    public var pads: [String]
    /// Altura de cada pad en MIDI (con decimales), o -1 si no tiene una clara. Para el modo NOTAS.
    public var pitches: [Double]
    public var loading: Bool
    public var recording: Bool
    public var metronome: Bool
    /// Al grabar, en tiempos (0 = libre).
    public var quantize: Double
    /// 0...1: cuánto se retrasan las semicorcheas pares (1 = tresillo).
    public var swing: Double
    /// Largo del patrón, en tiempos.
    public var length: Double
    public var volumeDb: Double
    public var repeatDivision: Double
    /// LOOP: mantener un pad lo repite entero. nil: el que suena es de antes y no sabe.
    public var holdLoop: Bool?
    /// Por semicorchea del patrón, los pads que suenan (máscara de 16 bits).
    public var steps: [Int]
    public var noteCount: Int
    public var canUndo: Bool
    /// Clips de la parrilla que se pueden trocear en los 16 pads: "pista,escena" → nombre.
    public var sliceSources: [SliceSource]
    /// Lección en marcha (`DrumCatalog.lessons`) y si suena la demostración.
    public var lesson: Int?
    public var lessonListen: Bool
    public var stats: LessonStats?
    /// Trozos por ataques y clip armado (`DrumRemoteExtras.swift`). Sin valor: un Mac de antes.
    public var slices: RemoteSlices? = nil
    /// Tempo de la lección, golpes juzgados (lluvia) y progreso por días.
    public var coach: RemoteCoach? = nil

    public struct SliceSource: Codable, Sendable, Equatable, Hashable {
        public var track: Int
        public var scene: Int
        public var name: String
        public init(track: Int, scene: Int, name: String) {
            self.track = track
            self.scene = scene
            self.name = name
        }
    }

    public struct LessonStats: Codable, Sendable, Equatable {
        /// Golpes que caen en una nota de la lección (a menos de 120 ms).
        public var hits = 0
        /// A menos de 20 ms.
        public var perfect = 0
        public var early = 0
        public var late = 0
        /// Golpes que no tocaban (otro pad o ninguna nota cerca).
        public var extra = 0
        /// Notas de la lección que pasaron sin golpe.
        public var missed = 0
        /// Media con signo de los golpes acertados (negativo = adelantado), en ms.
        public var meanMs = 0.0
        /// Aciertos seguidos sin fallos ni sobras.
        public var streak = 0
        public var best = 0
        public init() {}

        /// 0...100: aciertos sobre lo que tocaba más lo que sobró.
        public var score: Int {
            let total = hits + missed + extra
            return total == 0 ? 0 : Int((Double(hits) / Double(total) * 100).rounded())
        }
    }

    public init(kits: [String], kit: String, pads: [String], pitches: [Double], loading: Bool, recording: Bool,
                metronome: Bool, quantize: Double, swing: Double, length: Double, volumeDb: Double, repeatDivision: Double,
                steps: [Int], noteCount: Int, canUndo: Bool, sliceSources: [SliceSource], lesson: Int?, lessonListen: Bool,
                stats: LessonStats?) {
        self.kits = kits
        self.kit = kit
        self.pads = pads
        self.pitches = pitches
        self.loading = loading
        self.recording = recording
        self.metronome = metronome
        self.quantize = quantize
        self.swing = swing
        self.length = length
        self.volumeDb = volumeDb
        self.repeatDivision = repeatDivision
        self.steps = steps
        self.noteCount = noteCount
        self.canUndo = canUndo
        self.sliceSources = sliceSources
        self.lesson = lesson
        self.lessonListen = lessonListen
        self.stats = stats
    }
}

/// Lo que cambia muchas veces por segundo: va aparte y es pequeño.
public struct RemoteMeters: Codable, Sendable, Equatable {
    public var sixteenth: Int
    /// dB enteros, -60...0, uno por pista.
    public var peaksDb: [Int]
    public var masterDb: Int
    /// Carga del hilo de audio del Mac, en %.
    public var load: Int
    /// Pads que han sonado desde los medidores anteriores (máscara de 16 bits), para encenderlos.
    public var drumHits: Int? = nil
    /// Superficie de SCRATCH: dónde va el cabezal, en fracción del clip (0...1).
    public var scratchHead: Double? = nil
    /// MORPHING: dónde va el crossfader (0 = A … 1 = B) mientras dura. nil: sin morphing.
    public var morph: Double? = nil

    public init(sixteenth: Int, peaksDb: [Int], masterDb: Int, load: Int) {
        self.sixteenth = sixteenth
        self.peaksDb = peaksDb
        self.masterDb = masterDb
        self.load = load
    }
}

public enum RemoteCommand: Codable, Sendable, Equatable {
    case launch(track: Int, scene: Int)
    case launchScene(scene: Int)
    case stopTrack(track: Int)
    case stopAll
    case play
    case setBpm(Double)
    case setKey(tonic: Int, minor: Bool)
    case setQuantum(Double)
    case setVolume(track: Int, db: Double)
    case setMute(track: Int, on: Bool)
    case setSolo(track: Int, on: Bool)
    case setMaster(db: Double)
    case openSession(name: String)
    case saveSession
    /// Para lo que venga (efectos): "track/3/delay/mix" = 0.4, por ejemplo.
    case param(target: String, value: Double)
    /// Ordenar todas las columnas por densidad de notas.
    case sortByDensity
    /// Stutter: con el dedo en el pad, la pista repite el trozo en curso de ese clip.
    case stutter(track: Int, scene: Int, on: Bool)
    /// Página PADS: golpe en un pad (velocidad 0...1, semitonos para el modo NOTAS).
    case drumHit(pad: Int, velocity: Double, semis: Int)
    /// Pad mantenido con REPEAT: repite a la división elegida hasta soltar.
    case drumHold(pad: Int, semis: Int, on: Bool)
    /// Pad mantenido con LOOP (`RemoteDrums.holdLoop`).
    case drumLoop(pad: Int, semis: Int, on: Bool)
    /// Superficie de SCRATCH (`ScratchProtocol.swift`).
    case scratch(ScratchCommand)
    /// Modo Autónomo: pedir la lista de sesiones y samples del Mac.
    case syncRequest
    /// Modo Autónomo: un trozo de un fichero de la lista, desde `offset`.
    case fetchFile(path: String, offset: Int)
    /// SELEC: lanzar, parar, variar o un efecto en varias casillas a la vez (`GroupCommand`).
    case group(GroupCommand)
}

/// Lo que el Mac ofrece para copiar al iPad.
public struct SyncManifest: Codable, Sendable, Equatable {
    public struct Session: Codable, Sendable, Equatable {
        public var name: String
        /// El fichero de sesión tal cual (JSON), con las rutas del Mac.
        public var json: String
        public init(name: String, json: String) {
            self.name = name
            self.json = json
        }
    }

    public struct File: Codable, Sendable, Equatable {
        /// Ruta en el Mac: es también el nombre con el que se pide.
        public var path: String
        public var size: Int
        public var modified: Double
        public init(path: String, size: Int, modified: Double) {
            self.path = path
            self.size = size
            self.modified = modified
        }
    }

    public var sessions: [Session]
    public var files: [File]
    /// Bancos de la página PADS: nombre y kit.json (con rutas relativas a su carpeta). Sus
    /// samples van en `files`, con la ruta del Mac (…/LoopGrid/Kits/<banco>/<fichero>).
    public var kits: [Session]? = nil
    public init(sessions: [Session], files: [File], kits: [Session]? = nil) {
        self.sessions = sessions
        self.files = files
        self.kits = kits
    }
}

public struct FileChunk: Codable, Sendable, Equatable {
    public var path: String
    public var offset: Int
    public var total: Int
    public var data: Data
    public init(path: String, offset: Int, total: Int, data: Data) {
        self.path = path
        self.offset = offset
        self.total = total
        self.data = data
    }

    /// Trozos de 256 KB: una línea de JSON de ~350 KB, y se piden de uno en uno.
    public static let size = 256 * 1024
}

public enum RemoteMessage: Codable, Sendable, Equatable {
    case hello(RemoteHello)
    case state(RemoteState)
    case meters(RemoteMeters)
    case command(RemoteCommand)
    /// Medida de latencia: el otro lado devuelve `pong` con el mismo valor.
    case ping(Double)
    case pong(Double)
    case syncManifest(SyncManifest)
    case fileChunk(FileChunk)
    /// Solo al mando de paisajes (iPad 2): la vista «Siguientes» ya calculada (`ScapeRemote.swift`).
    case scapes(RemoteScapeView)
    /// Con el iPad en Autónomo (`LinkProtocol.swift`): a quién maneja el Launch Control, y JUNTOS.
    case launchControl(LCMessage)
    case mirror(MirrorMessage)

    public func encoded() -> Data? {
        guard var data = try? JSONEncoder().encode(self) else { return nil }
        data.append(0x0A)
        return data
    }

    public static func decode(_ line: Data) -> RemoteMessage? {
        try? JSONDecoder().decode(RemoteMessage.self, from: line)
    }
}
