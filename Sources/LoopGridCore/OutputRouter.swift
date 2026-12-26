#if os(macOS)
import AVFoundation
import Combine
import CoreAudio
import Foundation

/// Las dos salidas del Mac: la principal (altavoces) y los auriculares. De serie las dos son la del sistema,
/// y entonces todo sale junto, como siempre. Si son aparatos distintos, lo que se manda a los auriculares va solo por ellos.
public final class OutputRouter: ObservableObject {
    /// UID del aparato; "" = la del sistema.
    @Published public private(set) var mainUID = ""
    @Published public private(set) var phonesUID = ""
    @Published public private(set) var devices: [SystemWiring.Device] = []
    /// Volumen de los auriculares (0...1).
    @Published public private(set) var volume = 0.8
    /// Los altavoces esperan a los auriculares (o al revés), para oírlos a la vez.
    @Published public private(set) var aligned = true
    /// Ajuste fino a oído, en ms: más, los altavoces esperan más.
    @Published public private(set) var trimMs = 0
    /// Lo que espera cada lado ahora, en ms.
    @Published public private(set) var waitMs = (main: 0, phones: 0)
    /// Los auriculares van de verdad por otro aparato.
    @Published public private(set) var separate = false
    @Published public private(set) var problem: String?

    private let host: AudioHost
    private let defaults: UserDefaults?
    /// Aparato que se le ha puesto a mano al motor principal (nil: sigue él solo al del sistema).
    private var forced: AudioDeviceID?
    private var output: PhonesOutput?
    private var listener: AudioObjectPropertyListenerBlock?
    private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]

    /// `defaults` nil: pruebas; ni lee ni guarda.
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

    // MARK: Lo que se elige

    public func setMain(_ uid: String) { mainUID = uid; save(); apply() }
    public func setPhones(_ uid: String) { phonesUID = uid; save(); apply() }
    /// Al siguiente aparato de la lista (y, tras el último, la del sistema).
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
        if uid.isEmpty { return "La del sistema" + (devices.first { $0.id == SystemWiring.defaultOutput }.map { " (\($0.name))" } ?? "") }
        return devices.first { $0.uid == uid }?.name ?? defaults?.string(forKey: "outputName.\(uid)") ?? "Aparato desconectado"
    }

    /// Por dónde sale lo principal ahora.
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

    // MARK: Aplicarlo

    private func apply() {
        let list = SystemWiring.outputs()
        if list != devices { devices = list }
        var trouble: String?
        if let main = mainDevice {
            // Sin elegir nada, el motor sigue solo a la salida del sistema: no se toca.
            if !mainUID.isEmpty || forced != nil, forced != main {
                if host.setDevice(main) { forced = main } else { trouble = "No se pudo usar «\(name(mainUID))» como salida principal." }
            }
            if !mainUID.isEmpty, !devices.contains(where: { $0.uid == mainUID }) { trouble = "«\(name(mainUID))» no está conectado: lo principal sale por la del sistema." }
        }
        let to = phonesDevice
        if let to, to != mainDevice {
            if output?.device != to {
                output?.stop()
                output = PhonesOutput(device: to, ring: host.phones.ring, silent: host.isSilent)
                if output == nil { trouble = "No se pudo abrir «\(name(phonesUID))» para los auriculares." }
            }
        } else {
            output?.stop()
            output = nil
            // Elegidos y desconectados: lo suyo calla. Nunca salta de golpe a los altavoces.
            if to == nil { trouble = "«\(name(phonesUID))» no está conectado: lo que mandes a los auriculares no se oye." }
        }
        separate = output != nil
        host.phones.setSeparate(to != mainDevice)
        problem = trouble
        align()
        trace("engine", "salidas", ["main": name(mainUID), "phones": name(phonesUID), "separate": separate, "problem": trouble ?? ""])
    }

    private func align() {
        let sr = host.mixer.sampleRate
        guard separate, aligned, let m = SystemWiring.output(mainDevice), let p = SystemWiring.output(phonesDevice) else {
            host.phones.setMainDelay(0)
            host.phones.ring.setDelay(0)
            waitMs = (0, 0)
            return
        }
        // El paso de un aparato a otro ya espera dos bloques y un margen.
        let ring = (2 * Double(max(m.bufferFrames, p.bufferFrames)) + 512) / sr * 1000
        let late = p.latencyMs + ring - m.latencyMs + Double(trimMs)
        host.phones.setMainDelay(Int(max(0, late) * sr / 1000))
        host.phones.ring.setDelay(Int(max(0, -late) * sr / 1000))
        waitMs = (Int(max(0, late).rounded()), Int(max(0, -late).rounded()))
    }
}

/// El segundo aparato: su propio motor, que lee lo que el mezclador deja en `PhonesRing`.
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
            trace("error", "auriculares: no arranca", ["error": "\(error)"])
            return nil
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, !engine.isRunning else { return }
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            do { try engine.start() } catch { trace("error", "auriculares: no rearranca", ["error": "\(error)"]) }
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
    /// Este nodo sale por ese aparato. El motor tiene que estar parado.
    func use(_ device: AudioDeviceID) -> Bool {
        guard let unit = audioUnit else { return false }
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }
}

extension AudioHost {
    /// Cambia el aparato de lo principal. El sonido se corta un instante.
    func setDevice(_ device: AudioDeviceID) -> Bool {
        engine.stop()
        let ok = engine.outputNode.use(device)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        do { try engine.start() } catch {
            trace("error", "no se pudo arrancar en ese aparato", ["error": "\(error)"])
            return false
        }
        trace("engine", "salida principal", ["device": Int(device), "ok": ok, "rate": engine.outputNode.outputFormat(forBus: 0).sampleRate])
        return ok
    }
}
#endif
