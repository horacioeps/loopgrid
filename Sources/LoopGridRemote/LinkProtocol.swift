import CryptoKit
import Foundation

/// Lo que se dicen el Mac y el iPad cuando el iPad está en **Autónomo** (por el cable o por la
/// wifi): a quién maneja el Launch Control (`LaunchControlHub`) y el modo JUNTOS, los dos con el
/// mismo tema (`SessionMirror`). Una versión anterior no entiende estos mensajes y los ignora.
public enum LinkSide: String, Codable, Sendable, CaseIterable {
    case mac, pad
    public var other: LinkSide { self == .mac ? .pad : .mac }
}

/// A quién maneja el Launch Control. `auto`: al iPad si está por cable con un tema abierto.
public enum LCTarget: String, Codable, Sendable, CaseIterable { case auto, mac, pad }
/// Qué plato: el que se ve en pantalla, el A o el B.
public enum LCDeck: String, Codable, Sendable, CaseIterable {
    case visible, a, b
    public var title: String { self == .visible ? "El que se ve" : self == .a ? "Plato A" : "Plato B" }
}

public enum LCMessage: Codable, Sendable, Equatable {
    case status(LCStatus)
    /// Del lado donde está enchufado al que se maneja: un mensaje MIDI del aparato.
    case input([UInt8])
    /// Al revés: LEDs y pantalla, varios mensajes juntos.
    case output([[UInt8]])
    /// «Ahora te maneja a ti» / «ya no».
    case attach(LCDeck)
    case detach
    /// Elegir desde el lado donde no está enchufado.
    case choose(target: LCTarget?, deck: LCDeck?)
}

public struct LCStatus: Codable, Sendable, Equatable {
    public var side: LinkSide
    public var name: String
    /// El Launch Control está enchufado aquí.
    public var device: Bool
    /// Hay un tema abierto que suena aquí (el iPad en Mando no: maneja el del Mac).
    public var ready: Bool
    public var title: String
    public var playing: Bool
    public var hasB: Bool
    public var target: LCTarget
    public var deck: LCDeck
    /// A quién maneja ahora (solo si está enchufado aquí).
    public var controls: LinkSide?

    public init(side: LinkSide, name: String, device: Bool, ready: Bool, title: String, playing: Bool, hasB: Bool,
                target: LCTarget, deck: LCDeck, controls: LinkSide?) {
        self.side = side
        self.name = name
        self.device = device
        self.ready = ready
        self.title = title
        self.playing = playing
        self.hasB = hasB
        self.target = target
        self.deck = deck
        self.controls = controls
    }
}

/// JUNTOS: el mismo tema abierto en el Mac y en el iPad, y lo que se toca en uno pasa en el otro.
public enum MirrorMessage: Codable, Sendable, Equatable {
    case start(MirrorStart)
    /// «Mándame tú el tuyo» (contesta con `start`).
    case ask
    /// Abierto; `missing`: clips cuyo sample no está en ese lado.
    case accepted(missing: [String])
    case refused(String)
    case stop(String)
    /// Cuál suena.
    case sounds(LinkSide)
    /// Lo que ha cambiado (`SessionMirror.flat`), y cada segundo, del que suena, todo.
    case set([String: Double])
    case full([String: Double])
    case slot(track: Int, scene: Int, clip: MirrorClip?)
    case sort(track: Int)
    /// Lo que dura un momento: pads, scratch, stutter.
    case command(RemoteCommand)
    case clockAsk(Double)
    case clock(MirrorClock)
}

public struct MirrorStart: Codable, Sendable, Equatable {
    public var title: String
    /// El fichero de sesión (JSON) tal como está ahora, con las rutas de quien lo manda.
    public var json: String
    public var sounds: LinkSide
    public init(title: String, json: String, sounds: LinkSide) {
        self.title = title
        self.json = json
        self.sounds = sounds
    }
}

public struct MirrorClip: Codable, Sendable, Equatable {
    public var path: String
    /// `SampleKind.rawValue`.
    public var kind: String?
    public var autoPitch: Bool
    public init(path: String, kind: String?, autoPitch: Bool) {
        self.path = path
        self.kind = kind
        self.autoPitch = autoPitch
    }
}

/// Dónde va la música en el que suena, en el momento de contestar.
public struct MirrorClock: Codable, Sendable, Equatable {
    /// La hora que mandó el que pregunta (su reloj): con ella mide la ida y vuelta.
    public var asked: Double
    public var beat: Double
    public var bpm: Double
    public var playing: Bool
    /// En qué tiempo entró lo que suena en cada pista (para ir en el mismo punto del loop).
    public var starts: [Double?]
    public init(asked: Double, beat: Double, bpm: Double, playing: Bool, starts: [Double?]) {
        self.asked = asked
        self.beat = beat
        self.bpm = bpm
        self.playing = playing
        self.starts = starts
    }
}

/// El mismo sample en los dos aparatos: en el iPad se llama «nombre [huella de la ruta del Mac].wav».
public enum SampleIdentity {
    public static func digest(ofMacPath path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// La huella que lleva el nombre del fichero, si es una copia del iPad; si no, la de su ruta.
    public static func id(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        if let r = name.range(of: #"\[[0-9a-f]{24}\]"#, options: .regularExpression) { return String(name[r].dropFirst().dropLast()) }
        return digest(ofMacPath: path)
    }
}
