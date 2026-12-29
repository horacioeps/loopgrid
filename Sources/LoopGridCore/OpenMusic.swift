#if os(macOS)
import Foundation

/// Music that may be cut and reused: searched in ccMixter and the Internet Archive, always with its author and
/// license, which travel to the song's sheet (`origin`). Only catalogs that answer without an account.
public enum OpenMusic {
    public enum License: Int, Sendable, Comparable {
        case publicDomain, attribution, shareAlike, nonCommercial, unusable
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        /// From the address of the license. “No derivatives” does not allow cutting loops; without an address, nothing is known.
        public init(_ url: String) {
            let u = url.lowercased()
            if u.contains("publicdomain/zero") || u.contains("publicdomain/mark") || u.contains("licenses/publicdomain") { self = .publicDomain; return }
            guard let r = u.range(of: "/licenses/") else { self = .unusable; return }
            let terms = Set(u[r.upperBound...].prefix { $0 != "/" }.split(separator: "-").map(String.init))
            if terms.contains("nd") || !terms.contains("by") { self = .unusable }
            else if terms.contains("nc") { self = .nonCommercial }
            else { self = terms.contains("sa") ? .shareAlike : .attribution }
        }

        public var text: String {
            switch self {
            case .publicDomain: return "public domain: use it freely"
            case .attribution: return "credit the author"
            case .shareAlike: return "credit the author and publish yours under the same license"
            case .nonCommercial: return "credit the author, never for money"
            case .unusable: return "cannot be cut or reused"
            }
        }
    }

    public struct Track: Sendable {
        public var site, id, title, artist, page, licenseURL: String
        public var bpm: Double?
        /// nil: it has to be asked for (Internet Archive).
        public var file: URL?
        public var license: License { License(licenseURL) }
        /// What stays in the song's sheet.
        public var origin: [String: String] {
            ["title": title, "artist": artist, "page": page, "license": licenseURL, "site": site, "terms": license.text].filter { !$0.value.isEmpty }
        }
    }

    public struct Failure: LocalizedError { public var errorDescription: String? }

    private static func get(_ url: URL) async throws -> Data {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.setValue("LoopGridLibrary/0.1", forHTTPHeaderField: "User-Agent")
        let (d, a) = try await URLSession.shared.data(for: r)
        guard (a as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(errorDescription: "\(url.host ?? "") did not answer well") }
        return d
    }

    private static func address(_ base: String, _ items: [(String, String)]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        return c.url!
    }

    /// Both catalogs, only with a license up to `limit`.
    public static func search(_ words: String, upTo limit: License = .shareAlike, count: Int = 12) async throws -> [Track] {
        async let a = try? ccMixter(get(address("https://ccmixter.org/api/query", [("f", "json"), ("search", words), ("search_type", "all"), ("limit", "\(count * 2)")])))
        let safe = words.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
        // Without the ones that do not allow cutting, already in the question: they are most of them.
        let q = "mediatype:audio AND (subject:\"\(safe)\" OR title:\"\(safe)\") AND licenseurl:* AND NOT licenseurl:*nd*" + (limit < .nonCommercial ? " AND NOT licenseurl:*nc*" : "")
        async let b = try? archive(get(address("https://archive.org/advancedsearch.php",
            [("q", q)] + ["identifier", "title", "creator", "licenseurl"].map { ("fl[]", $0) } + [("rows", "\(count * 2)"), ("sort[]", "downloads desc"), ("output", "json")])))
        let (x, y) = await (a, b)
        guard x != nil || y != nil else { throw Failure(errorDescription: "Neither catalog answers: is there a connection?") }
        return [x ?? [], y ?? []].flatMap { $0.filter { $0.license <= limit }.prefix(count) }
    }

