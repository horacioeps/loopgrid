import Foundation

/// Un sample que se puede proponer: sus medidas y dónde está.
public struct LibraryClip: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// En este aparato: se puede escuchar y poner ya.
        case local
        /// En otra librería (el hub del VPS): `key` es lo que pide el hub para bajarlo.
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

    /// «en el VPS», o nil si está aquí.
    public var whereText: String? {
        if case .remote(let source, _) = origin { return "en \(source)" }
        return nil
    }
}

/// Una librería de donde salen candidatos: hoy el índice del iPad (o del Mac); mañana, el
/// índice del hub del VPS. El buscador y el mapa por columna solo ven esto.
public protocol LibrarySource: AnyObject {
    /// «iPad», «Mac», «el VPS».
    var label: String { get }
    var items: [LibraryClip] { get }
    /// Cambia cuando cambia el contenido: el buscador rehace su preparación solo entonces.
    var generation: Int { get }
}

/// El índice de parecidos de este aparato (`SampleLibrary`): todo es local.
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

/// Un índice ya hecho con otro origen. El hub lo usará con el índice que baje del VPS:
/// `IndexLibrarySource(index: delHub, label: "el VPS") { $0.path }` y lo registra en `LibraryHub`.
public final class IndexLibrarySource: LibrarySource {
    public let label: String
    public private(set) var items: [LibraryClip]
    public private(set) var generation = 0

    /// `remoteKey`: con qué se pide cada sample al hub (por defecto, su ruta en el índice).
    /// Con `remoteKey = nil` todo se toma como local (pruebas con un índice del disco).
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

/// Enganches para el hub del VPS (los pone el código del hub; aquí no se habla con la red).
public enum LibraryHub {
    /// Librerías extra (el índice del hub). Se suman a la local; si un sample está en las
    /// dos (mismo nombre y tamaño), gana la copia local.
    public static var extraSources: [LibrarySource] = []

    /// Bajar un sample del hub: llama a `done` con la ruta local, o nil si no se pudo.
    /// Mientras nadie lo ponga, los resultados «en el VPS» se ven pero no se pueden poner.
    public static var download: ((LibraryClip, @escaping (URL?) -> Void) -> Void)?

    /// Todo junto: primero lo local, sin repetidos.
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
