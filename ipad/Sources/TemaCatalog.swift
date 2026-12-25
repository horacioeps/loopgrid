import Foundation
import SwiftUI

/// Género, artista y álbum de cada tema, para ordenar y filtrar la lista TEMAS del inicio.
/// Sale de `otros/catalogo/temas_vN.json` del hub (lo hace `hub/catalogo.py` en el Mac);
/// el iPad usa la N mayor y lo guarda en Hub/ para tenerlo sin red. BPM y tonalidad salen de la sesión.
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

    /// «night-drive» o «night-drive (v1)_v2» → su ficha (por el nombre sin versión).
    static func info(_ song: String) -> Info? {
        all[SessionCatalog.songVersion(song)?.0 ?? song]
    }

    static func genre(_ song: String) -> String { info(song)?.genero ?? "sin género" }

    // MARK: Tonalidad en la rueda Camelot (las que están cerca mezclan bien)

    private static let pitch: [String: Int] = [
        "C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3, "E": 4, "F": 5, "F#": 6, "Gb": 6,
        "G": 7, "G#": 8, "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11,
    ]

    /// «F#m» → (11, "A"); «Eb» → (5, "B"). nil si no se entiende.
    static func camelot(_ key: String?) -> (num: Int, letter: String)? {
        guard var k = key?.trimmingCharacters(in: .whitespaces), !k.isEmpty else { return nil }
        let minor = k.hasSuffix("m")
        if minor { k.removeLast() }
        guard let pc = pitch[k] else { return nil }
        // Mayor: C = 8B y cada quinta suma 1. Menor: Am = 8A (su relativa mayor, 3 semitonos arriba).
        let root = minor ? (pc + 3) % 12 : pc
        let num = (root * 7 % 12 + 7) % 12 + 1
        return (num, minor ? "A" : "B")
    }

    static func camelotText(_ key: String?) -> String? {
        camelot(key).map { "\($0.num)\($0.letter)" }
    }

    // MARK: BPM por tramos

    static let bpmRanges: [(label: String, range: Range<Double>)] = [
        ("< 90", 0..<90), ("90–110", 90..<110), ("110–130", 110..<130), ("> 130", 130..<1000),
    ]

    static func bpmRange(_ bpm: Double?) -> String? {
        guard let bpm else { return nil }
        return bpmRanges.first { $0.range.contains(bpm) }?.label
    }
}

/// Cómo se ordena y agrupa la lista de TEMAS.
enum TemaOrder: String, CaseIterable, Identifiable {
    case recientes, genero, bpm, tonalidad, artista, nombre
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recientes: return "Recientes"
        case .genero: return "Género"
        case .bpm: return "BPM"
        case .tonalidad: return "Tonalidad"
        case .artista: return "Artista"
        case .nombre: return "Nombre"
        }
    }

    /// Cabeceras: (título del grupo, temas en orden). Recientes y Nombre van sin cabeceras.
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
            return grouped({ TemaCatalog.genre($0.song) }, order: Self.lastIfNone("sin género"))
        case .artista:
            return grouped({ TemaCatalog.info($0.song)?.artista ?? "sin artista" }, order: Self.lastIfNone("sin artista"))
        case .bpm:
            let labels = TemaCatalog.bpmRanges.map(\.label) + ["sin BPM"]
            return grouped({ TemaCatalog.bpmRange($0.latest.bpm) ?? "sin BPM" },
                           order: { (labels.firstIndex(of: $0) ?? 99) < (labels.firstIndex(of: $1) ?? 99) },
                           within: { ($0.latest.bpm ?? 999) < ($1.latest.bpm ?? 999) })
        case .tonalidad:
            func rank(_ k: String) -> Int {
                guard k != "sin tonalidad" else { return 999 }
                let digits = k.prefix { $0.isNumber }
                let letter = k.dropFirst(digits.count).first
                return (Int(digits) ?? 0) * 2 + (letter == "B" ? 1 : 0)
            }
            return grouped({ s in
                guard let c = TemaCatalog.camelotText(s.latest.key) else { return "sin tonalidad" }
                return "\(c) · \(s.latest.key ?? "")"
            }, order: { rank($0) < rank($1) }, within: { ($0.latest.bpm ?? 999) < ($1.latest.bpm ?? 999) })
        }
    }

    private static func lastIfNone(_ none: String) -> (String, String) -> Bool {
        { a, b in a == none ? false : b == none ? true : a.localizedStandardCompare(b) == .orderedAscending }
    }
}
