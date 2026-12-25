import Combine
import Foundation
import LoopGridRemote

/// A quién maneja el Launch Control XL 3, esté enchufado donde esté.
///
/// | enchufado a | maneja el Mac | maneja el iPad (Autónomo) |
/// |---|---|---|
/// | Mac | directo | por el cable USB o la wifi |
/// | iPad | por el cable USB o la wifi | directo |
///
/// Hay uno en cada aparato. El del lado donde está enchufado (`device`) decide: lleva la elección
/// (`target`, `deck`), pasa lo que llega del mando a quien toque y le devuelve los LEDs y la pantalla.
/// Toda la lógica del mando (`LaunchControlXL3`) corre siempre en el lado que suena: por el enlace
/// solo van los mensajes MIDI.
public final class LaunchControlHub: ObservableObject {
    /// El otro aparato, conectado.
    public final class Peer {
        public let id: ObjectIdentifier
        public let transport: () -> String
        public let send: (RemoteMessage) -> Void
        public internal(set) var status: LCStatus?
        /// Por el cable (2 ms de ida y vuelta) y no por la wifi (25, con picos).
        public var cabled: Bool { transport() != "wifi" && transport() != "red" }
        init(id: ObjectIdentifier, transport: @escaping () -> String, send: @escaping (RemoteMessage) -> Void) {
            self.id = id
            self.transport = transport
            self.send = send
        }
    }

    public enum Destination: Equatable {
        case here
        case peer(ObjectIdentifier)
        /// Elegido a mano, pero no está: no se maneja otra cosa sin querer.
        case nobody(String)
        case none
    }

    public let side: LinkSide
    private let name: String
    private let device: LaunchControlDevice
    private let defaults: UserDefaults?
    /// La sesión de aquí para un plato (nil: aquí no suena nada propio, el iPad en Mando).
    public var session: (LCDeck) -> SessionController? = { _ in nil }
    public var title: () -> String = { "LoopGrid" }
    public var hasB: () -> Bool = { false }

    @Published public private(set) var target: LCTarget
    @Published public private(set) var deck: LCDeck
    @Published public private(set) var destination = Destination.none
    @Published public private(set) var peers: [Peer] = []
    /// JUNTOS: cuál suena (en automático, el mando va a ese).
    public var together: LinkSide? { didSet { if together != oldValue { route() } } }
    /// Cambia algo del otro lado o del mando (para lo que no es SwiftUI).
    public var onPeersChanged: (() -> Void)?

    /// El mando de aquí manejando lo de aquí, y el de allí manejando lo de aquí.
    private var own: LaunchControlXL3?
    private var guest: LaunchControlXL3?
    private var guestPeer: ObjectIdentifier?
    private var guestDeck = LCDeck.visible
    private var guestQueue: [[UInt8]] = []
    private var autoPeer: ObjectIdentifier?
    /// Automático: los que ya se decidió si manejar o no (una vez por cada llegada).
    private var considered: Set<ObjectIdentifier> = []
    private var shift = false
    private var lastStatus: LCStatus?
    private var statusPending = false
    private var watch: AnyCancellable?
    private weak var watched: SessionController?

    public init(side: LinkSide, name: String, device: LaunchControlDevice = LaunchControlPort(), defaults: UserDefaults? = .standard) {
        self.side = side
        self.name = name
        self.device = device
        self.defaults = defaults
        target = defaults?.string(forKey: "lcTarget").flatMap(LCTarget.init) ?? .auto
        deck = defaults?.string(forKey: "lcDeck").flatMap(LCDeck.init) ?? .visible
        device.onInput = { [weak self] in self?.input($0) }
        device.onChange = { [weak self] in
            guard let self else { return }
            objectWillChange.send()
            leave(destination)
            destination = .none
            autoPeer = nil
            considered = []
            route()
            changed()
        }
    }

    public func start() {
        device.start()
        route()
    }

    public func stop() {
        leave(destination)
        destination = .none
        device.stop()
    }

    // MARK: - Estado

    public var hasDevice: Bool { device.connected }
    /// El mejor de los conectados: con tema abierto y por cable, primero.
    public var bestPeer: Peer? {
        let good = peers.filter { $0.status?.side == side.other }
        return good.first { $0.status?.ready == true && $0.cabled } ?? good.first { $0.status?.ready == true } ?? good.first
    }
    /// Dónde está enchufado, si en alguno.
    public var deviceSide: LinkSide? {
        if device.connected { return side }
        return peers.contains { $0.status?.device == true } ? side.other : nil
    }
    private var devicePeer: Peer? { peers.first { $0.status?.device == true } }
    /// Lo elegido, esté enchufado aquí o allí.
    public var shownTarget: LCTarget { device.connected ? target : devicePeer?.status?.target ?? target }
    public var shownDeck: LCDeck { device.connected ? deck : devicePeer?.status?.deck ?? deck }
    /// A quién maneja ahora mismo.
    public var controlled: LinkSide? {
        guard device.connected else { return devicePeer?.status?.controls }
        switch destination {
        case .here: return side
        case .peer: return side.other
        case .nobody, .none: return nil
        }
    }

