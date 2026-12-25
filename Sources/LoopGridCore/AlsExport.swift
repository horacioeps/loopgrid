#if os(macOS)
import AVFoundation
import Foundation

/// Exportación a Live Set (.als). El XML lo escribe `mashup/loopgrid_to_als.py`, que ya
/// sabe montar sets que Live abre; aquí se prepara la ficha de cada clip con lo que
/// LoopGrid ha medido, y se llama al script con el python3 del sistema.
public enum AlsExport {
    public struct Spec: Codable, Sendable {
        public var name: String
        public var bpm: Double
        public var key: Key
        public var sceneNames: [String]
        public var tracks: [Track]
        public var clips: [Clip]

        public struct Key: Codable, Sendable {
            public var tonic: Int
            public var mode: String
        }

        public struct Track: Codable, Sendable {
            public var name: String
            public var volumeDb: Double
            public var mute: Bool
        }

        public struct Clip: Codable, Sendable {
            public var track: Int
            public var scene: Int
            /// El sample original, no el estirado por LoopGrid.
            public var path: String
            public var name: String
            public var kind: String
            /// Longitud del clip en tiempos, al tempo del set.
            public var beats: Double
            /// Segundos del original que ocupan esos tiempos (el loop recortado a tiempos enteros).
            public var sourceSeconds: Double
            /// Transposición total en cents (Transpose + Detune en Live).
            public var cents: Double
            public var fileFrames: Int64
            public var fileRate: Double
            public var percussive: Bool
        }
    }

    public struct Result: Codable, Sendable {
        public var als: String
        public var project: String
        public var clips: Int
        public var samples: Int
        public var version: Int
    }

    public enum ExportError: Error, CustomStringConvertible {
        case notReady(Int), noScript, python(String), silent

        public var description: String {
            switch self {
            case .notReady(let n): return "hay \(n) casillas sin analizar todavía; espera a que terminen de cargar"
            case .silent: return "no suena ningún clip ahora mismo"
            case .noScript: return "no se encuentra loopgrid_to_als.py"
            case .python(let m): return m
            }
        }
    }

    static func clip(track: Int, scene: Int, path: String, analysis: SampleAnalysis, plan: WarpPlan,
                     workRate: Double, projectBpm: Double) -> Spec.Clip? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        let seconds = Double(plan.sourceFrames) / workRate
        let beats = plan.kind == .loop ? plan.beats : seconds * projectBpm / 60
        let percussive = analysis.percussiveByName || (analysis.key.map { $0.tonalness < KeyDetector.minTonalness } ?? false)
        return Spec.Clip(track: track, scene: scene, path: path,
                         name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                         kind: plan.kind.rawValue, beats: beats, sourceSeconds: seconds, cents: plan.cents,
                         fileFrames: file.length, fileRate: file.fileFormat.sampleRate, percussive: percussive)
    }

    static func base(name: String, file: SessionController.File) -> Spec {
        let key = MusicalKey.parse(file.key) ?? MusicalKey(tonic: 0, mode: .major)
        return Spec(name: name, bpm: file.bpm, key: .init(tonic: key.tonic, mode: key.mode.rawValue),
                    sceneNames: (1...SessionController.scenes).map { "\($0)" },
                    tracks: file.tracks.map { .init(name: $0.name, volumeDb: $0.volumeDb, mute: $0.mute) },
                    clips: [])
    }

    /// Desde la sesión abierta en la app: usa los análisis y planes que ya tiene. `onlySounding`: solo
    /// el clip que suena en cada pista, todos en la primera escena (se lanza y suena lo mismo).
    public static func spec(from session: SessionController, name: String, onlySounding: Bool = false) throws -> Spec {
        let file = session.snapshot()
        var spec = base(name: name, file: file)
        var pending = 0
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes {
                let info = session.slot(SlotID(track: t, scene: s))
                guard let path = info.path, !onlySounding || session.playingSlot[t] == s else { continue }
                guard info.status == .ready, let a = info.analysis, let plan = info.plan,
                      let c = clip(track: t, scene: onlySounding ? 0 : s, path: path, analysis: a, plan: plan,
                                   workRate: session.mixer.sampleRate, projectBpm: file.bpm)
                else { pending += 1; continue }
                spec.clips.append(c)
            }
        }
        if pending > 0 { throw ExportError.notReady(pending) }
        if spec.clips.isEmpty, onlySounding { throw ExportError.silent }
        return spec
    }

    /// Desde un fichero de sesión, sin app: analiza cada sample (sin estirar nada).
    public static func spec(from file: SessionController.File, name: String, workRate: Double = 48000) throws -> Spec {
        var spec = base(name: name, file: file)
        for e in file.slots {
            let url = URL(fileURLWithPath: e.path)
            let buffer = try AudioIO.load(url: url, targetRate: workRate)
            let a = Analyzer.analyze(buffer, name: url.lastPathComponent, forcedKind: e.kind)
            let key = MusicalKey.parse(file.key) ?? MusicalKey(tonic: 0, mode: .major)
            let shift = (file.scale ?? .natural).semitones(degree: e.degree ?? 0, key: key)
            let plan = WarpPlanner.plan(analysis: a, sourceFrames: buffer.frames, sampleRate: workRate,
                                        targetBpm: file.bpm, targetKey: key, autoPitch: e.autoPitch ?? true, shift: shift)
            if let c = clip(track: e.track, scene: e.scene, path: e.path, analysis: a, plan: plan,
                            workRate: workRate, projectBpm: file.bpm) {
                spec.clips.append(c)
            }
        }
        return spec
    }

    /// El script viaja dentro de la app (Resources/als); en desarrollo se usa el del repo.
    public static func scriptURL() -> URL? {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL?.appendingPathComponent("als/loopgrid_to_als.py"), fm.fileExists(atPath: res.path) {
            return res
        }
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // El de `mashup/`, al lado; en el repositorio propio de LoopGrid, la copia de Resources.
        return [package.deletingLastPathComponent().appendingPathComponent("mashup/loopgrid_to_als.py"),
                package.appendingPathComponent("Resources/als/loopgrid_to_als.py")].first { fm.fileExists(atPath: $0.path) }
    }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Ableton", isDirectory: true)
    }

    /// Escribe la ficha, llama al script y devuelve dónde quedó el .als.
    public static func run(_ spec: Spec, outDir: URL = defaultDirectory) throws -> Result {
        guard let script = scriptURL() else { throw ExportError.noScript }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-export-\(UUID().uuidString).json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(spec).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [script.path, tmp.path, outDir.path]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0, let line = stdout.split(separator: "\n").last,
              let result = try? JSONDecoder().decode(Result.self, from: Data(line.utf8)) else {
            trace("error", "exportación a Live fallida", ["status": Int(p.terminationStatus), "stderr": stderr])
            throw ExportError.python(stderr.isEmpty ? "el script no devolvió resultado" : stderr)
        }
        trace("export", "set de Live escrito", ["als": result.als, "clips": result.clips, "samples": result.samples, "script": script.path])
        return result
    }
}
#endif
