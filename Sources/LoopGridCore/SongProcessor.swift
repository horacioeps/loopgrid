#if os(macOS)
import Combine
import Foundation

/// Turns an audio file into a LoopGrid song with `mashup/song_grid.py`: separates the instruments, finds the loops and
/// leaves a session in the sessions folder. Two or three minutes per song. Only on a Mac with those tools.
public final class SongProcessor: ObservableObject {
    @Published public private(set) var working: String?
    @Published public private(set) var message = ""
    private static let queue = DispatchQueue(label: "loopgrid.songs", qos: .utility)

    public init() {}

    static let python = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/mashup/.venv/bin/python")
    static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../mashup/song_grid.py").standardizedFileURL

    public static var available: Bool {
        FileManager.default.isExecutableFile(atPath: python.path) && FileManager.default.fileExists(atPath: script.path)
    }

    /// «The Fade Out!» → «the-fade-out».
    public static func label(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let s = words.joined(separator: "-").prefix(48)
        return s.isEmpty ? "song" : String(s)
    }

    /// `origin`: title, artist, page, license… they stay in the song's sheet. `upload`: also the copy on the server
    /// (never for what the microphone records).
    public func process(_ audio: URL, label: String, origin: [String: String] = [:], upload: Bool = false, done: ((Bool) -> Void)? = nil) {
        guard working == nil else { return }
        guard Self.available else { message = "The song tools are not on this Mac"; done?(false); return }
        working = label
        message = "Separating the instruments and looking for loops: two or three minutes…"
        trace("songs", "process", ["label": label])
        Self.queue.async {
            let log = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-song-\(UUID().uuidString).txt")
            let note = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-origin-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: log); try? FileManager.default.removeItem(at: note) }
            var status: Int32 = -1
            do {
                FileManager.default.createFile(atPath: log.path, contents: nil)
                try JSONEncoder().encode(origin).write(to: note)
                let p = Process(), out = try FileHandle(forWritingTo: log)
                p.executableURL = Self.python
                p.currentDirectoryURL = Self.script.deletingLastPathComponent()
                p.arguments = [Self.script.path, audio.path, "--label", label, "--origin", note.path] + (upload ? [] : ["--no-vps"])
                p.standardOutput = out
                p.standardError = out
                try p.run()
                p.waitUntilExit()
                status = p.terminationStatus
            } catch { trace("error", "the song tools did not start", ["error": "\(error)"]) }
            let tail = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").suffix(12).joined(separator: "\n")
            if status != 0 { trace("error", "the song could not be processed", ["label": label, "log": tail]) }
            DispatchQueue.main.async { [weak self] in
                self?.working = nil
                self?.message = status == 0 ? "“\(label)” is ready: it is in the session menu" : "“\(label)” could not be processed: \(tail.split(separator: "\n").last.map(String.init) ?? "no result")"
                done?(status == 0)
            }
        }
    }
}
#endif
