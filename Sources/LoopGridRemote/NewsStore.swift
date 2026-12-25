import Combine
import Foundation

/// NOVEDADES: lo de cada versión, con una casilla para tachar lo ya probado. Lo tachado se guarda en
/// los ajustes de este aparato, no en la sesión.
public final class NewsStore: ObservableObject {
    public struct Item: Identifiable, Equatable, Sendable {
        /// Versión y principio del texto: añadir o mover entradas no descoloca lo tachado.
        public let id: String
        public let text: String
        /// Lo de antes de los dos puntos, si es un título corto.
        public var title: String? {
            guard let r = text.range(of: ": "), text.distance(from: text.startIndex, to: r.lowerBound) <= 44 else { return nil }
            return String(text[..<r.lowerBound])
        }
        public var detail: String { title.map { String(text.dropFirst($0.count + 2)) } ?? text }
    }

    public struct Version: Identifiable, Equatable, Sendable {
        public let id: String
        public let date: String
        public let items: [Item]
    }

    public let versions: [Version]
    @Published public private(set) var tried: Set<String>
    @Published public var onlyPending: Bool { didSet { defaults.set(onlyPending, forKey: "newsOnlyPending") } }
    /// El marcado con el teclado.
    @Published public var cursor: String?
    private let defaults: UserDefaults

    public init(_ entries: [ReleaseNotes.Entry], defaults: UserDefaults = .standard) {
        versions = entries.map { e in Version(id: e.id, date: e.date, items: e.items.map { Item(id: "\(e.id)|\($0.prefix(40))", text: $0) }) }
        self.defaults = defaults
        tried = Set(defaults.stringArray(forKey: "newsTried") ?? [])
        onlyPending = defaults.bool(forKey: "newsOnlyPending")
    }

    public var pending: Int { versions.reduce(0) { $0 + $1.items.filter { !tried.contains($0.id) }.count } }

    public var visible: [Version] {
        guard onlyPending else { return versions }
        return versions.compactMap { v in
            let i = v.items.filter { !tried.contains($0.id) }
            return i.isEmpty ? nil : Version(id: v.id, date: v.date, items: i)
        }
    }

    public func toggle(_ id: String) { set([id], !tried.contains(id)) }

    /// La versión entera: todo probado o, si ya lo estaba, nada.
    public func toggle(version v: Version) {
        let all = versions.first { $0.id == v.id }?.items.map(\.id) ?? []
        set(all, !all.allSatisfy(tried.contains))
    }

    private func set(_ ids: [String], _ on: Bool) {
        if on { tried.formUnion(ids) } else { tried.subtract(ids) }
        defaults.set(tried.sorted(), forKey: "newsTried")
    }

    public func move(_ d: Int) {
        let ids = visible.flatMap { $0.items.map(\.id) }
        guard !ids.isEmpty else { cursor = nil; return }
        guard let c = cursor, let i = ids.firstIndex(of: c) else { cursor = ids[0]; return }
        cursor = ids[min(ids.count - 1, max(0, i + d))]
    }

    /// Tacha el marcado; si al hacerlo desaparece de la lista, el marcado pasa al de al lado.
    public func toggleCursor() {
        guard let c = cursor else { return }
        let ids = visible.flatMap { $0.items.map(\.id) }, i = ids.firstIndex(of: c) ?? 0
        toggle(c)
        let now = visible.flatMap { $0.items.map(\.id) }
        if !now.contains(c) { cursor = now.isEmpty ? nil : now[min(i, now.count - 1)] }
    }
}
