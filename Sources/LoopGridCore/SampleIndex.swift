import AVFoundation
import Foundation

/// What a sample is: drums, bass, vocals… Taken from the track, file or folder name.
public enum SampleRole: String, Codable, CaseIterable, Sendable {
    case bateria, percusion, bajo, voz, teclas, guitarra, sinte, pad, resto, instrumental, instrumento, otro

    public var title: String {
        switch self {
        case .bateria: return "Drums"
        case .percusion: return "Percussion"
        case .bajo: return "Bass"
        case .voz: return "Vocals"
        case .teclas: return "Keys"
        case .guitarra: return "Guitar"
        case .sinte: return "Synth"
        case .pad: return "Pads"
        case .resto: return "Other"
        case .instrumental: return "Instrumental"
        case .instrumento: return "Instruments"
        case .otro: return "Unknown"
        }
    }

    public var percussive: Bool { self == .bateria || self == .percusion }

    /// 0 rhythm, 1 bass, 2 vocals, 3 melodic, 4 mix, 5 unknown.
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

    /// 0 same type, 0.5 same family (or a mix), 1 unrelated.
    public func distance(to other: SampleRole) -> Double {
        if self == other { return 0 }
        if self == .otro || other == .otro { return 0.5 }
        if family == other.family || family == 4 || other.family == 4 { return 0.5 }
        return 1
    }

    /// By words, in priority order (vocals before pad, the rest before pads…).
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

    /// The type some words indicate, or nil.
    public static func from(text: String) -> SampleRole? {
        let t = tokens(text)
        let hits = words.filter { $0.1.contains(where: t.contains) }.map(\.0)
        guard let first = hits.first else { return nil }
        // Drums versus percussion: with kick or "full"/"kit" it is the drum loop.
        if hits.contains(.percusion), hits.contains(.bateria), ["kick", "full", "kit"].contains(where: t.contains) { return .bateria }
        return first
    }

    /// First the track name (the most reliable), then the file and then the folders.
    /// In song grids the song name comes first in the file name and does not count
    /// («song-b Bajo 1» is a bass, not drums).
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

/// What is known about a sample to find similar ones. All from the audio except the type.
public struct SampleFeatures: Codable, Sendable, Equatable {
    /// Path in NFC: Python sessions and Finder write the "í" in different ways.
    public var path: String
    public var size: Int
    public var modified: Double
    public var name: String
    public var role: SampleRole
    /// Song or pack it comes from.
    public var group: String
    /// Track name in the session that uses it, if any does.
    public var track: String?
    public var kind: SampleKind
    public var duration: Double
    public var bpm: Double?
    public var beats: Double?
    /// Key ("Am", "Eb"); `tonal` says whether it is reliable (not for drums or material without harmony).
    public var key: String?
    public var tonal: Bool
    /// Onsets per beat (the density used to sort the columns).
    public var density: Double?
    /// Brightness: centroid of the mean spectrum, in Hz.
    public var centroid: Double
    /// Share of the energy below 150 Hz.
    public var bass: Double
    public var rmsDb: Double
    /// Timbre: mean energy in 13 mel bands (30 Hz to 16 kHz), in dB relative to its mean.
    public var timbre: [Float]
    /// 0...1: how much of what sounds is stable notes (the key detector's chroma).
    public var tonalness: Double
    /// 0...1: spectral flatness (noise and cymbals high, clean notes low), mean per segment.
    public var flatness: Double
    /// The five fingerprints (rhythm, timbre, harmony, dynamics, exact): ~330 bytes. See `Fingerprints`.
    public var fp: Fingerprints? = nil