    static func ccMixter(_ d: Data) throws -> [Track] {
        guard let list = try JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
        return list.compactMap { x in
            let files = x["files"] as? [[String: Any]] ?? []
            guard let title = x["upload_name"] as? String, let license = x["license_url"] as? String,
                  let f = files.lazy.compactMap({ ($0["download_url"] as? String).flatMap(URL.init(string:)) }).first(where: { audio.contains($0.pathExtension.lowercased()) }) else { return nil }
            let bpm = (x["upload_extra"] as? [String: Any])?["bpm"]
            return Track(site: "ccMixter", id: "\(x["upload_id"] ?? "")", title: title, artist: x["user_real_name"] as? String ?? x["user_name"] as? String ?? "",
                         page: x["file_page_url"] as? String ?? "", licenseURL: license, bpm: (bpm as? NSNumber)?.doubleValue ?? (bpm as? String).flatMap(Double.init), file: f)
        }
    }

    static func archive(_ d: Data) throws -> [Track] {
        let r = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["response"] as? [String: Any]
        // A field with several values comes as a list.
        func text(_ v: Any?) -> String { v as? String ?? (v as? [String])?.joined(separator: ", ") ?? "" }
        return (r?["docs"] as? [[String: Any]] ?? []).compactMap { x in
            guard let id = x["identifier"] as? String else { return nil }
            return Track(site: "Internet Archive", id: id, title: text(x["title"]), artist: text(x["creator"]), page: "https://archive.org/details/\(id)",
                         licenseURL: (x["licenseurl"] as? String) ?? (x["licenseurl"] as? [String])?.first ?? "")
        }
    }

    private static let audio: Set<String> = ["wav", "flac", "aif", "aiff", "mp3", "m4a"]

    /// The first song of an Internet Archive item, in the best format there is.
    static func archiveFile(_ d: Data, id: String) throws -> URL? {
        let files = (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["files"] as? [[String: Any]] ?? []
        let names = files.compactMap { $0["name"] as? String }.filter { audio.contains(($0 as NSString).pathExtension.lowercased()) && !$0.contains("_64kb") }.sorted()
        guard let first = names.first.map({ ($0 as NSString).deletingPathExtension }) else { return nil }
        let same = names.filter { ($0 as NSString).deletingPathExtension == first }
        let best = ["flac", "wav", "aiff", "aif", "m4a", "mp3"].lazy.compactMap { e in same.first { ($0 as NSString).pathExtension.lowercased() == e } }.first
        return best.map { URL(string: "https://archive.org/download")!.appendingPathComponent(id).appendingPathComponent($0) }
    }

    public static var folder: URL { SampleLibrary.musicDir.appendingPathComponent("Open music") }

    /// Downloads the track and, next to it, a note with its origin.
    public static func download(_ t: Track, to dir: URL = folder) async throws -> URL {
        guard t.license != .unusable else { throw Failure(errorDescription: "Its license does not allow cutting it") }
        var file = t.file
        if file == nil, let u = URL(string: "https://archive.org/metadata/\(t.id)") { file = try archiveFile(try await get(u), id: t.id) }
        guard let file, file.scheme == "https" else { throw Failure(errorDescription: "It has no audio file to download") }
        let name = SongProcessor.label("\(t.artist) \(t.title)"), out = dir.appendingPathComponent("\(name).\(file.pathExtension.lowercased())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: out.path) {
            var r = URLRequest(url: file, timeoutInterval: 300)
            r.setValue("LoopGridLibrary/0.1", forHTTPHeaderField: "User-Agent")
            let (tmp, a) = try await URLSession.shared.download(for: r)
            guard (a as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(errorDescription: "The file could not be downloaded") }
            // Some sites answer with a page instead of the song.
            let whole = try FileHandle(forReadingFrom: tmp).read(upToCount: 64) ?? Data()
            guard !String(decoding: whole, as: UTF8.self).lowercased().contains("<html"), !String(decoding: whole, as: UTF8.self).lowercased().contains("<!doctype") else {
                throw Failure(errorDescription: "The site answered with a page, not with the song")
            }
            try FileManager.default.moveItem(at: tmp, to: out)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(t.origin).write(to: dir.appendingPathComponent("\(name).origin.json"))
        return out
    }
}
#endif
