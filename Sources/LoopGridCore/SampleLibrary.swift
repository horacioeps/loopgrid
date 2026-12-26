import Foundation

/// El índice de parecidos vivo en la app: se lee del disco y se pone al día en segundo plano,
/// sin prisa (un hilo, prioridad baja). Se consulta en el hilo principal.
public final class SampleLibrary {
    public let indexURL: URL
    public let sessionDirs: [URL]
    public let folders: [URL]
    public private(set) var entries: [SampleFeatures] = []
    private var byPath: [String: Int] = [:]
    /// Medidas de clips que no están en el índice (sesión nueva, sample suelto): solo en memoria.
    private var extra: [String: SampleFeatures] = [:]
    /// «2.143 samples» o «indexando 120/400».
    public private(set) var status = "sin índice"
    public private(set) var updating = false
    /// Se llama en el hilo principal cuando cambia el índice.
    /// Avisos de que el índice ha cambiado: uno por sesión (con DOS PLATOS, la comparten el A y el B).
    private var observers: [() -> Void] = []
    public func observe(_ f: @escaping () -> Void) { observers.append(f) }

    public init(indexURL: URL = SampleIndex.defaultURL, sessionDirs: [URL], folders: [URL]) {
        self.indexURL = indexURL
        self.sessionDirs = sessionDirs
        self.folders = folders
    }

    #if os(macOS)
    public static var musicDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid", isDirectory: true)
    }
    /// La del Mac: las sesiones guardadas y las parrillas de canciones.
    public static func standard() -> SampleLibrary {
        SampleLibrary(sessionDirs: [musicDir.appendingPathComponent("Sesiones", isDirectory: true)],
                      folders: [musicDir.appendingPathComponent("Canciones", isDirectory: true)])
    }
    #endif

    public func entry(_ path: String) -> SampleFeatures? {
        let p = path.precomposedStringWithCanonicalMapping
        if let i = byPath[p] { return entries[i] }
        return extra[p]
    }

    public func remember(_ f: SampleFeatures) {
        if byPath[f.path] == nil { extra[f.path] = f }
    }

    /// Para las pruebas: un índice ya hecho, sin disco.
    public func use(_ index: SampleIndex) {
        install(index)
    }

    private func install(_ index: SampleIndex) {
        entries = index.entries
        byPath = Dictionary(entries.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
        for p in byPath.keys { extra[p] = nil }
        status = "\(entries.count) samples"
        observers.forEach { $0() }
    }

    /// Lee el índice guardado y lo pone al día en segundo plano.
    public func start(workers: Int = 1) {
        guard !updating else { return }
        updating = true
        let url = indexURL, dirs = sessionDirs, folders = folders
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let old = SampleIndex.load(url)
            DispatchQueue.main.async { if !old.entries.isEmpty { self?.install(old) } }
            let sources = SampleIndex.sources(sessionDirs: dirs, folders: folders)
            let (index, report) = SampleIndex.update(old, sources: sources, workers: workers) { done, total in
                guard done % 20 == 0 else { return }
                DispatchQueue.main.async { self?.status = "indexando \(done)/\(total)" }
            }
            if report.computed > 0 || report.removed > 0 || old.entries.isEmpty { try? index.save(url) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.updating = false
                self.install(index)
            }
        }
    }
}
