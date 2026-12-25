import AVFoundation
import Foundation

/// Qué es un sample: batería, bajo, voz… Sale del nombre de la pista, del fichero o de la carpeta.
public enum SampleRole: String, Codable, CaseIterable, Sendable {
    case bateria, percusion, bajo, voz, teclas, guitarra, sinte, pad, resto, instrumental, instrumento, otro

    public var title: String {
        switch self {
        case .bateria: return "Batería"
        case .percusion: return "Percusión"
        case .bajo: return "Bajo"
        case .voz: return "Voz"
        case .teclas: return "Teclas"
        case .guitarra: return "Guitarra"
        case .sinte: return "Sinte"
        case .pad: return "Pads"
        case .resto: return "Resto"
        case .instrumental: return "Instrumental"
        case .instrumento: return "Instrumentos"
        case .otro: return "Otro"
        }
    }

    public var percussive: Bool { self == .bateria || self == .percusion }

    /// 0 ritmo, 1 bajo, 2 voz, 3 melódico, 4 mezcla, 5 sin saber.
    var family: Int {
        switch self {
        case .bateria, .percusion: return 0
        case .bajo: return 1
        case .voz: return 2
        case .teclas, .guitarra, .sinte, .pad, .resto, .instrumento: return 3
        case .instrumental: return 4
        case .otro: return 5
        }
    }

    /// 0 mismo tipo, 0,5 de la misma familia (o una mezcla), 1 nada que ver.
    public func distance(to other: SampleRole) -> Double {
        if self == other { return 0 }
        if self == .otro || other == .otro { return 0.5 }
        if family == other.family || family == 4 || other.family == 4 { return 0.5 }
        return 1
    }

    /// Por palabras, en orden de prioridad (la voz antes que el pad, el resto antes que los pads…).
    static let words: [(SampleRole, [String])] = [
        (.voz, ["voz", "voces", "vocal", "vocals", "vox", "voice", "choir", "coro", "acapella", "adlib", "chant"]),
        (.instrumental, ["instrumental"]),
        (.percusion, ["percusion", "perc", "percussion", "top", "tops", "hat", "hats", "hihat", "shaker", "conga", "congas",
                      "bongo", "bongos", "clap", "tom", "toms", "ride", "cymbal", "tambourine", "cowbell"]),
        (.bateria, ["bateria", "baterias", "drum", "drums", "beat", "beats", "break", "breaks", "breakbeat", "kit", "groove",
                    "drumloop", "kick"]),
        (.bajo, ["bajo", "bajos", "bass", "sub", "808", "bassline"]),
        (.teclas, ["teclas", "keys", "piano", "rhodes", "wurly", "wurlitzer", "organ", "organo", "epiano", "clav"]),
        (.guitarra, ["guitarra", "guitarras", "guitar", "guitars", "gtr"]),
        (.sinte, ["sinte", "sintes", "synth", "synths", "lead", "arp", "pluck", "stab", "acid"]),
        (.resto, ["resto", "other"]),
        (.pad, ["pad", "pads", "atmos", "atmosphere", "ambient", "drone", "texture", "strings", "swell"]),
        (.instrumento, ["instrumentos", "instrument", "flute", "sax", "trumpet", "horn", "violin", "banjo", "harp", "mallet",
                        "glock", "marimba", "cello", "kalimba", "sitar", "bouzouki", "mandolin"]),
    ]

