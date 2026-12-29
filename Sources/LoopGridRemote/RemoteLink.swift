import Foundation
import Network

/// Port on which the iPad app waits for the connection over the USB cable.
public extension RemoteProtocol {
    static let usbPort: UInt16 = 47_821
}

/// A connection: one-line JSON messages in each direction. All on the main queue.
///
/// It runs over the network (NWConnection) or over an already open socket: the USB cable channel
/// that `usbmuxd` provides on the Mac is a file descriptor, not something Network can adopt.
public final class RemoteLink: @unchecked Sendable {
    public let connection: NWConnection?
    public var onMessage: ((RemoteMessage) -> Void)?
    public var onState: ((NWConnection.State) -> Void)?
    /// "wifi", "cable" (network over USB-C or Ethernet), "usb" (usbmuxd channel) or "red".
    /// For network connections it's decided on connecting, by looking at the interface used.
    public private(set) var transport: String
    public var peerDescription: String
    /// An iPad in Standalone: it wants neither the Mac's state nor its meters (it plays itself).
    public var standalone = false
    /// How it introduced itself, and the last round trips in ms (CONNECTIONS).
    public internal(set) var hello: RemoteHello?
    public private(set) var rtts: [Double] = []
    public func measured(_ ms: Double) { rtts = rtts.suffix(29) + [ms] }
    /// From this same device (Claude, the tests).
    public var isLocal: Bool {
        guard case .hostPort(let h, _)? = connection?.currentPath?.remoteEndpoint ?? connection?.endpoint else { return false }
        let s = "\(h)"
        return s.hasPrefix("127.") || s.hasPrefix("::1") || s.hasPrefix("::ffff:127.")
    }
    private var buffer = Data()
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private let writeQueue = DispatchQueue(label: "loopgrid.link.write")
    private var closed = false

    public init(connection: NWConnection) {
        self.connection = connection
        transport = "wifi"
        peerDescription = "\(connection.endpoint)"
    }

    /// Over an already connected socket (the USB cable). The connection keeps the descriptor.
    public init(socket fd: Int32, description: String) {
        connection = nil
        self.fd = fd
        transport = "usb"
        peerDescription = description
    }

    /// TCP without Nagle: a key press can't wait to be bundled with others. No direct
    /// connection between devices (AWDL): it makes the wifi chip hop channels and latency
    /// went from 27 ms on average to 83, with peaks of 300.
    public static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        let p = NWParameters(tls: nil, tcp: tcp)
        p.includePeerToPeer = false
        return p
    }

    public static func connect(to endpoint: NWEndpoint) -> RemoteLink {
        RemoteLink(connection: NWConnection(to: endpoint, using: parameters))
    }

    public func start() {
        if let connection {
            connection.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if case .ready = state, let path = connection.currentPath {
                        self.transport = path.usesInterfaceType(.wiredEthernet) ? "cable"
                            : path.usesInterfaceType(.wifi) ? "wifi" : "red"
                    }
                    self.onState?(state)
                }
            }
            connection.start(queue: .main)
            receive()
            return
        }
        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.readSocket() }
        source.resume()
        readSource = source
        DispatchQueue.main.async { self.onState?(.ready) }
    }

    public func cancel() {
        if let connection {
            connection.cancel()
            return
        }
        closeSocket()
    }

    public func send(_ message: RemoteMessage) {
        guard let data = message.encoded() else { return }
        send(data: data)
    }

    public func send(data: Data) {
        if let connection {
            connection.send(content: data, completion: .contentProcessed { _ in })
            return
        }
        let fd = self.fd
        writeQueue.async { [weak self] in
            data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                    if n <= 0 {
                        DispatchQueue.main.async { self?.closeSocket() }
                        return
                    }
                    off += n
                }
            }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let msg = RemoteMessage.decode(Data(line)) { onMessage?(msg) }
        }
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { consume(data) }
            if isComplete || error != nil {
                connection?.cancel()
                return
            }
            receive()
        }
    }

    private func readSocket() {
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        let n = Darwin.read(fd, &chunk, chunk.count)
        if n > 0 {
            consume(Data(chunk[0..<n]))
        } else {
            closeSocket()
        }
    }

    private func closeSocket() {
        guard !closed, fd >= 0 else { return }
        closed = true
        readSource?.cancel()
        readSource = nil
        Darwin.close(fd)
        onState?(.cancelled)
    }
}

