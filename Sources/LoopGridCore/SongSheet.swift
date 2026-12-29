import Foundation
import LoopGridRemote

/// The sheet of a song: when it was processed, with what, and from which second of the original each clip
/// comes. Read from the `informe.json` that `song_grid.py` leaves next to the clips.
public struct SongSheet: Sendable, Equatable {
    public struct Clip: Sendable, Equatable, Identifiable {
        public var file: String
        /// nil: not noted.
        public var bars: Double?
        /// Second of the original it starts at (nil: it does not come from there).
        public var start: Double?
        public var section: String?
        /// How it was made, if it is not a straight cut.
        public var made: String?
        /// How well the loop closes, 0-1.
        public var quality: Double?
        public var id: String { file }
    }

    public struct Column: Sendable, Equatable, Identifiable {
        public var name: String
        /// From the song or from the sound library.
        public var fromSong: Bool
        public var source: String
        public var clips: [Clip]
        public var id: String { name }
    }

    public struct Section: Sendable, Equatable {
        public var name: String
        public var start: Double
        public var end: Double
    }

    public var folder: URL
    public var label: String
    public var version: String
    public var song: String
    public var date: Date?
    public var engine: String
    public var bpm: Double?
    public var key: String?
    public var keyConfidence: Double?
    public var duration: Double?
    public var sections: [Section] = []
    public var columns: [Column] = []
    /// Where the audio came from and under which license, if it was noted (`origin`).
    public var origin: [(String, String)] = []

    public static func == (a: SongSheet, b: SongSheet) -> Bool { a.folder == b.folder && a.date == b.date }

    /// The seconds of the original a clip covers.
    public func span(_ c: Clip) -> ClosedRange<Double>? {
        guard let s = c.start, let bars = c.bars, let bpm, bpm > 0 else { return nil }
        return s...(s + bars * 240 / bpm)
    }

    private struct Report: Decodable {
        struct Loop: Decodable { var file: String?; var beats: Double?; var t0: Double?; var made: String?; var loop: Double? }
        struct Column: Decodable {
            var name: String
            var source: String?
            var loops: [Loop]
            enum Keys: String, CodingKey { case name, source, loops }
            init(from d: Decoder) throws {
                let c = try d.container(keyedBy: Keys.self)
                name = try c.decode(String.self, forKey: .name)
                source = try? c.decode(String.self, forKey: .source)
                // Those from the sound library are noted by name only.
                loops = (try? c.decode([Loop].self, forKey: .loops))
                    ?? (try? c.decode([String].self, forKey: .loops))?.map { Loop(file: $0) } ?? []
            }
        }
        var song: String?
        var label: String?
        var version: String?
        var motor: String?
        var made: String?
        var bpm: Double?
        var key: String?
        var key_confidence: Double?
        var columns: Columns?
        var origin: [String: String?]?
    }

    /// Mashups note their columns as text: those have no sheet of clips.
    private struct Columns: Decodable {
        var list: [Report.Column]
        init(from d: Decoder) throws { list = (try? d.singleValueContainer().decode([Report.Column].self)) ?? [] }
    }

    private struct Structure: Decodable {
        struct Part: Decodable { var name: String; var start: Double; var end: Double }
        var duration: Double?
        var sections: [Part]?
        var clips: [String: String]?
    }

    static let engines = ["sw": "BS-RoFormer SW", "demucs": "Demucs (htdemucs_6s)", "6s": "Demucs (htdemucs_6s)"]
    public static func read(_ folder: URL) -> SongSheet? {
        let url = folder.appendingPathComponent("informe.json")
        guard let d = try? Data(contentsOf: url), let r = try? JSONDecoder().decode(Report.self, from: d) else { return nil }
        let st = (try? Data(contentsOf: folder.appendingPathComponent("estructura.json"))).flatMap { try? JSONDecoder().decode(Structure.self, from: $0) }
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var s = SongSheet(folder: folder, label: r.label ?? folder.lastPathComponent, version: r.version ?? "", song: r.song ?? "",
                          date: r.made.flatMap(f.date) ?? modified, engine: r.motor.map { engines[$0] ?? $0 } ?? "not noted",
                          bpm: r.bpm, key: r.key, keyConfidence: r.key_confidence, duration: st?.duration)
        s.sections = st?.sections?.map { Section(name: EnglishNames.track($0.name), start: $0.start, end: $0.end) } ?? []
        s.columns = (r.columns?.list ?? []).map { c in
            let fromSong = c.source == nil || c.source == "canción" || c.source == "ACID"
            return Column(name: EnglishNames.track(c.name), fromSong: fromSong,
                          source: c.source == nil || c.source == "canción" ? "the song" : c.source == "librería" ? "the Ableton library" : c.source!,
                          clips: c.loops.compactMap { l in
                              guard let file = l.file else { return nil }
                              let made = l.made.flatMap { $0 == "tal cual" ? nil : EnglishNames.track($0) }
                              return Clip(file: file, bars: l.beats.map { $0 / 4 }, start: fromSong ? l.t0 : nil,
                                          section: st?.clips?[file].map(EnglishNames.track), made: made, quality: l.loop)
                          })
        }
        s.origin = (r.origin ?? [:]).compactMap { k, v in v.map { (k, $0) } }.sorted { $0.0 < $1.0 }
        return s
    }

    /// All the processed songs, each with its latest version first in line.
    public static func all(in dir: URL) -> [SongSheet] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap(read).sorted {
            $0.label.localizedStandardCompare($1.label) != .orderedSame ? $0.label.localizedStandardCompare($1.label) == .orderedAscending
                : $0.version.localizedStandardCompare($1.version) == .orderedDescending
        }
    }
}
