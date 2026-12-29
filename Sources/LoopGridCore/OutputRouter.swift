#if os(macOS)
import AVFoundation
import Combine
import CoreAudio
import Foundation

/// The Mac's two outputs: main (speakers) and headphones. By default both are the system one,
/// and everything comes out together, as usual. If they are different devices, what is sent to headphones goes only there.
public final class OutputRouter: ObservableObject {
    /// Device UID; "" = the system one.
    @Published public private(set) var mainUID = ""
    @Published public private(set) var phonesUID = ""
    @Published public private(set) var devices: [SystemWiring.Device] = []
    /// Headphone volume (0...1).
    @Published public private(set) var volume = 0.8
    /// The speakers wait for the headphones (or the reverse), to hear both at once.
    @Published public private(set) var aligned = true
    /// Fine adjustment by ear, in ms: more, the speakers wait longer.
    @Published public private(set) var trimMs = 0
    /// What each side waits now, in ms.
    @Published public private(set) var waitMs = (main: 0, phones: 0)
    /// The headphones really go through another device.
    @Published public private(set) var separate = false
    @Published public private(set) var problem: String?

    private let host: AudioHost
    private let defaults: UserDefaults?
    /// Device set by hand on the main engine (nil: it follows the system one by itself).
    private var forced: AudioDeviceID?
    private var output: PhonesOutput?
    private var listener: AudioObjectPropertyListenerBlock?
    private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]

    /// `defaults` nil: tests; neither reads nor saves.
    public init(host: AudioHost, defaults: UserDefaults?) {
        self.host = host
        self.defaults = defaults
        if let d = defaults {
            mainUID = d.string(forKey: "outputMain") ?? ""
            phonesUID = d.string(forKey: "outputPhones") ?? ""
            volume = d.object(forKey: "phonesVolume") as? Double ?? 0.8
            aligned = d.object(forKey: "phonesAligned") as? Bool ?? true
            trimMs = d.integer(forKey: "phonesTrim")
        }
        host.phones.setVolume(Float(volume * volume))
        host.onSilent = { [weak self] in self?.output?.setSilent($0) }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.apply() }
        listener = block
        for s in Self.watched {
            var a = Self.address(s)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        }
        apply()
    }

    deinit {
        guard let block = listener else { return }
        for s in Self.watched {
            var a = Self.address(s)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main, block)
        }
    }

    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    // MARK: What is chosen

    public func setMain(_ uid: String) { mainUID = uid; save(); apply() }
    public func setPhones(_ uid: String) { phonesUID = uid; save(); apply() }
    /// To the next device in the list (and, after the last, the system one).
    public func cycle(phones: Bool) {
        let all = [""] + devices.map(\.uid), now = phones ? phonesUID : mainUID
        let next = all[((all.firstIndex(of: now) ?? 0) + 1) % all.count]
        phones ? setPhones(next) : setMain(next)
    }

    public func setVolume(_ v: Double) {
        volume = max(0, min(1, v))
        host.phones.setVolume(Float(volume * volume))
        save()
    }

    public func setAligned(_ on: Bool) { aligned = on; save(); align() }
    public func setTrim(_ ms: Int) { trimMs = max(-400, min(400, ms)); save(); align() }

    public func name(_ uid: String) -> String {
        if uid.isEmpty { return "The system output" + (devices.first { $0.id == SystemWiring.defaultOutput }.map { " (\($0.name))" } ?? "") }
        return devices.first { $0.uid == uid }?.name ?? defaults?.string(forKey: "outputName.\(uid)") ?? "Device not connected"
    }

    /// Where the main output goes now.
    public var mainDevice: AudioDeviceID? { devices.first { $0.uid == mainUID }?.id ?? SystemWiring.defaultOutput }
    public var phonesDevice: AudioDeviceID? { phonesUID.isEmpty ? SystemWiring.defaultOutput : devices.first { $0.uid == phonesUID }?.id }
    public var reserveAndGaps: (Int, Int) { (host.phones.ring.reserve, host.phones.ring.underruns) }

    private func save() {
        guard let d = defaults else { return }
        d.set(mainUID, forKey: "outputMain")
        d.set(phonesUID, forKey: "outputPhones")
        for u in [mainUID, phonesUID] { if let n = devices.first(where: { $0.uid == u })?.name { d.set(n, forKey: "outputName.\(u)") } }
        d.set(volume, forKey: "phonesVolume")
        d.set(aligned, forKey: "phonesAligned")
        d.set(trimMs, forKey: "phonesTrim")
    }

    // MARK: Applying it

    private func apply() {
        let list = SystemWiring.outputs()
        if list != devices { devices = list }
        var trouble: String?
        if let main = mainDevice {
            // With nothing chosen, the engine follows the system output by itself: left alone.
            if !mainUID.isEmpty || forced != nil, forced != main {
                if host.setDevice(main) { forced = main } else { trouble = "Could not use “\(name(mainUID))” as the main output." }
            }
            if !mainUID.isEmpty, !devices.contains(where: { $0.uid == mainUID }) { trouble = "“\(name(mainUID))” is not connected: the main sound goes out through the system output." }
        }
        let to = phonesDevice
        if let to, to != mainDevice {
            if output?.device != to {
                output?.stop()
                output = PhonesOutput(device: to, ring: host.phones.ring, silent: host.isSilent)
                if output == nil { trouble = "Could not open “\(name(phonesUID))” for the headphones." }
            }
        } else {
            output?.stop()
            output = nil
            // Chosen and disconnected: its audio goes silent. It never suddenly jumps to the speakers.
            if to == nil { trouble = "“\(name(phonesUID))” is not connected: what you send to the headphones can't be heard." }
        }
        separate = output != nil
        host.phones.setSeparate(to != mainDevice)
        problem = trouble
        align()
        trace("engine", "outputs", ["main": name(mainUID), "phones": name(phonesUID), "separate": separate, "problem": trouble ?? ""])
    }

    private func align() {
        let sr = host.mixer.sampleRate
        guard separate, aligned, let m = SystemWiring.output(mainDevice), let p = SystemWiring.output(phonesDevice) else {
            host.phones.setMainDelay(0)
            host.phones.ring.setDelay(0)
            waitMs = (0, 0)
            return
        }
        // Switching from one device to another already waits two blocks and a margin.
        let ring = (2 * Double(max(m.bufferFrames, p.bufferFrames)) + 512) / sr * 1000
        let late = p.latencyMs + ring - m.latencyMs + Double(trimMs)
        host.phones.setMainDelay(Int(max(0, late) * sr / 1000))
        host.phones.ring.setDelay(Int(max(0, -late) * sr / 1000))
        waitMs = (Int(max(0, late).rounded()), Int(max(0, -late).rounded()))
    }
}