/// The Mac side: listens, advertises over Bonjour and hands out messages to connected iPads.
public final class RemoteServer: @unchecked Sendable {
    public private(set) var links: [RemoteLink] = []
    public var onCommand: ((RemoteCommand, RemoteLink) -> Void)?
    /// A new iPad: the full state has to be sent to it.
    public var onConnect: ((RemoteLink) -> Void)?
    /// It left (unplugged, closed the app, lost wifi).
    public var onDisconnect: ((RemoteLink) -> Void)?
    /// It said hello: now it's known whether it's in Remote or Standalone (`link.standalone`).
    public var onHello: ((RemoteHello, RemoteLink) -> Void)?
    /// Launch Control and TOGETHER (`LinkProtocol.swift`).
    public var onPeerMessage: ((RemoteMessage, RemoteLink) -> Void)?
    public var onLog: ((String, [String: Any]) -> Void)?
    /// Round trip measured from the Mac, in ms, per link.
    public var onLatency: ((RemoteLink, Double) -> Void)?
    private var listener: NWListener?
    public private(set) var port: UInt16 = 0
    /// Now listening, on this port.
    public var onPort: ((UInt16) -> Void)?

    public init() {}

    /// port 0: any free one. `advertise`: advertise over Bonjour with this name. `type`: the
    /// Bonjour service (that of the iPad 2 landscape remote is another, `ScapeRemote.serviceType`).
    public func start(port: UInt16 = RemoteProtocol.defaultPort, advertise name: String?,
                      type: String = RemoteProtocol.serviceType) throws {
        let listener = try NWListener(using: RemoteLink.parameters, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        if let name { listener.service = NWListener.Service(name: name, type: type) }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                self.port = listener.port?.rawValue ?? 0
                self.onPort?(self.port)
            }
            self.onLog?("server", ["state": "\(state)", "port": Int(listener.port?.rawValue ?? 0)])
        }
        listener.newConnectionHandler = { [weak self] conn in
            DispatchQueue.main.async { self?.adopt(RemoteLink(connection: conn)) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        links.forEach { $0.cancel() }
        links.removeAll()
    }

    /// Adds an already created link (network or cable) to the list of connected iPads.
    public func adopt(_ link: RemoteLink) {
        link.onMessage = { [weak self, weak link] msg in
            guard let self, let link else { return }
            switch msg {
            case .command(let c): onCommand?(c, link)
            case .ping(let t): link.send(.pong(t))
            case .hello(let h):
                link.standalone = h.mode == "standalone"
                link.hello = h
                onLog?("hello", ["name": h.name, "mode": h.mode, "version": h.version, "transport": link.transport])
                onHello?(h, link)
            case .launchControl, .mirror: onPeerMessage?(msg, link)
            case .pong(let t):
                let ms = (Date().timeIntervalSince1970 - t) * 1000
                link.measured(ms)
                onLatency?(link, ms)
            default: break
            }
        }
        link.onState = { [weak self, weak link] state in
            guard let self, let link else { return }
            switch state {
            case .ready:
                onLog?("connected", ["peer": link.peerDescription, "transport": link.transport])
                onConnect?(link)
            case .failed, .cancelled:
                let known = links.contains { $0 === link }
                links.removeAll { $0 === link }
                if known { onDisconnect?(link) }
                onLog?("disconnected", ["peer": link.peerDescription, "transport": link.transport, "clients": links.count])
            default: break
            }
        }
        links.append(link)
        link.start()
    }

    public func broadcast(_ message: RemoteMessage) {
        let to = links.filter { !$0.standalone }
        guard !to.isEmpty, let data = message.encoded() else { return }
        for l in to { l.send(data: data) }
    }
}

/// The iPad side: looks for Macs running LoopGrid on the local network.
public final class RemoteBrowser: @unchecked Sendable {
    public struct Found: Identifiable, Hashable, Sendable {
        public var id: String { name }
        public var name: String
        public var endpoint: NWEndpoint
    }

    public var onChange: (([Found]) -> Void)?
    private var browser: NWBrowser?

    public init() {}

    public func start() {
        let b = NWBrowser(for: .bonjour(type: RemoteProtocol.serviceType, domain: nil), using: RemoteLink.parameters)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { r -> Found? in
                if case .service(let name, _, _, _) = r.endpoint { return Found(name: name, endpoint: r.endpoint) }
                return nil
            }.sorted { $0.name < $1.name }
            DispatchQueue.main.async { self?.onChange?(found) }
        }
        b.start(queue: .main)
        browser = b
    }

    public func stop() {
        browser?.cancel()
    }
}
