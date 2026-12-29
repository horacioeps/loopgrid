import Combine
import Foundation
import LoopGridRemote

/// Whom the Launch Control XL 3 controls, wherever it's plugged in.
///
/// | plugged into | controls the Mac | controls the iPad (Standalone) |
/// |---|---|---|
/// | Mac | direct | over USB cable or wifi |
/// | iPad | over USB cable or wifi | direct |
///
/// There's one in each device. The side where it's plugged in (`device`) decides: it holds the choice
/// (`target`, `deck`), passes what comes from the controller to whoever and returns LEDs and screen to it.
/// All the controller logic (`LaunchControlXL3`) always runs on the side that plays: only
/// MIDI messages go over the link.
public final class LaunchControlHub: ObservableObject {
    /// The other device, connected.
    public final class Peer {
        public let id: ObjectIdentifier
        public let transport: () -> String
        public let send: (RemoteMessage) -> Void
        public internal(set) var status: LCStatus?
        /// Over the cable (2 ms round trip) and not over wifi (25, with spikes).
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
        /// Chosen by hand, but it's not there: nothing else gets controlled by accident.
        case nobody(String)
        case none
    }

    public let side: LinkSide
    private let name: String
    private let device: LaunchControlDevice
    private let defaults: UserDefaults?
    /// This side's session for a deck (nil: nothing of its own plays here, the iPad in Remote).
    public var session: (LCDeck) -> SessionController? = { _ in nil }
    public var title: () -> String = { "LoopGrid" }
    public var hasB: () -> Bool = { false }

    @Published public private(set) var target: LCTarget
    @Published public private(set) var deck: LCDeck
    @Published public private(set) var destination = Destination.none
    @Published public private(set) var peers: [Peer] = []
    /// TOGETHER: which one plays (in automatic, the controller goes to that one).
    public var together: LinkSide? { didSet { if together != oldValue { route() } } }
    /// Something on the other side or the controller changes (for non-SwiftUI things).
    public var onPeersChanged: (() -> Void)?

    /// Controller here controlling here, and the one there controlling here.
    private var own: LaunchControlXL3?
    private var guest: LaunchControlXL3?
    private var guestPeer: ObjectIdentifier?
    private var guestDeck = LCDeck.visible
    private var guestQueue: [[UInt8]] = []
    private var autoPeer: ObjectIdentifier?
    /// Automatic: those already decided whether to control or not (once per arrival).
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

    // MARK: - State

    public var hasDevice: Bool { device.connected }
    /// The best of the connected ones: with an open song and by cable, first.
    public var bestPeer: Peer? {
        let good = peers.filter { $0.status?.side == side.other }
        return good.first { $0.status?.ready == true && $0.cabled } ?? good.first { $0.status?.ready == true } ?? good.first
    }
    /// Where it is plugged in, if anywhere.
    public var deviceSide: LinkSide? {
        if device.connected { return side }
        return peers.contains { $0.status?.device == true } ? side.other : nil
    }
    private var devicePeer: Peer? { peers.first { $0.status?.device == true } }
    /// What's chosen, whether plugged in here or there.
    public var shownTarget: LCTarget { device.connected ? target : devicePeer?.status?.target ?? target }
    public var shownDeck: LCDeck { device.connected ? deck : devicePeer?.status?.deck ?? deck }
    /// Whom it controls right now.
    public var controlled: LinkSide? {
        guard device.connected else { return devicePeer?.status?.controls }
        switch destination {
        case .here: return side
        case .peer: return side.other
        case .nobody, .none: return nil
        }
    }

    /// One sentence for the button and the panel.
    public var summary: String {
        guard let d = deviceSide else { return "Launch Control not plugged in" }
        func n(_ s: LinkSide) -> String { s == .mac ? "Mac" : "iPad" }
        guard let c = controlled else {
            if case .nobody(let why) = destination { return why }
            return "Launch Control: nothing to control"
        }
        return c == d ? "Launch Control → \(n(c))" : "Launch Control (\(n(d))) → \(n(c))"
    }

    // MARK: - Choosing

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
        trace("midi", "controller: choice", ["target": target.rawValue, "deck": deck.rawValue])
        route()
        changed()
    }

    private func peer(_ id: ObjectIdentifier) -> Peer? { peers.first { $0.id == id } }

    /// Where what comes from the controller here goes now.
    private func resolve() -> Destination {
        guard device.connected else { return .none }
        let here = session(deck) != nil
        let other = bestPeer.flatMap { $0.status?.ready == true ? $0 : nil }
        func there() -> Destination {
            if let other { return .peer(other.id) }
            // The iPad in Remote controls the same as the Mac: it's this side's.
            if side == .mac, here, let b = bestPeer, b.status?.ready == false { return .here }
            return .nobody(side == .mac ? "iPad not connected" : "Mac not connected")
        }
        switch target {
        case .mac: return side == .mac ? (here ? .here : .none) : there()
        case .pad: return side == .pad ? (here ? .here : .nobody("Open a song")) : there()
        case .auto:
            if let t = together {
                if t == side { return here ? .here : .none }
                if let other { return .peer(other.id) }
            }
            if side == .pad { return here ? .here : other.map { .peer($0.id) } ?? .none }
            // Mac: to the cabled iPad with an open song, unless the Mac was already playing
            // when it arrived. Decided on arrival and unchanged midway, to avoid jumping without warning.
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

    /// Recomputes whom it controls and, if it changes, releases one and takes the other.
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
            screen("Controller", why)
        case .none:
            dark()
        }
        trace("midi", "the controller drives", ["destination": controlled?.rawValue ?? "nobody", "from": side.rawValue, "target": target.rawValue,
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

    /// Visible deck changing, new song, deck B removed…
    private func refreshDeck() {
        if destination == .here, let s = session(deck) { own?.use(s) }
        if guestPeer != nil, let s = session(guestDeck) { guest?.use(s) }
    }

    // MARK: - The controller here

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
        case .nobody(let why): if pressed { screen("Controller", why) }
        case .none: break
        }
    }

    /// Shift + Mute/Select: from the Mac to the iPad and back.
    private func swapTarget() {
        let to = (controlled ?? side).other
        if to != side, bestPeer?.status?.ready != true {
            screen(to == .pad ? "iPad" : "Mac", "not connected")
            return
        }
        if to == side, session(deck) == nil { screen("Here", "open a song"); return }
        choose(target: to == .mac ? .mac : .pad)
        screen("Controller", to == .mac ? "Mac" : "iPad")
    }

    /// Shift + Track ‹ / ›: plato A / B.
    private func pickDeck(_ d: LCDeck) {
        let b: Bool
        if case .peer(let id) = destination { b = peer(id)?.status?.hasB ?? false } else { b = hasB() }
        if d == .b, !b { screen("Deck B", "empty"); return }
        choose(deck: d)
        screen("Controller", d == .b ? "Deck B" : "Deck A")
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

    // MARK: - The other side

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
            trace("midi", "a controller on the other device drives this session", ["deck": d.rawValue, "transport": p.transport()])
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

    /// LEDs and screen to the other side: one loop turn's worth, bundled in one message.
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

    // MARK: - Telling it

    private func status() -> LCStatus {
        let s = session(.a)
        return LCStatus(side: side, name: name, device: device.connected, ready: s != nil, title: title(),
                        playing: s?.playingSlot.contains { $0 != nil } ?? false, hasB: hasB(),
                        target: target, deck: deck, controls: device.connected ? controlled : nil)
    }

    /// Something here changed (song, visible deck, transport): recompute and tell the other.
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