    /// Una frase para el botón y el panel.
    public var summary: String {
        guard let d = deviceSide else { return "Launch Control sin enchufar" }
        func n(_ s: LinkSide) -> String { s == .mac ? "Mac" : "iPad" }
        guard let c = controlled else {
            if case .nobody(let why) = destination { return why }
            return "Launch Control: nada que manejar"
        }
        return c == d ? "Launch Control → \(n(c))" : "Launch Control (\(n(d))) → \(n(c))"
    }

    // MARK: - Elegir

    public func choose(target t: LCTarget? = nil, deck d: LCDeck? = nil) {
        if !device.connected, let p = devicePeer {
            p.send(.launchControl(.choose(target: t, deck: d)))
            return
        }
        if let t, t != target {
            target = t
            defaults?.set(t.rawValue, forKey: "lcTarget")
            autoPeer = nil
            considered = []
        }
        if let d, d != deck {
            deck = d
            defaults?.set(d.rawValue, forKey: "lcDeck")
            if case .peer(let id) = destination { peer(id)?.send(.launchControl(.attach(d))) }
            if destination == .here { refreshDeck() }
        }
        trace("midi", "mando: elección", ["target": target.rawValue, "deck": deck.rawValue])
        route()
        changed()
    }

    private func peer(_ id: ObjectIdentifier) -> Peer? { peers.first { $0.id == id } }

    /// Dónde va ahora lo que llega del mando de aquí.
    private func resolve() -> Destination {
        guard device.connected else { return .none }
        let here = session(deck) != nil
        let other = bestPeer.flatMap { $0.status?.ready == true ? $0 : nil }
        func there() -> Destination {
            if let other { return .peer(other.id) }
            // El iPad en Mando maneja lo mismo que el Mac: es lo de aquí.
            if side == .mac, here, let b = bestPeer, b.status?.ready == false { return .here }
            return .nobody(side == .mac ? "iPad sin conexion" : "Mac sin conexion")
        }
        switch target {
        case .mac: return side == .mac ? (here ? .here : .none) : there()
        case .pad: return side == .pad ? (here ? .here : .nobody("Abre un tema")) : there()
        case .auto:
            if let t = together {
                if t == side { return here ? .here : .none }
                if let other { return .peer(other.id) }
            }
            if side == .pad { return here ? .here : other.map { .peer($0.id) } ?? .none }
            // Mac: al iPad por cable que tenga un tema abierto, salvo que el Mac ya estuviera sonando
            // cuando llegó. Se decide al llegar y no cambia a mitad, para no saltar sin avisar.
            if let a = autoPeer, let p = peer(a), p.cabled, p.status?.ready == true { return .peer(a) }
            autoPeer = nil
            considered = considered.filter { peer($0)?.status?.ready == true }
            if let other, other.cabled, considered.insert(other.id).inserted,
               !(session(deck)?.playingSlot.contains { $0 != nil } ?? false) {
                autoPeer = other.id
                return .peer(other.id)
            }
            return here ? .here : .none
        }
    }

    /// Recalcula a quién maneja y, si cambia, suelta a uno y coge al otro.
    private func route() {
        let next = resolve()
        guard next != destination else { return }
        let first = destination == .none
        leave(destination)
        destination = next
        switch next {
        case .here:
            guard let s = session(deck) else { break }
            let lc = own ?? LaunchControlXL3(session: s) { [weak self] in self?.title() ?? "LoopGrid" }
            own = lc
            lc.use(s)
            lc.sink = { [weak self] in self?.device.send($0) }
            lc.activate(pickup: !first)
        case .peer(let id):
            peer(id)?.send(.launchControl(.attach(deck)))
        case .nobody(let why):
            dark()
            screen("Mando", why)
        case .none:
            dark()
        }
        trace("midi", "el mando maneja", ["destination": controlled?.rawValue ?? "nadie", "from": side.rawValue, "target": target.rawValue,
                                          "transport": { if case .peer(let id) = next { return peer(id)?.transport() ?? "" }; return "" }()])
        changed()
    }

    private func leave(_ d: Destination) {
        switch d {
        case .here: own?.deactivate()
        case .peer(let id): peer(id)?.send(.launchControl(.detach))
        case .nobody, .none: break
        }
    }

    /// Plato a la vista que cambia, tema nuevo, plato B quitado…
    private func refreshDeck() {
        if destination == .here, let s = session(deck) { own?.use(s) }
        if guestPeer != nil, let s = session(guestDeck) { guest?.use(s) }
    }

    // MARK: - El mando de aquí

    private func input(_ m: [UInt8]) {
        guard m.count == 3 else { return }
        let ch = m[0] & 0x0F, cc = m[1], pressed = m[2] > 0
        if m[0] & 0xF0 == 0xB0 {
            if ch == 6, cc == 63 { shift = pressed }
            if ch == 0, shift {
                switch cc {
                case 66:
                    if pressed { swapTarget() }
                    return
                case 103, 102:
                    if pressed { pickDeck(cc == 102 ? .b : .a) }
                    return
                default: break
                }
            }
        }
        switch destination {
        case .here: own?.handle(m)
        case .peer(let id): peer(id)?.send(.launchControl(.input(m)))
        case .nobody(let why): if pressed { screen("Mando", why) }
        case .none: break
        }
    }

