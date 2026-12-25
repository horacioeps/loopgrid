import Foundation

/// TRAVESÍA: ir del paisaje A al B por un camino de paisajes (los que ya hay y, si hace falta,
/// otros nuevos que cambian una pista cada vez de A hacia B). El camino se busca como el estado
/// de transición de una reacción (NEB en ORCA): el que tiene la peor transición menos mala (la
/// «barrera»), y a igualdad, la suma más baja. Lo calcula y lo toca quien suena (el Mac en Mando,
/// el iPad en Autónomo) y viaja en `RemoteLandscapes.travel` (opcional: un Mac o iPad de antes no
/// lo manda ni lo lee).
///
/// Órdenes (`param`): `scape/travel/from` y `scape/travel/to` (id del paisaje), `scape/travel/bars`
/// (compases por paso), `scape/travel/intensity` (0-1), `scape/travel/interp` (`Interp`),
/// `scape/travel/start` y `scape/travel/stop`.
///
/// MORPHING (opcional, un Mac o iPad de antes no lo conoce y no hace nada): `scape/morph` (en
/// `RemoteLandscapes`) va al paisaje con fundido cruzado o con una travesía de fundidos cruzados;
/// `scape/travel/fader` (0-1) mueve a mano el crossfader por el camino, `scape/travel/release` lo
/// suelta y `scape/travel/morphBars` son los compases por paso del morphing. La posición en directo
/// va en `RemoteMeters.morph`.
public struct RemoteTravel: Codable, Sendable, Equatable {
    /// Cómo se pasa de un paso al siguiente.
    public enum Interp: Int, CaseIterable, Sendable {
        /// Todo a la vez, en el compás (como lanzar una escena).
        case cut
        /// Las pistas que cambian bajan de volumen antes del compás y suben después.
        case fade
        /// Las pistas que cambian cierran el filtro antes del compás y lo abren después.
        case filter
        /// Las pistas que cambian entran de una en una, repartidas a lo largo del paso.
        case stagger
        /// Fundido cruzado de verdad: en cada pista que cambia, el clip que sale y el que entra suenan
        /// a la vez durante todo el paso (potencia constante), como el crossfader de un DJ. Un cliente
        /// de antes que no lo conoce lo enseña como «Fundido».
        case crossfade

        public var title: String {
            switch self {
            case .cut: return "Corte"
            case .fade: return "Fundido"
            case .filter: return "Filtro"
            case .stagger: return "Pista a pista"
            case .crossfade: return "Crossfade"
            }
        }
    }

    /// Un paso del camino: un paisaje que suena `bars` compases.
    public struct Step: Codable, Sendable, Equatable {
        /// Id del paisaje si ya existía; nil si es uno nuevo, hecho para el camino.
        public var scape: Int?
        /// Escena de cada pista (-1 callada), como en `Scape.scenes`.
        public var scenes: [Int]
        /// Nota (0-100) de la transición que llega a este paso; -1 en el primero.
        public var score: Int
        /// Nivel de energía ×10 (0-100).
        public var energy: Int

        enum CodingKeys: String, CodingKey { case scape = "id", scenes = "sc", score = "s", energy = "e" }

        public init(scape: Int?, scenes: [Int], score: Int, energy: Int) {
            self.scape = scape
            self.scenes = scenes
            self.score = score
            self.energy = energy
        }
    }

    public var from: Int?
    public var to: Int?
    /// Compases por paso (velocidad).
    public var bars: Int
    /// 0 = lo más directo posible; 1 = se permite dar un rodeo por paisajes con más energía.
    public var intensity: Double
    public var interp: Int
    /// El camino, de A (primero) a B (último). Vacío si falta A o B, o mientras se busca.
    public var steps: [Step]
    /// Nota del salto directo de A a B, para comparar.
    public var direct: Int?
    /// Índice (en `steps`) del paso más duro: el «estado de transición» (‡).
    public var barrier: Int?
    public var searching: Bool?
    public var playing: Bool
    /// Paso que suena (índice en `steps`).
    public var step: Int
    /// 0-1 del recorrido entero.
    public var progress: Double
    /// Con fundido cruzado (`Interp.crossfade`) en marcha: dónde va el crossfader, 0 (A) … 1 (B).
    /// nil sin él. Es la foto del estado; en directo, `RemoteMeters.morph`.
    public var fader: Double?
    /// El crossfader va a mano (el dedo encima).
    public var hand: Bool?
    /// La travesía la lanzó MORPHING (tocar un paisaje en la Red con Morphing encendido).
    public var morph: Bool?
    /// Compases por paso del MORPHING (1 por defecto).
    public var morphBars: Int?

    enum CodingKeys: String, CodingKey {
        case from = "a", to = "b", bars, intensity = "i", interp = "m", steps, direct = "d", barrier = "ts", searching = "q",
             playing = "on", step = "k", progress = "p", fader = "x", hand = "h", morph = "mo", morphBars = "mb"
    }

    public init(from: Int?, to: Int?, bars: Int, intensity: Double, interp: Int, steps: [Step], direct: Int?, barrier: Int?,
                searching: Bool?, playing: Bool, step: Int, progress: Double, fader: Double? = nil, hand: Bool? = nil,
                morph: Bool? = nil, morphBars: Int? = nil) {
        self.fader = fader
        self.hand = hand
        self.morph = morph
        self.morphBars = morphBars
        self.from = from
        self.to = to
        self.bars = bars
        self.intensity = intensity
        self.interp = interp
        self.steps = steps
        self.direct = direct
        self.barrier = barrier
        self.searching = searching
        self.playing = playing
        self.step = step
        self.progress = progress
    }

    public var interpolation: Interp { Interp(rawValue: interp) ?? .fade }
    /// La nota del paso más duro (la barrera del camino).
    public var barrierScore: Int? { barrier.flatMap { steps.indices.contains($0) ? steps[$0].score : nil } }

    public static func from(_ id: Int) -> RemoteCommand { .param(target: "scape/travel/from", value: Double(id)) }
    public static func to(_ id: Int) -> RemoteCommand { .param(target: "scape/travel/to", value: Double(id)) }
    public static func bars(_ n: Int) -> RemoteCommand { .param(target: "scape/travel/bars", value: Double(n)) }
    public static func intensity(_ v: Double) -> RemoteCommand { .param(target: "scape/travel/intensity", value: v) }
    public static func interp(_ i: Interp) -> RemoteCommand { .param(target: "scape/travel/interp", value: Double(i.rawValue)) }
    public static var start: RemoteCommand { .param(target: "scape/travel/start", value: 1) }
    public static var stop: RemoteCommand { .param(target: "scape/travel/stop", value: 1) }
    /// MORPHING: el crossfader a mano (0 = A … 1 = B) y soltarlo (en A vuelve a A; si no, sigue solo).
    public static func fader(_ v: Double) -> RemoteCommand { .param(target: "scape/travel/fader", value: max(0, min(1, v))) }
    public static var release: RemoteCommand { .param(target: "scape/travel/release", value: 1) }
    public static func morphBars(_ n: Int) -> RemoteCommand { .param(target: "scape/travel/morphBars", value: Double(n)) }
    /// Compases por paso del morphing que se ofrecen.
    public static let morphBarChoices = [1, 2, 4]
    /// Compases por paso que se ofrecen.
    public static let barChoices = [1, 2, 4, 8]
}