    public var musicalKey: MusicalKey? { key.flatMap(MusicalKey.parse) }
}

/// A file that must be in the index and the track that uses it (to know its type).
public struct SampleSource: Sendable, Equatable {
    public var path: String
    public var track: String?
    /// Session it comes from (without « (vN)»): on the iPad all samples go into the same folder and
    /// this is the only thing that says which song they are from.
    public var session: String?
    public init(path: String, track: String? = nil, session: String? = nil) {
        self.path = path.precomposedStringWithCanonicalMapping
        self.track = track
        self.session = session
    }
}

/// Similarity index: one `SampleFeatures` per sample of the sessions and grids.
/// Saved as JSON and updated only with what is new or changed (path, size and date).
public struct SampleIndex: Codable, Sendable {
    /// Bumped if the way of measuring changes: then all is recomputed. 2: with fingerprints (`Fingerprints`).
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
        guard let data = try? Data(contentsOf: url), var index = try? JSONDecoder().decode(SampleIndex.self, from: data),
              index.version == currentVersion else { return SampleIndex() }
        #if os(iOS)
        let home = NSHomeDirectory()
        for i in index.entries.indices { index.entries[i].path = rebased(index.entries[i].path, home: home) }
        #endif
        return index
    }

    /// iOS moves the app folder when updating it («…/Data/Application/<id>/…»): the same path
    /// in the current folder. Without this, after each version preview failed and all was measured again.
    public static func rebased(_ path: String, home: String) -> String {
        let mark = "/Data/Application/"
        guard let h = home.range(of: mark), let p = path.range(of: mark),
              let id = path[p.upperBound...].firstIndex(of: "/") else { return path }
        let current = home[h.upperBound...].prefix { $0 != "/" }
        return (home[..<h.upperBound] + current + path[id...]).precomposedStringWithCanonicalMapping
    }

    public func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }

    /// «night-drive» for …/Canciones/night-drive_v1/…: song grids go in `<canción>_vN` folders.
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

    /// Without the fingerprint the iPad adds when copying it («night-drive Bajo 1 [3fa2…]»).
    static func displayName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: #" \[[0-9a-f]{24}\]$"#, with: "", options: .regularExpression)
    }

    // MARK: - What gets indexed

    /// The cells of each session (with their track name) and all the audio in the folders.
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

    // MARK: - Updating

    public struct UpdateReport: Codable, Sendable {
        public var total = 0
        /// Unchanged: not read again.
        public var kept = 0
        public var computed = 0
        public var removed = 0
        public var failed = 0
        /// Time ran out: left for next time.
        public var pending = 0
        public var seconds = 0.0
        public var errors: [String] = []
    }

    static func stat(_ path: String) -> (size: Int, modified: Double)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return ((a[.size] as? NSNumber)?.intValue ?? 0, ((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0).rounded())
    }

    /// It is on this device (in iCloud it may be only in the cloud: not read or suggested).
    public static func isLocal(_ path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        #if os(iOS)
        let url = URL(fileURLWithPath: path)
        if let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           v.isUbiquitousItem == true, v.ubiquitousItemDownloadingStatus != .current { return false }
        #endif
        return true
    }

    /// Measures new or changed files, drops those gone and keeps the rest. With `deadline`, whatever
    /// there is no time to measure stays pending (left out) and is measured next time.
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
                // Without reading the audio: the type can change if the track name changes.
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
        // Round-robin: each thread takes the next one left.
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
        // In source order: the index comes out the same on every pass.
        index.entries = sources.compactMap { keep[$0.path] ?? computed[$0.path] }
        report.seconds = Date().timeIntervalSince(t0)
        trace("similar", "index up to date", ["total": report.total, "kept": report.kept, "computed": report.computed,
                                           "removed": report.removed, "failed": report.failed, "pending": report.pending,
                                           "seconds": report.seconds])
        return (index, report)
    }
}

/// Measures a sample: the usual analysis (tempo, key, density) and the mean spectrum.
public enum FeatureExtractor {
    /// For long files the beginning is enough.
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

    /// The same from audio in memory (the tests and already loaded clips).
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

    /// Mean spectrum in mel bands, centroid, low end and level.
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
            // Flatness only in segments with some signal.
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
        // 13 triangular bands on the mel scale.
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
            // Low bands narrower than a bin: at least the bin nearest the center.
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