/// The second device: its own engine, reading what the mixer leaves in `PhonesRing`.
final class PhonesOutput {
    let device: AudioDeviceID
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?

    init?(device: AudioDeviceID, ring: PhonesRing, silent: Bool) {
        self.device = device
        guard engine.outputNode.use(device), let format = AVAudioFormat(standardFormatWithSampleRate: ring.sampleRate, channels: 2) else { return nil }
        ring.reset()
        let source = AVAudioSourceNode(format: format) { _, _, n, buffers -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            guard list.count >= 2, let l = list[0].mData?.assumingMemoryBound(to: Float.self), let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            ring.read(l, r, Int(n))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        setSilent(silent)
        do { try engine.start() } catch {
            trace("error", "headphones: won't start", ["error": "\(error)"])
            return nil
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, !engine.isRunning else { return }
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            do { try engine.start() } catch { trace("error", "headphones: won't restart", ["error": "\(error)"]) }
        }
    }

    func setSilent(_ on: Bool) { engine.mainMixerNode.outputVolume = on ? 0 : 1 }

    func stop() {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
        engine.stop()
    }
}

extension AVAudioOutputNode {
    /// This node plays through that device. The engine has to be stopped.
    func use(_ device: AudioDeviceID) -> Bool {
        guard let unit = audioUnit else { return false }
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }
}

extension AudioHost {
    /// Changes the main output device. The sound cuts out for an instant.
    func setDevice(_ device: AudioDeviceID) -> Bool {
        engine.stop()
        let ok = engine.outputNode.use(device)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        do { try engine.start() } catch {
            trace("error", "could not start on that device", ["error": "\(error)"])
            return false
        }
        trace("engine", "main output", ["device": Int(device), "ok": ok, "rate": engine.outputNode.outputFormat(forBus: 0).sampleRate])
        return ok
    }
}
#endif
