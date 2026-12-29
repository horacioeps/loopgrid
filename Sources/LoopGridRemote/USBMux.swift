#if os(macOS)
import Foundation

/// Connection with the iPad over the USB cable, through `usbmuxd` (the service that Xcode
/// uses to talk to devices). Faster and, above all, without the Wi-Fi spikes:
/// measured over Wi-Fi, between 4 and 375 ms round trip.
///
/// usbmuxd protocol: Unix socket at /var/run/usbmuxd, each message with a header of
/// 16 bytes (total length, version 1, type 8 = plist, tag) and an XML plist. "Listen"
/// reports the devices being plugged in; "Connect" turns the socket into a TCP channel
/// to a port on the device.
public final class USBMuxConnector: @unchecked Sendable {
    public var onLink: ((RemoteLink) -> Void)?
    public var onLog: ((String, [String: Any]) -> Void)?
    private let port: UInt16
    private var attached: [Int: String] = [:]   // DeviceID → serial number
    private var connected: Set<Int> = []
    private var listenFD: Int32 = -1
    private var timer: Timer?
    /// Connections go on their own queue: listening is a loop that never ends and
    /// has its own thread. (At first they shared a queue and connections never got out.)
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

    // MARK: - usbmuxd messages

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

    /// Own thread: notices of devices being plugged and unplugged.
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
                        self.onLog?("iPad plugged in over USB", ["device": id, "serial": serial])
                        self.tryConnectAll()
                    }
                } else if type == "Detached", let id = reply["DeviceID"] as? Int {
                    DispatchQueue.main.async {
                        if self.attached.removeValue(forKey: id) != nil {
                            self.onLog?("iPad unplugged", ["device": id])
                        }
                        self.connected.remove(id)
                    }
                }
            }
            close(fd)
            Thread.sleep(forTimeInterval: 2)
        }
    }

    /// Every 2 s: for each plugged iPad with no open channel, try to open one (the app may
    /// not be open yet).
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
                    self.onLog?("USB channel open", ["device": id, "port": Int(port)])
                    self.onLink?(link)
                    // When the channel closes, try again on the next turn.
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
        msg["PortNumber"] = Int(((port & 0xFF) << 8) | (port >> 8)) // in network order
        // Number: 0 = open; 3 = refused (the iPad app is not open yet).
        guard send(fd, msg), let reply = receive(fd), reply["MessageType"] as? String == "Result",
              (reply["Number"] as? Int) == 0 else {
            close(fd)
            return -1
        }
        return fd
    }
}
#endif