    static func tokens(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return Set(folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    /// El tipo que dicen unas palabras, o nil.
    public static func from(text: String) -> SampleRole? {
        let t = tokens(text)
        let hits = words.filter { $0.1.contains(where: t.contains) }.map(\.0)
        guard let first = hits.first else { return nil }
        // Batería frente a percusión: con bombo o "full"/"kit" es el loop de batería.
        if hits.contains(.percusion), hits.contains(.bateria), ["kick", "full", "kit"].contains(where: t.contains) { return .bateria }
        return first
    }

    /// Primero el nombre de la pista (lo más fiable), luego el fichero y luego las carpetas.
    /// En las parrillas de canciones el nombre de la canción va delante del fichero y no cuenta
    /// («song-b Bajo 1» es un bajo, no una batería).
    public static func guess(track: String?, path: String) -> SampleRole {
        if let track, let r = from(text: track) { return r }
        let url = URL(fileURLWithPath: path)
        var name = url.deletingPathExtension().lastPathComponent
        let song = SampleIndex.songName(url)
        if let song, name.lowercased().hasPrefix(song.lowercased()) { name = String(name.dropFirst(song.count)) }
        if let r = from(text: name) { return r }
        let dirs = url.deletingLastPathComponent().pathComponents.suffix(4)
            .filter { $0.range(of: #"_v\d+$"#, options: .regularExpression) == nil }
        return from(text: dirs.joined(separator: " ")) ?? .otro
    }
}

/// Lo que se sabe de un sample para buscar otros parecidos. Todo sale del audio salvo el tipo.
public struct SampleFeatures: Codable, Sendable, Equatable {
    /// Ruta en NFC: las sesiones de Python y el Finder escriben la "í" de formas distintas.
    public var path: String
    public var size: Int
    public var modified: Double
    public var name: String
    public var role: SampleRole
    /// Canción o pack de donde sale.
    public var group: String
    /// Nombre de la pista en la sesión que lo usa, si lo usa alguna.
    public var track: String?
    public var kind: SampleKind
    public var duration: Double
    public var bpm: Double?
    public var beats: Double?
    /// Tonalidad ("Am", "Eb"); `tonal` dice si es fiable (no en batería ni en material sin armonía).
    public var key: String?
    public var tonal: Bool
    /// Ataques por tiempo (la densidad con la que se ordenan las columnas).
    public var density: Double?
    /// Brillo: centroide del espectro medio, en Hz.
    public var centroid: Double
    /// Parte de la energía por debajo de 150 Hz.
    public var bass: Double
    public var rmsDb: Double
    /// Timbre: energía media en 13 bandas mel (30 Hz a 16 kHz), en dB respecto a su media.
    public var timbre: [Float]
    /// 0...1: cuánto de lo que suena son notas estables (el croma del detector de tonalidad).
    public var tonalness: Double
    /// 0...1: planitud del espectro (ruido y platos arriba, notas limpias abajo), media por tramo.
    public var flatness: Double
    /// Las cinco huellas (ritmo, timbre, armonía, dinámica, exacta): ~330 bytes. Ver `Fingerprints`.
    public var fp: Fingerprints? = nil

    public var musicalKey: MusicalKey? { key.flatMap(MusicalKey.parse) }
}

/// Un fichero que hay que tener en el índice y la pista que lo usa (para saber su tipo).
public struct SampleSource: Sendable, Equatable {
    public var path: String
    public var track: String?
    /// Sesión de donde sale (sin « (vN)»): en el iPad los samples van todos a la misma carpeta y
    /// es lo único que dice de qué canción son.
    public var session: String?
    public init(path: String, track: String? = nil, session: String? = nil) {
        self.path = path.precomposedStringWithCanonicalMapping
        self.track = track
        self.session = session
    }
}

/// Índice de parecidos: un `SampleFeatures` por sample de las sesiones y de las parrillas.
/// Se guarda en JSON y se pone al día solo con lo nuevo o cambiado (ruta, tamaño y fecha).
public struct SampleIndex: Codable, Sendable {
    /// Sube si cambia cómo se mide: entonces se recalcula todo. 2: con huellas (`Fingerprints`).
    public static let currentVersion = 1 + Fingerprints.version
    public var version = SampleIndex.currentVersion
    public var updated: Double = 0
    public var entries: [SampleFeatures] = []

    public init() {}

    public static var defaultURL: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LoopGrid/similares.json")
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("similares.json")
        #endif
    }

    public static func load(_ url: URL) -> SampleIndex {
        guard let data = try? Data(contentsOf: url), let index = try? JSONDecoder().decode(SampleIndex.self, from: data),
              index.version == currentVersion else { return SampleIndex() }
        return index
    }

    public func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }

    /// «night-drive» para …/Canciones/night-drive_v1/…: las parrillas de canciones van en carpetas `<canción>_vN`.
    static func songName(_ url: URL) -> String? {
        let folder = url.deletingLastPathComponent().lastPathComponent
        guard let r = folder.range(of: #"_v\d+$"#, options: .regularExpression) else { return nil }
        return String(folder[..<r.lowerBound])
    }

    static func group(_ url: URL, session: String? = nil) -> String {
        if let song = songName(url) { return song }
        if let session, url.deletingLastPathComponent().lastPathComponent == "Samples" { return session }
        return LibraryPicker.pack(of: url)
    }

    /// Sin la huella que le pone el iPad al copiarlo («night-drive Bajo 1 [3fa2…]»).
    static func displayName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: #" \[[0-9a-f]{24}\]$"#, with: "", options: .regularExpression)
    }

    // MARK: - Qué se indexa

    /// Las casillas de cada sesión (con el nombre de su pista) y todo el audio de las carpetas.
    public static func sources(sessionDirs: [URL], folders: [URL]) -> [SampleSource] {
        var out: [String: SampleSource] = [:]
        var order: [String] = []
        func add(_ s: SampleSource) {
            if let old = out[s.path] {
                if old.track == nil, s.track != nil { out[s.path] = s }
                return
            }
            out[s.path] = s
            order.append(s.path)
        }
        let fm = FileManager.default
        for dir in sessionDirs {
            let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for url in files {
                guard let data = try? Data(contentsOf: url),
                      let file = try? JSONDecoder().decode(SessionController.File.self, from: data) else { continue }
                for slot in file.slots.sorted(by: { ($0.track, $0.scene) < ($1.track, $1.scene) }) {
                    let name = slot.track < file.tracks.count ? file.tracks[slot.track].name : nil
                    let session = url.deletingPathExtension().lastPathComponent
                        .replacingOccurrences(of: #" \(v\d+\)$"#, with: "", options: .regularExpression)
                    add(SampleSource(path: slot.path, track: name, session: session))
                }
            }
        }
        for folder in folders {
            guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var found: [String] = []
            for case let url as URL in walker where AudioIO.supportedExtensions.contains(url.pathExtension.lowercased()) {
                found.append(url.path)
            }
            for p in found.sorted() { add(SampleSource(path: p)) }
        }
        return order.compactMap { out[$0] }
    }

    // MARK: - Puesta al día

    public struct UpdateReport: Codable, Sendable {
        public var total = 0
        /// Sin cambios: no se ha vuelto a leer.
        public var kept = 0
        public var computed = 0
        public var removed = 0
        public var failed = 0
        /// Se acabó el tiempo: quedan para la próxima vez.
        public var pending = 0
        public var seconds = 0.0
        public var errors: [String] = []
    }

    static func stat(_ path: String) -> (size: Int, modified: Double)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return ((a[.size] as? NSNumber)?.intValue ?? 0, ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
    }

    /// Está en este aparato (en iCloud puede estar solo en la nube: no se lee ni se sugiere).
    public static func isLocal(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        #if os(iOS)
        let url = URL(fileURLWithPath: path)
        if let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           v.isUbiquitousItem == true, v.ubiquitousItemDownloadingStatus != .current { return false }
        #endif
        return true
    }

    /// Mide lo nuevo o cambiado, quita lo que ya no está y deja lo demás. Con `deadline`, lo que
    /// no da tiempo a medir queda pendiente (no entra) y se mide la próxima vez.
    public static func update(_ old: SampleIndex, sources: [SampleSource], workers: Int = 1, deadline: Date? = nil,
                              progress: ((Int, Int) -> Void)? = nil) -> (SampleIndex, UpdateReport) {
        let t0 = Date()
        var report = UpdateReport()
        report.total = sources.count
        let previous = Dictionary(old.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var keep: [String: SampleFeatures] = [:]
        var todo: [SampleSource] = []
        for s in sources {
            guard let st = stat(s.path), isLocal(s.path) else { continue }
            if var e = previous[s.path], e.size == st.size, e.modified == st.modified {
                // Sin leer el audio: el tipo puede cambiar si cambia el nombre de la pista.
                e.track = s.track
                e.role = SampleRole.guess(track: s.track, path: s.path)
                e.group = group(URL(fileURLWithPath: s.path), session: s.session)
                keep[s.path] = e
            } else {
                todo.append(s)
            }
        }
        report.kept = keep.count
        let wanted = Set(sources.map(\.path))
        report.removed = previous.keys.filter { !wanted.contains($0) || keep[$0] == nil && stat($0) == nil }.count

        let lock = NSLock()
        var computed: [String: SampleFeatures] = [:]
        var done = 0
        let n = max(1, workers)
        // Reparto por turnos: cada hilo coge el siguiente que quede.
        var nextIndex = 0
        DispatchQueue.concurrentPerform(iterations: n) { _ in
            while true {
                lock.lock()
                let i = nextIndex
                nextIndex += 1
                lock.unlock()
                guard i < todo.count else { return }
                if let deadline, Date() > deadline { continue }
                let s = todo[i]
                do {
                    let f = try FeatureExtractor.extract(s)
                    lock.lock()
                    computed[s.path] = f
                    done += 1
                    let d = done
                    lock.unlock()
                    progress?(d, todo.count)
                } catch {
                    lock.lock()
                    report.failed += 1
                    if report.errors.count < 20 { report.errors.append("\((s.path as NSString).lastPathComponent): \(error)") }
                    lock.unlock()
                }
            }
        }
        report.computed = computed.count
        report.pending = todo.count - computed.count - report.failed

        var index = SampleIndex()
        index.updated = Date().timeIntervalSince1970
        // En el orden de las fuentes: el índice sale igual en cada pasada.
        index.entries = sources.compactMap { keep[$0.path] ?? computed[$0.path] }
        report.seconds = Date().timeIntervalSince(t0)
        trace("similar", "índice al día", ["total": report.total, "kept": report.kept, "computed": report.computed,
                                           "removed": report.removed, "failed": report.failed, "pending": report.pending,
                                           "seconds": report.seconds])
        return (index, report)
    }
}

/// Mide un sample: el análisis de siempre (tempo, tonalidad, densidad) y el espectro medio.
public enum FeatureExtractor {
    /// De ficheros largos basta con el principio.
    public static let maxSeconds = 45.0
    public static let bands = 13

    public static func extract(_ source: SampleSource) throws -> SampleFeatures {
        let url = URL(fileURLWithPath: source.path)
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(min(Double(file.length), maxSeconds * format.sampleRate))
        guard frames > 0 else { throw AudioIOError.empty }
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw AudioIOError.cannotAllocate }
        try file.read(into: pcm, frameCount: frames)
        let buffer = AudioIO.fromPCM(pcm)
        let st = SampleIndex.stat(source.path) ?? (0, 0)
        var f = features(buffer, name: url.lastPathComponent, path: source.path, track: source.track)
        f.group = SampleIndex.group(url, session: source.session)
        f.size = st.size
        f.modified = st.modified
        f.duration = Double(file.length) / format.sampleRate
        return f
    }

    /// Lo mismo desde audio en memoria (las pruebas y los clips ya cargados).
    public static func features(_ buffer: StereoBuffer, name: String, path: String, track: String?) -> SampleFeatures {
        let analysis = Analyzer.analyze(buffer, name: name)
        let mono = buffer.mono
        let spec = spectrum(mono, sampleRate: buffer.sampleRate)
        let role = SampleRole.guess(track: track, path: path)
        var key: String?
        var tonal = false
        if let k = analysis.key {
            key = k.key.short
            tonal = k.confidence != "baja" && !role.percussive
        }
        var bpm: Double?, beats: Double?
        if let t = analysis.tempo {
            bpm = t.bpm
            beats = t.beats.map(Double.init) ?? buffer.duration * t.bpm / 60
        }
        let url = URL(fileURLWithPath: path)
        return SampleFeatures(path: path.precomposedStringWithCanonicalMapping, size: 0, modified: 0,
                              name: SampleIndex.displayName(url), role: role,
                              group: SampleIndex.group(url), track: track, kind: analysis.kind, duration: buffer.duration,
                              bpm: bpm, beats: beats, key: key, tonal: tonal, density: analysis.onsetsPerBeat,
                              centroid: spec.centroid, bass: spec.bass, rmsDb: spec.rmsDb, timbre: spec.timbre,
                              tonalness: analysis.key?.tonalness ?? 0, flatness: spec.flatness,
                              fp: Fingerprints.compute(mono, sampleRate: buffer.sampleRate, bpm: bpm, beats: beats))
    }

    static func mel(_ hz: Double) -> Double { 2595 * log10(1 + hz / 700) }
    static func hz(_ mel: Double) -> Double { 700 * (pow(10, mel / 2595) - 1) }

    /// Espectro medio en bandas mel, centroide, graves y nivel.
    static func spectrum(_ mono: [Float], sampleRate sr: Double) -> (timbre: [Float], centroid: Double, bass: Double, rmsDb: Double, flatness: Double) {
        let size = sr > 30_000 ? 4096 : 2048
        let hop = size / 2
        let fft = RealFFT(size: size)
        let half = size / 2
        var power = [Double](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        var frames = 0
        var offset = 0
        var flatSum = 0.0, flatFrames = 0
        repeat {
            fft.magnitudes(mono, offset: offset, into: &mags)
            var logSum = 0.0, linSum = 0.0
            for i in 0..<half {
                let p = Double(mags[i]) * Double(mags[i])
                power[i] += p
                if i > 0 { logSum += log(p + 1e-12); linSum += p }
            }
            // Planitud solo en tramos con algo de señal.
            if linSum / Double(half) > 1e-8 {
                flatSum += exp(logSum / Double(half - 1)) / (linSum / Double(half - 1))
                flatFrames += 1
            }
            frames += 1
            offset += hop
        } while offset + hop < mono.count
        let binHz = sr / Double(size)
        var total = 0.0, weighted = 0.0, low = 0.0
        for i in 1..<half {
            let f = Double(i) * binHz
            total += power[i]
            weighted += power[i] * f
            if f < 150 { low += power[i] }
        }
        // 13 bandas triangulares en escala mel.
        let top = min(16_000, sr / 2 * 0.95)
        let lo = mel(30), hi = mel(top)
        let edges = (0..<(bands + 2)).map { hz(lo + (hi - lo) * Double($0) / Double(bands + 1)) }
        var energy = [Double](repeating: 0, count: bands)
        for b in 0..<bands {
            let (a, c, z) = (edges[b], edges[b + 1], edges[b + 2])
            var e = 0.0
            var i = max(1, Int(a / binHz))
            while i < half, Double(i) * binHz <= z {
                let f = Double(i) * binHz
                let w = f <= c ? (f - a) / max(c - a, 1e-9) : (z - f) / max(z - c, 1e-9)
                if w > 0 { e += w * power[i] }
                i += 1
            }
            // Bandas bajas más estrechas que un bin: al menos el bin más cercano al centro.
            if e == 0 { e = power[min(half - 1, max(1, Int((c / binHz).rounded())))] * 0.5 }
            energy[b] = e / Double(max(1, frames))
        }
        let db = energy.map { 10 * log10($0 + 1e-12) }
        let mean = db.reduce(0, +) / Double(bands)
        let timbre = db.map { Float((($0 - mean) * 10).rounded() / 10) }
        let rms = DSP.rms(mono[...])
        return (timbre, total > 0 ? weighted / total : 0, total > 0 ? low / total : 0, 20 * log10(Double(rms) + 1e-9),
                flatFrames > 0 ? flatSum / Double(flatFrames) : 0)
    }
}
