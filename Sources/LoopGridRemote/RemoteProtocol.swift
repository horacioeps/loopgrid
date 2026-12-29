import Foundation

/// Protocol between LoopGrid (Mac) and LoopGrid Pad (iPad).
///
/// JSON, one message per line, over TCP on the local network; the Mac advertises over Bonjour.
/// The iPad sends commands (the same things you can do with the mouse) and the Mac returns
/// the full state when it changes and the meters 15 times per second.
///
/// Designed to grow without breaking: `param` is a generic command (target + value) for
/// effects, and `Hello.mode` distinguishes Remote mode ("control") from Standalone
/// ("standalone"). In Standalone, the iPad only uses the Mac to copy sessions and samples:
/// `syncRequest` → `syncManifest`, and then `fetchFile` → `fileChunk` piece by piece.
public enum RemoteProtocol {
    public static let serviceType = "_loopgrid._tcp"
    public static let version = 1
    public static let defaultPort: UInt16 = 47_820
}

public struct RemoteHello: Codable, Sendable, Equatable {
    public var version: Int
    /// "mac" or "pad"
    public var role: String
    public var name: String
    /// "control" (the Mac plays, the iPad controls) or "standalone" (the iPad plays on its own).
    public var mode: String
    /// For CONNECTIONS: «LoopGrid Pad 0.9.6 (25)», «iPadOS 18.5» and «iPad13,4». Old apps don't send it.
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

/// Everything the iPad needs to draw the grid and the mixer.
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
    /// [track][scene]
    public var slots: [[Slot]]
    /// Names of the saved sessions, to open them from the iPad.
    public var sessions: [String]
    /// [track][slot]: effect (EffectKind.rawValue: 0 none, 1 filter, 2 delay, 3 reverb,
    /// 4 distortion, 5 chorus) and knob 0...1. Changed with `param("fx/<pista>/<hueco>/kind|amount")`.
    public var effects: [[Effect]]? = nil
    /// The pair chosen for each track's 2D surface (`param("fx/<track>/xy")`, `FXPad`). nil: an older Mac.
    public var fxPads: [FXPad?]? = nil
    /// Length of the stutter slice, in beats (`param("stutter/div")`).
    public var stutterDivision: Double? = nil
    /// What a held pad does with STUTTER (`PerformCatalog`, `param("perform/mode")`).
    public var performMode: Int? = nil
    /// Columns always sorted by density (`param("session/autosort")`).
    public var autoSort: Bool? = nil
    /// The scale the clips move through, and the sequence playing on each track («1-1-3-4»).
    public var scale: String? = nil
    public var sequences: [String?]? = nil
    /// PADS page (finger drumming). No value: an older Mac, without pads.
    public var drums: RemoteDrums? = nil
    /// SCRATCH surface open: the chosen clip (`ScratchCommand`).
    public var scratch: RemoteScratch? = nil
    /// AUTO (live auto improv). No value: an older Mac, without AUTO.
    public var auto: RemoteAuto? = nil
    /// “What next?”: ways to carry on (`RemoteSuggestions`). No value: an older Mac.
    public var suggestions: RemoteSuggestions? = nil
    /// LANDSCAPES: what has played and the transitions with their score (`RemoteLandscapes`). No value: an older Mac.
    public var landscapes: RemoteLandscapes? = nil
    /// The latest from “Swap for a different one” (`param("dupes/replace/<pista>/<escena>")`): what was
    /// put in or why not. No value: nothing to say (or an older Mac).
    public var dupesNotice: String? = nil
    /// Filters, parts, sequences and where each clip is (`RemoteGrid`). No value: an older Mac.
    public var grid: RemoteGrid? = nil
    /// Columns that come out of the headphones (`param("phones/t")`) and the clip heard only there, [track, scene]
    /// (`param("clip/t/s/listen")`).
    public var phones: [Bool]? = nil
    public var listening: [Int]? = nil
    /// Why the last clone could not be made.
    public var cloneNotice: String? = nil

