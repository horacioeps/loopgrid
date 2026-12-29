import Foundation

/// The live similarity index in the app: read from disk and updated in the background,
/// with no hurry (one thread, low priority). Queried on the main thread.
public final class SampleLibrary {
    public let indexURL: URL
    public let sessionDirs: [URL]
    public let folders: [URL]
    public private(set) var entries: [SampleFeatures] = []
    private var byPath: [String: Int] = [:]
    /// Measures of clips not in the index (new session, loose sample): in memory only.
    private var extra: [String: SampleFeatures] = [:]
    /// “2143 samples” or “indexing 120/400”.
    public private(set) var status = "no index"
    public private(set) var updating = false
    /// Asked for while it was updating: something new may have come in after it looked, so it goes round once more.
    private var again = false
    /// Called on the main thread when the index changes.
    /// Notices that the index has changed: one per session (with TWO DECKS, A and B share it).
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
    /// The Mac one: the saved sessions and the song grids.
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

    /// For the tests: a ready-made index, without disk.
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

    /// Reads the saved index and updates it in the background.
    public func start(workers: Int = 1) {
        guard !updating else { again = true; return }
        updating = true
        let url = indexURL, dirs = sessionDirs, folders = folders
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let old = SampleIndex.load(url)
            DispatchQueue.main.async { if !old.entries.isEmpty { self?.install(old) } }
            let sources = SampleIndex.sources(sessionDirs: dirs, folders: folders)
            let (index, report) = SampleIndex.update(old, sources: sources, workers: workers) { done, total in
                guard done % 20 == 0 else { return }
                DispatchQueue.main.async { self?.status = "indexing \(done)/\(total)" }
            }
            if report.computed > 0 || report.removed > 0 || old.entries.isEmpty { try? index.save(url) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.updating = false
                self.install(index)
                if self.again { self.again = false; self.start(workers: workers) }
            }
        }
    }
}
