import Foundation
import SwiftUI

/// Genre, artist and album of each song, to sort and filter the SONGS list on the start screen.
/// Comes from `otros/catalogo/temas_vN.json` on the hub (made by `hub/catalogo.py` on the Mac);
/// the iPad uses the highest N and keeps it in Hub/ for offline use. BPM and key come from the session.
enum TemaCatalog {
    struct Info: Decodable { var genero: String?; var artista: String?; var album: String? }
    private struct File: Decodable { var temas: [String: Info] }

    private static let pattern = #"^otros/catalogo/temas_v(\d+)\.json$"#
    private static var cache: [String: Info]?

    static func latest<S: Sequence>(in paths: S) -> String? where S.Element == String {
        paths.compactMap { p -> (Int, String)? in
            guard let r = p.range(of: pattern, options: .regularExpression) else { return nil }
            let n = Int(p[r].split(whereSeparator: { !$0.isNumber }).last ?? "") ?? 0
            return (n, p)
        }.max { $0.0 < $1.0 }?.1
    }

    static func reload() { cache = nil }

    static var all: [String: Info] {
        if let cache { return cache }
        let dir = HubLocal.hubDir.appendingPathComponent("otros/catalogo")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out: [String: Info] = [:]
        if let rel = latest(in: names.map { "otros/catalogo/" + $0 }),
           let data = try? Data(contentsOf: HubLocal.hubDir.appendingPathComponent(rel)),
           let f = try? JSONDecoder().decode(File.self, from: data) {
            out = f.temas
        }
        cache = out
        return out
    }

    /// «night-drive» or «night-drive (v1)_v2» → its record (by the name without version).
    static func info(_ song: String) -> Info? {
        all[SessionCatalog.songVersion(song)?.0 ?? song]
    }

    static func genre(_ song: String) -> String { info(song)?.genero ?? "no genre" }

    // MARK: Key on the Camelot wheel (nearby ones mix well)

    private static let pitch: [String: Int] = [
        "C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5, "F#": 6, "Gb": 6,
        "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11,
    ]

    /// «F#m» → (11, "A"); «Eb» → (5, "B"). nil if not understood.
    static func camelot(_ key: String?) -> (num: Int, letter: String)? {
        guard var k = key?.trimmingCharacters(in: .whitespaces), !k.isEmpty else { return nil }
        let minor = k.hasSuffix("m")
        if minor { k.removeLast() }
        guard let pc = pitch[k] else { return nil }
        // Major: C = 8B and each fifth adds 1. Minor: Am = 8A (its relative major, 3 semitones up).
        let root = minor ? (pc + 3) % 12 : pc
        let num = (root * 7 % 12 + 7) % 12 + 1
        return (num, minor ? "A" : "B")
    }

    static func camelotText(_ key: String?) -> String? {
        camelot(key).map { "\($0.num)\($0.letter)" }
    }

    // MARK: BPM by ranges

    static let bpmRanges: [(label: String, range: Range<Double>)] = [
        ("< 90", 0..<90), ("90–110", 90..<110), ("110–130", 110..<130), ("> 130", 130..<1000),
    ]

    static func bpmRange(_ bpm: Double?) -> String? {
        guard let bpm else { return nil }
        return bpmRanges.first { $0.range.contains(bpm) }?.label
    }
}

/// How the SONGS list is sorted and grouped.
enum TemaOrder: String, CaseIterable, Identifiable {
    case recientes, genero, bpm, tonalidad, artista, nombre
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recientes: return "Recent"
        case .genero: return "Genre"
        case .bpm: return "BPM"
        case .tonalidad: return "Key"
        case .artista: return "Artist"
        case .nombre: return "Name"
        }
    }

    /// Headers: (group title, songs in order). Recent and Name have no headers.
    func groups(_ songs: [SessionCatalog.Song]) -> [(title: String?, songs: [SessionCatalog.Song])] {
        func byName(_ a: SessionCatalog.Song, _ b: SessionCatalog.Song) -> Bool {
            a.song.localizedStandardCompare(b.song) == .orderedAscending
        }
        func grouped(_ key: (SessionCatalog.Song) -> String, order: (String, String) -> Bool,
                     within: @escaping (SessionCatalog.Song, SessionCatalog.Song) -> Bool = byName) -> [(String?, [SessionCatalog.Song])] {
            Dictionary(grouping: songs, by: key).sorted { order($0.key, $1.key) }.map { ($0.key, $0.value.sorted(by: within)) }
        }
        switch self {
        case .recientes:
            return [(nil, songs.sorted { $0.date > $1.date || $0.date == $1.date && byName($0, $1) })]
        case .nombre:
            return [(nil, songs.sorted(by: byName))]
        case .genero:
            return grouped({ TemaCatalog.genre($0.song) }, order: Self.lastIfNone("no genre"))
        case .artista:
            return grouped({ TemaCatalog.info($0.song)?.artista ?? "no artist" }, order: Self.lastIfNone("no artist"))
        case .bpm:
            let labels = TemaCatalog.bpmRanges.map(\.label) + ["no BPM"]
            return grouped({ TemaCatalog.bpmRange($0.latest.bpm) ?? "no BPM" },
                           order: { (labels.firstIndex(of: $0) ?? 99) < (labels.firstIndex(of: $1) ?? 99) },
                           within: { ($0.latest.bpm ?? 999) < ($1.latest.bpm ?? 999) })
        case .tonalidad:
            func rank(_ k: String) -> Int {
                guard k != "no key" else { return 999 }
                let digits = k.prefix { $0.isNumber }
                let letter = k.dropFirst(digits.count).first
                return (Int(digits) ?? 0) * 2 + (letter == "B" ? 1 : 0)
            }
            return grouped({ s in
                guard let c = TemaCatalog.camelotText(s.latest.key) else { return "no key" }
                return "\(c) · \(s.latest.key ?? "")"
            }, order: { rank($0) < rank($1) }, within: { ($0.latest.bpm ?? 999) < ($1.latest.bpm ?? 999) })
        }
    }

    private static func lastIfNone(_ none: String) -> (String, String) -> Bool {
        { a, b in a == none ? false : b == none ? true : a.localizedStandardCompare(b) == .orderedAscending }
    }
}