    public struct Effect: Codable, Sendable, Equatable {
        public var kind: Int
        public var amount: Double
        /// Bypassed without losing the knob (`param("fx/<pista>/<hueco>/on")`). No value: on.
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
        /// Queued scene; -1 if what is queued is stopping the track.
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
        /// Waveform: 48 peaks from 0 to 255, in base64 (64 characters).
        public var wave: String?
        /// Near duplicate of an earlier clip in the same column: its scene and the similarity in %.
        /// No value: different (or an older Mac, which doesn't measure it).
        public var nearDuplicateOf: Int? = nil
        public var nearDuplicatePct: Int? = nil
        /// Degrees it is shifted within the scale (nil: in place) and part of the song it comes from.
        public var degree: Int? = nil
        public var part: String? = nil
        /// Clones of the clip: their labels (the real one first) and which one plays (`param("clip/t/s/variant")`).
        public var variants: [String]? = nil
        public var variant: Int? = nil
        /// Whoever plays can make its clones (`param("clip/t/s/clone")`): "can" or "busy".
        public var clone: String? = nil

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

/// The PADS page: kit, recorded pattern, quantization and lesson. Hits go through
/// `drumHit`/`drumHold`; the rest through `param("drums/…")` (see `RemoteAdapter`).
public struct RemoteDrums: Codable, Sendable, Equatable {
    /// Available kits (the first one, “Synthetic”, needs no files).
    public var kits: [String]
    /// Loaded kit; «Slices: <clip>» if they are the slices of a clip from the grid.
    public var kit: String
    /// 16 pad names ("" = empty). 0 is the bottom left one.
    public var pads: [String]
    /// Pitch of each pad in MIDI (with decimals), or -1 if it has no clear one. For NOTES mode.
    public var pitches: [Double]
    public var loading: Bool
    public var recording: Bool
    public var metronome: Bool
    /// While recording, in beats (0 = free).
    public var quantize: Double
    /// 0...1: how much the even sixteenth notes are delayed (1 = triplet).
    public var swing: Double
    /// Pattern length, in beats.
    public var length: Double
    public var volumeDb: Double
    public var repeatDivision: Double
    /// LOOP: holding a pad repeats all of it. nil: the one playing is older and doesn't know.
    public var holdLoop: Bool?
    /// For each sixteenth of the pattern, the pads that sound (16-bit mask).
    public var steps: [Int]
    public var noteCount: Int
    public var canUndo: Bool
    /// Grid clips that can be sliced across the 16 pads: "track,scene" → name.
    public var sliceSources: [SliceSource]
    /// Lesson in progress (`DrumCatalog.lessons`) and whether the demo is playing.
    public var lesson: Int?
    public var lessonListen: Bool
    public var stats: LessonStats?
    /// Slices by onsets and armed clip (`DrumRemoteExtras.swift`). No value: an older Mac.
    public var slices: RemoteSlices? = nil
    /// Lesson tempo, judged hits (note rain) and progress by day.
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
        /// Hits that land on a note of the lesson (less than 120 ms off).
        public var hits = 0
        /// Less than 20 ms off.
        public var perfect = 0
        public var early = 0
        public var late = 0
        /// Hits that weren't expected (another pad or no note nearby).
        public var extra = 0
        /// Notes of the lesson that went by without a hit.
        public var missed = 0
        /// Signed average of the correct hits (negative = early), in ms.
        public var meanMs = 0.0
        /// Consecutive correct hits with no misses or extras.
        public var streak = 0
        public var best = 0
        public init() {}

        /// 0...100: correct hits over what was expected plus the extras.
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

/// What changes many times a second: it goes separately and is small.
public struct RemoteMeters: Codable, Sendable, Equatable {
    public var sixteenth: Int
    /// Whole dB, -60...0, one per track.
    public var peaksDb: [Int]
    public var masterDb: Int
    /// Load of the Mac's audio thread, in %.
    public var load: Int
    /// Pads that have sounded since the previous meters (16-bit mask), to light them up.
    public var drumHits: Int? = nil
    /// SCRATCH surface: where the playhead is, as a fraction of the clip (0...1).
    public var scratchHead: Double? = nil
    /// MORPHING: where the crossfader is (0 = A … 1 = B) while it lasts. nil: no morphing.
    public var morph: Double? = nil
    /// Exact time of the music, for the progress bar of the clips.
    public var beat: Double? = nil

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
    /// For whatever comes (effects): "track/3/delay/mix" = 0.4, for example.
    case param(target: String, value: Double)
    /// Sort all the columns by note density.
    case sortByDensity
    /// Stutter: with a finger on the pad, the track repeats the current slice of that clip.
    case stutter(track: Int, scene: Int, on: Bool)
    /// PADS page: hit on a pad (velocity 0...1, semitones for NOTES mode).
    case drumHit(pad: Int, velocity: Double, semis: Int)
    /// Pad held with REPEAT: repeats at the chosen division until released.
    case drumHold(pad: Int, semis: Int, on: Bool)
    /// Pad held with LOOP (`RemoteDrums.holdLoop`).
    case drumLoop(pad: Int, semis: Int, on: Bool)
    /// SCRATCH surface (`ScratchProtocol.swift`).
    case scratch(ScratchCommand)
    /// Standalone mode: ask for the list of the Mac's sessions and samples.
    case syncRequest
    /// Standalone mode: a slice of a file from the list, starting at `offset`.
    case fetchFile(path: String, offset: Int)
    /// SELECT: launch, stop, vary or an effect on several cells at once (`GroupCommand`).
    case group(GroupCommand)
}

/// What the Mac offers to copy to the iPad.
public struct SyncManifest: Codable, Sendable, Equatable {
    public struct Session: Codable, Sendable, Equatable {
        public var name: String
        /// The session file as is (JSON), with the Mac's paths.
        public var json: String
        public init(name: String, json: String) {
            self.name = name
            self.json = json
        }
    }

    public struct File: Codable, Sendable, Equatable {
        /// Path on the Mac: it is also the name used to request it.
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
    /// Kits of the PADS page: name and kit.json (with paths relative to its folder). Their
    /// samples go in `files`, with the Mac path (…/LoopGrid/Kits/<banco>/<fichero>).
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

    /// 256 KB chunks: one line of JSON of ~350 KB, and they are requested one by one.
    public static let size = 256 * 1024
}

public enum RemoteMessage: Codable, Sendable, Equatable {
    case hello(RemoteHello)
    case state(RemoteState)
    case meters(RemoteMeters)
    case command(RemoteCommand)
    /// Latency measurement: the other side returns `pong` with the same value.
    case ping(Double)
    case pong(Double)
    case syncManifest(SyncManifest)
    case fileChunk(FileChunk)
    /// Only to the landscapes remote (iPad 2): the “Next” view already computed (`ScapeRemote.swift`).
    case scapes(RemoteScapeView)
    /// With the iPad in Standalone (`LinkProtocol.swift`): who the Launch Control drives, and TOGETHER.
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