    /// Shift + Mute/Select: del Mac al iPad y al revés.
    private func swapTarget() {
        let to = (controlled ?? side).other
        if to != side, bestPeer?.status?.ready != true {
            screen(to == .pad ? "iPad" : "Mac", "sin conexion")
            return
        }
        if to == side, session(deck) == nil { screen("Aqui", "abre un tema"); return }
        choose(target: to == .mac ? .mac : .pad)
        screen("Mando", to == .mac ? "Mac" : "iPad")
    }

    /// Shift + Track ‹ / ›: plato A / B.
    private func pickDeck(_ d: LCDeck) {
        let b: Bool
        if case .peer(let id) = destination { b = peer(id)?.status?.hasB ?? false } else { b = hasB() }
        if d == .b, !b { screen("Plato B", "vacio"); return }
        choose(deck: d)
        screen("Mando", d == .b ? "Plato B" : "Plato A")
    }

    private func screen(_ a: String, _ b: String) {
        device.send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, 0x36, 1, 0xF7])
        for (i, t) in [a, b].enumerated() {
            device.send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x06, 0x36, UInt8(i)] + LaunchControlXL3.ascii(t) + [0xF7])
        }
        device.send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, 0x36, 0x7F, 0xF7])
    }

    /// Nadie a quien manejar: LEDs apagados.
    private func dark() {
        for i in Array(UInt8(13)...UInt8(52)) + [66, 116, 118] {
            device.send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x01, 0x53, i, 0, 0, 0, 0xF7])
        }
    }

    // MARK: - El otro lado

    public func peerUp(_ id: ObjectIdentifier, transport: @escaping () -> String, send: @escaping (RemoteMessage) -> Void) {
        guard peer(id) == nil else { return }
        peers.append(Peer(id: id, transport: transport, send: send))
        send(.launchControl(.status(status())))
    }

    public func peerDown(_ id: ObjectIdentifier) {
        guard peer(id) != nil else { return }
        if guestPeer == id { dropGuest() }
        peers.removeAll { $0.id == id }
        route()
        onPeersChanged?()
    }

    public func receive(_ m: LCMessage, from id: ObjectIdentifier) {
        guard let p = peer(id) else { return }
        switch m {
        case .status(let s):
            objectWillChange.send()
            p.status = s
            route()
            onPeersChanged?()
        case .input(let bytes):
            if guestPeer == id { guest?.handle(bytes) }
        case .output(let list):
            if destination == .peer(id) { list.forEach(device.send) }
        case .attach(let d):
            guard let s = session(d) else { return }
            let again = guestPeer == id
            guestPeer = id
            guestDeck = d
            let lc = guest ?? LaunchControlXL3(session: s) { [weak self] in self?.title() ?? "LoopGrid" }
            guest = lc
            lc.sink = { [weak self] in self?.queueGuest($0) }
            if again { lc.use(s) } else {
                lc.deactivate()
                lc.use(s)
                lc.activate(pickup: true)
            }
            trace("midi", "maneja esta sesión un mando del otro aparato", ["deck": d.rawValue, "transport": p.transport()])
        case .detach:
            if guestPeer == id { dropGuest() }
        case .choose(let t, let d):
            if device.connected { choose(target: t, deck: d) }
        }
    }

    private func dropGuest() {
        guest?.deactivate()
        guest?.sink = nil
        guestPeer = nil
        guestQueue = []
    }

    /// LEDs y pantalla hacia el otro lado: lo de una vuelta del bucle, junto en un mensaje.
    private func queueGuest(_ bytes: [UInt8]) {
        guestQueue.append(bytes)
        guard guestQueue.count == 1 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !guestQueue.isEmpty else { return }
            let list = guestQueue
            guestQueue = []
            if let id = guestPeer { peer(id)?.send(.launchControl(.output(list))) }
        }
    }

    // MARK: - Contarlo

    private func status() -> LCStatus {
        let s = session(.a)
        return LCStatus(side: side, name: name, device: device.connected, ready: s != nil, title: title(),
                        playing: s?.playingSlot.contains { $0 != nil } ?? false, hasB: hasB(),
                        target: target, deck: deck, controls: device.connected ? controlled : nil)
    }

    /// Algo de aquí cambió (tema, plato a la vista, transporte): se recalcula y se avisa al otro.
    public func changed() {
        if let s = session(.a), s !== watched {
            watched = s
            watch = s.objectWillChange.sink { [weak self] _ in self?.changed() }
        }
        guard !statusPending else { return }
        statusPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            statusPending = false
            refreshDeck()
            route()
            let now = status()
            guard now != lastStatus else { return }
            lastStatus = now
            for p in peers { p.send(.launchControl(.status(now))) }
        }
    }
}
