import Combine
import Foundation

/// MORPHING entre dos clips de una columna: el que suena se funde con otro, los dos en fase, con el
/// mismo motor que el de PAISAJES (`MorphBatch`) pero en una sola pista. Si se parecen poco y otro
/// clip de la columna hace de puente, pasa por él (A → puente → B).
public final class ClipMorpher: ObservableObject {
    public struct State: Equatable, Sendable {
        public var track: Int
        /// De lo que suena al destino, con el puente en medio si lo hay.
        public var path: [Int]
        /// 0 (lo de antes) … 1 (el destino).
        public var x: Double
        public var manual: Bool
        public var target: Int { path[path.count - 1] }
        public var bridge: Int? { path.count == 3 ? path[1] : nil }
    }

    /// Por debajo de esta nota, dos clips son «muy distintos» y se busca un puente.
    public static let farScore = 70

    @Published public private(set) var state: State?
    /// Compases que dura el fundido.
    @Published public var bars = 8

    private unowned let session: SessionController
    private var subscription: AnyCancellable?
    private var id = 0

    init(session: SessionController) {
        self.session = session
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
    }

    /// El clip que haría de puente entre dos, o nil si van bien directos o ninguno mejora.
    public func bridge(track t: Int, from a: Int, to b: Int) -> Int? {
        func f(_ s: Int) -> SampleFeatures? {
            let i = session.slot(SlotID(track: t, scene: s))
            return i.status == .ready && i.plan?.kind == .loop ? i.path.flatMap { session.suggest.features($0) } : nil
        }
        guard let fa = f(a), let fb = f(b) else { return nil }
        let direct = ClipTransition.score(fa, fb).score
        guard direct < Self.farScore else { return nil }
        let best = (0..<SessionController.scenes).filter { $0 != a && $0 != b }.compactMap { s -> (Int, Int)? in
            f(s).map { (s, min(ClipTransition.score(fa, $0).score, ClipTransition.score($0, fb).score)) }
        }.max { $0.1 < $1.1 }
        guard let best, best.1 >= direct + 8 else { return nil }
        return best.0
    }

    /// Funde lo que suena en la pista hacia esa casilla. Sin nada sonando en ella, entra poco a poco.
    @discardableResult
    public func morph(to target: SlotID, bars n: Int? = nil) -> Bool {
        let t = target.track
        guard let clip = session.clipBuffer(target), session.slot(target).status == .ready, clip.isLoop else { return false }
        guard session.transportPlaying, let from = session.playingSlot[t] else {
            session.launch(target)
            return true
        }
        guard from != target.scene else { return false }
        if session.scapes.travel.playing { session.scapes.travel.stop() }
        session.sequences.stop(t)
        var path = [from]
        if let b = bridge(track: t, from: from, to: target.scene) { path.append(b) }
        path.append(target.scene)
        let total = Double(max(1, n ?? bars) * 4)
        id -= 1
        let lane = MorphBatch.Lane(track: t, slots: path, clips: path.map { session.clipBuffer(SlotID(track: t, scene: $0)) })
        session.mixer.send(.morph(MorphBatch(id: id, lanes: [lane], steps: path.count, stepBeats: total / Double(path.count - 1))))
        state = State(track: t, path: path, x: 0, manual: false)
        trace("ui", "fundido entre clips", ["track": t, "path": path, "beats": total])
        return true
    }

    /// El fundido a mano: 0 lo de antes, 1 el destino.
    public func setPosition(_ x: Double) {
        guard let s = state else { return }
        state?.x = max(0, min(1, x))
        state?.manual = true
        session.mixer.send(.morphPosition(max(0, min(1, x))))
        if !s.manual { trace("ui", "fundido a mano", ["track": s.track]) }
    }

    /// Soltar: sigue solo hacia el destino (o vuelve, si se soltó al principio).
    public func release() {
        guard state?.manual == true else { return }
        session.mixer.send(.morphRelease)
    }

    public func cancel() {
        guard state != nil else { return }
        session.mixer.send(.morphCancel)
    }

    func handle(_ e: MixerEvent) {
        switch e {
        case .morphMoved(let i, let x, let steps, let manual) where i == id && state != nil:
            let v = steps > 1 ? x / Double(steps - 1) : 0
            // Centésimas: no hace falta redibujar más.
            if !manual, abs(v - state!.x) >= 0.01 { state!.x = v }
            if state!.manual != manual { state!.manual = manual }
        case .morphEnded(let i, _) where i == id:
            state = nil
        default:
            break
        }
    }

    func remap(_ t: Int, _ map: SlotMap) {
        guard state?.track == t else { return }
        state!.path = state!.path.map { map[$0] }
    }
}
