import Foundation

/// A sample that can be suggested: its measurements and where it is.
public struct LibraryClip: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// On this device: it can be auditioned and placed now.
        case local
        /// In another library (the VPS hub): `key` is what the hub needs to download it.
        case remote(source: String, key: String)
    }

    public var features: SampleFeatures
    public var origin: Origin

    public init(features: SampleFeatures, origin: Origin = .local) {
        self.features = features
        self.origin = origin
    }

    public var isLocal: Bool { origin == .local }
    public var path: String { features.path }

    /// "on the VPS", or nil if it's here.
    public var whereText: String? {
        if case .remote(let source, _) = origin { return "on \(source)" }
        return nil
    }
}

/// A library candidates come from: today the iPad's (or Mac's) index; tomorrow, the
/// VPS hub's index. The search and the per-column map only see this.
public protocol LibrarySource: AnyObject {
    /// "iPad", "Mac", "the VPS".
    var label: String { get }
    var items: [LibraryClip] { get }
    /// Changes when the content changes: the search redoes its preparation only then.
    var generation: Int { get }
}

/// This device's similarity index (`SampleLibrary`): everything is local.
public final class LocalLibrarySource: LibrarySource {
    public let library: SampleLibrary
    public let label: String
    private var cache: (count: Int, first: String?, items: [LibraryClip])?

    public init(library: SampleLibrary, label: String) {
        self.library = library
        self.label = label
    }

    public var items: [LibraryClip] {
        let e = library.entries
        if let c = cache, c.count == e.count, c.first == e.first?.path { return c.items }
        let items = e.map { LibraryClip(features: $0, origin: .local) }
        cache = (e.count, e.first?.path, items)
        return items
    }

    public var generation: Int { library.entries.count &* 31 &+ (library.entries.first?.path.hashValue ?? 0) }
}

/// A ready index with another origin. The hub will use it with the index downloaded from the VPS:
/// `IndexLibrarySource(index: delHub, label: "el VPS") { $0.path }` and registers it in `LibraryHub`.
public final class IndexLibrarySource: LibrarySource {
    public let label: String
    public private(set) var items: [LibraryClip]
    public private(set) var generation = 0

    /// `remoteKey`: what each sample is requested from the hub with (by default, its path in the index).
    /// With `remoteKey = nil` everything is taken as local (tests with an index on disk).
    public init(index: SampleIndex, label: String, remoteKey: ((SampleFeatures) -> String)? = { $0.path }) {
        self.label = label
        items = index.entries.map { f in
            LibraryClip(features: f, origin: remoteKey.map { .remote(source: label, key: $0(f)) } ?? .local)
        }
        generation = items.count
    }

    public func replace(_ index: SampleIndex, remoteKey: @escaping (SampleFeatures) -> String = { $0.path }) {
        items = index.entries.map { LibraryClip(features: $0, origin: .remote(source: label, key: remoteKey($0))) }
        generation += 1
    }
}

/// Hooks for the VPS hub (set by the hub code; nothing here talks to the network).
public enum LibraryHub {
    /// Extra libraries (the hub index). They add to the local one; if a sample is in
    /// both (same name and size), the local copy wins.
    public static var extraSources: [LibrarySource] = []

    /// Download a sample from the hub: calls `done` with the local path, or nil if it failed.
    /// While nobody sets it, "on the VPS" results are seen but can't be placed.
    public static var download: ((LibraryClip, @escaping (URL?) -> Void) -> Void)?

    /// All together: local first, without duplicates.
    public static func merged(_ local: [LibrarySource]) -> [LibraryClip] {
        var out: [LibraryClip] = []
        var seen = Set<String>()
        for source in local + extraSources {
            for item in source.items {
                let id = "\(item.features.name)|\(item.features.size)"
                guard seen.insert(id).inserted else { continue }
                out.append(item)
            }
        }
        return out
    }
}
