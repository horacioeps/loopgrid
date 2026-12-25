#if os(macOS)
import Foundation

/// Conexión con el iPad por el cable USB, a través de `usbmuxd` (el servicio que usa
/// Xcode para hablar con los aparatos). Más rápido y, sobre todo, sin los picos de la wifi:
/// medido por wifi, entre 4 y 375 ms de ida y vuelta.
///
/// Protocolo de usbmuxd: socket Unix en /var/run/usbmuxd, cada mensaje con una cabecera de
/// 16 bytes (longitud total, versión 1, tipo 8 = plist, etiqueta) y un plist XML. "Listen"
/// avisa de los aparatos que se enchufan; "Connect" convierte el socket en un canal TCP
/// hasta un puerto del aparato.
public final class USBMuxConnector: @unchecked Sendable {
    public var onLink: ((RemoteLink) -> Void)?
    public var onLog: ((String, [String: Any]) -> Void)?
    private let port: UInt16
    private var attached: [Int: String] = [:]   // DeviceID → número de serie
    private var connected: Set<Int> = []
    private var listenFD: Int32 = -1
    private var timer: Timer?
    /// Las conexiones van en su propia cola: la escucha es un bucle que no termina nunca y
    /// tiene su hilo. (Al principio compartían cola y las conexiones no llegaban a salir.)
    private let queue = DispatchQueue(label: "loopgrid.usbmux.connect")

    public init(port: UInt16 = RemoteProtocol.usbPort) {
        self.port = port
    }

    public func start() {
        let thread = Thread { [weak self] in self?.listenLoop() }
        thread.name = "loopgrid.usbmux.listen"
        thread.start()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tryConnectAll() }
    }

    // MARK: - Mensajes de usbmuxd

    static func openSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = "/var/run/usbmuxd"
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { src in raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: src.prefix(raw.count))) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if ok != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    static func send(_ fd: Int32, _ dict: [String: Any], tag: UInt32 = 1) -> Bool {
        guard let body = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return false }
        var header = Data()
        for v in [UInt32(16 + body.count), 1, 8, tag] { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        let all = header + body
        return all.withUnsafeBytes { write(fd, $0.baseAddress!, all.count) == all.count }
    }

    static func readExactly(_ fd: Int32, _ n: Int) -> Data? {
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: n)
        while out.count < n {
            let r = read(fd, &chunk, n - out.count)
            if r <= 0 { return nil }
            out.append(contentsOf: chunk[0..<r])
        }
        return out
    }

    static func receive(_ fd: Int32) -> [String: Any]? {
        guard let header = readExactly(fd, 16) else { return nil }
        let length = header.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        guard length >= 16, let body = readExactly(fd, Int(length) - 16) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: body, format: nil)) as? [String: Any]
    }

    static let client: [String: Any] = ["ClientVersionString": "LoopGrid", "ProgName": "LoopGrid", "kLibUSBMuxVersion": 3]

    /// Hilo propio: avisos de aparatos que se enchufan y desenchufan.
    private func listenLoop() {
        while true {
            let fd = Self.openSocket()
            if fd < 0 {
                Thread.sleep(forTimeInterval: 5)
                continue
            }
            var msg = Self.client
            msg["MessageType"] = "Listen"
            guard Self.send(fd, msg) else { close(fd); continue }
            while let reply = Self.receive(fd) {
                let type = reply["MessageType"] as? String
                if type == "Attached", let props = reply["Properties"] as? [String: Any],
                   props["ConnectionType"] as? String == "USB", let id = props["DeviceID"] as? Int {
                    let serial = props["SerialNumber"] as? String ?? "?"
                    DispatchQueue.main.async {
                        self.attached[id] = serial
                        self.onLog?("iPad enchufado por USB", ["device": id, "serial": serial])
                        self.tryConnectAll()
                    }
                } else if type == "Detached", let id = reply["DeviceID"] as? Int {
                    DispatchQueue.main.async {
                        if self.attached.removeValue(forKey: id) != nil {
                            self.onLog?("iPad desenchufado", ["device": id])
                        }
                        self.connected.remove(id)
                    }
                }
            }
            close(fd)
            Thread.sleep(forTimeInterval: 2)
        }
    }

    /// Cada 2 s: a cada iPad enchufado sin canal abierto, se le intenta abrir (la app puede
    /// no estar abierta todavía).
    private func tryConnectAll() {
        for (id, serial) in attached where !connected.contains(id) {
            connected.insert(id)
            let port = self.port
            queue.async { [weak self] in
                let fd = Self.connectDevice(id, port: port)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard fd >= 0 else {
                        self.connected.remove(id)
                        return
                    }
                    let link = RemoteLink(socket: fd, description: "USB \(serial)")
                    self.onLog?("canal USB abierto", ["device": id, "port": Int(port)])
                    self.onLink?(link)
                    // Cuando el canal se cierre, se vuelve a intentar en el siguiente turno.
                    let watch = link.onState
                    link.onState = { [weak self] state in
                        watch?(state)
                        if case .cancelled = state { self?.connected.remove(id) }
                    }
                }
            }
        }
    }

    static func connectDevice(_ id: Int, port: UInt16) -> Int32 {
        let fd = openSocket()
        guard fd >= 0 else { return -1 }
        var msg = client
        msg["MessageType"] = "Connect"
        msg["DeviceID"] = id
        msg["PortNumber"] = Int(((port & 0xFF) << 8) | (port >> 8)) // en orden de red
        // Number: 0 = abierto; 3 = rechazado (la app del iPad no está abierta todavía).
        guard send(fd, msg), let reply = receive(fd), reply["MessageType"] as? String == "Result",
              (reply["Number"] as? Int) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }
}
#endif
