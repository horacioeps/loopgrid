#if os(macOS)
import Foundation

/// “Clone this clip”: makes the three clones of one drum or bass clip with `scripts/imitate_loops.py`
/// (Python with numpy) and puts them in the clip's cell, next to the real one, which keeps playing.
public final class Cloner: ObservableObject {
    private unowned let session: SessionController
    /// Cells being cloned and what went wrong in the last attempt.
    @Published public private(set) var working: Set<SlotID> = []
    @Published public private(set) var problems: [SlotID: String] = [:]
    /// The last thing that went wrong, for some seconds: what the iPad shows.
    @Published public private(set) var lastProblem: String?
    private var problemCount = 0
    /// The clones go here, one folder per clip and attempt; nothing is overwritten.
    public static var directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Clones", isDirectory: true)
    /// One at a time: measuring a song takes a whole core for some seconds.
    private static let queue = DispatchQueue(label: "loopgrid.cloner", qos: .utility)

    init(session: SessionController) { self.session = session }

    public enum Ability: Equatable {
        case drums(bars: Int), bass(bars: Int)
        case no(String)
    }

    /// Whether this clip can be cloned and, if not, why.
    public func ability(_ id: SlotID) -> Ability {
        let info = session.slot(id)
        guard info.status == .ready, let path = info.path, let plan = info.plan else { return .no("The clip is not ready yet.") }
        if info.variants.count > 1 { return .no("This clip already has clones.") }
        guard plan.kind == .loop else { return .no("Only loops can be cloned, not one-shots.") }
        let bars = plan.beats / 4
        guard bars >= 1, abs(bars - bars.rounded()) < 0.01, bars <= 16 else { return .no("Only clips of 1 to 16 whole bars can be cloned.") }
        switch SampleRole.guess(track: session.mix[id.track].name, path: path) {
        case .bateria, .percusion: return .drums(bars: Int(bars.rounded()))
        case .bajo: return .bass(bars: Int(bars.rounded()))
        default: return .no("Only drum and bass clips can be cloned.")
        }
    }

    public func clone(_ id: SlotID) {
        guard !working.contains(id) else { return }
        let kind: String, bars: Int
        switch ability(id) {
        case .drums(let b): (kind, bars) = ("drums", b)
        case .bass(let b): (kind, bars) = ("bass", b)
        case .no(let why): fail(id, why); return
        }
        let info = session.slot(id)
        guard let path = info.path, let plan = info.plan else { return }
        let seconds = Double(plan.sourceFrames) / session.mixer.sampleRate, out = Self.directory
        problems[id] = nil
        working.insert(id)
        session.objectWillChange.send()   // the iPad shows it as busy
        trace("ui", "clone a clip", ["slot": "\(id.track),\(id.scene)", "kind": kind, "bars": bars])
        Self.queue.async {
            let result = Result { try Self.run(path: path, kind: kind, bars: bars, seconds: seconds, out: out) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                working.remove(id)
                session.objectWillChange.send()
                switch result {
                case .success(let clones):
                    // The clones belong to that clip: if the cell has another one by now, they stay on disk.
                    guard session.slot(id).path == path else { return }
                    session.attachClones(clones, to: id)
                case .failure(let error):
                    fail(id, "\(error)")
                    trace("error", "cloning failed", ["slot": "\(id.track),\(id.scene)", "error": "\(error)"])
                }
            }
        }
    }

    private func fail(_ id: SlotID, _ why: String) {
        problems[id] = why
        lastProblem = why
        problemCount += 1
        let mine = problemCount
        session.objectWillChange.send()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, problemCount == mine else { return }
            lastProblem = nil
            session.objectWillChange.send()
        }
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    private struct Output: Decodable {
        struct Clone: Decodable { let label: String, path: String }
        let clones: [Clone]
    }

    static func run(path: String, kind: String, bars: Int, seconds: Double, out: URL) throws -> [ClipVariant] {
        guard let script = scriptURL() else { throw Failure(description: "The cloning program is missing from the app.") }
        guard let python else { throw Failure(description: "Cloning needs Python with numpy. In Terminal: pip3 install numpy") }
        let r = try call(python, [script.path, path, "--kind", kind, "--bars", "\(bars)", "--seconds", "\(seconds)", "--out", out.path])
        guard r.status == 0, let line = r.out.split(separator: "\n").last,
              let made = try? JSONDecoder().decode(Output.self, from: Data(line.utf8)), !made.clones.isEmpty else {
            trace("error", "the cloning program failed", ["status": Int(r.status), "stderr": String(r.err.suffix(800))])
            throw Failure(description: "This clip could not be cloned: \(r.err.split(separator: "\n").last.map(String.init) ?? "no result").")
        }
        return made.clones.map { ClipVariant(label: $0.label, path: $0.path) }
    }

    static func scriptURL() -> URL? {
        let fm = FileManager.default
        if let u = Bundle.main.resourceURL?.appendingPathComponent("imitate_loops.py"), fm.fileExists(atPath: u.path) { return u }
        let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/imitate_loops.py").standardizedFileURL
        return fm.fileExists(atPath: u.path) ? u : nil
    }

    /// The first Python that has numpy. `/usr/bin/python3` is only a stub that opens an installer when Apple's
    /// tools are missing, so the real one is asked instead.
    private static let python: String? = [
        "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
        "/Library/Developer/CommandLineTools/usr/bin/python3", "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
    ].first { FileManager.default.isExecutableFile(atPath: $0) && (try? call($0, ["-c", "import numpy"]))?.status == 0 }

    private static func call(_ tool: String, _ args: [String]) throws -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"    // the script may live inside the signed app
        env["PYTHONIOENCODING"] = "utf-8"
        p.environment = env
        // Errors to a file: two pipes read one after the other can block each other.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-clone-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: log) }
        let out = Pipe(), err = try FileHandle(forWritingTo: log)
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        try? err.close()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self), (try? String(contentsOf: log, encoding: .utf8)) ?? "")
    }
}

extension SessionController {
    /// Puts the clones in the cell, with the real one first and still playing.
    func attachClones(_ clones: [ClipVariant], to id: SlotID) {
        let info = slot(id)
        guard info.variants.count <= 1, let path = info.path else { return }
        setClipVariants([ClipVariant(label: "Real", path: path, intensity: info.analysis?.intensity)] + clones, for: id)
        trace("load", "clones added", ["slot": "\(id.track),\(id.scene)", "clones": clones.count])
        onChange?()
    }
}
#endif
