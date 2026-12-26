#if os(macOS)
import CoreAudio
import CoreMIDI
import Foundation

/// Lo que macOS sabe de la salida de audio y de los aparatos MIDI: nombre, por dónde van y cuánto tardan.
public enum SystemWiring {
    public struct Output: Equatable, Sendable {
        public var name: String
        /// "cable USB", "Bluetooth", "integrado"…
        public var way: String
        public var bluetooth: Bool
        public var sampleRate: Double
        public var bufferFrames: Int
        /// Del mezclador al altavoz según macOS: búfer + margen + lo que declara el aparato.
        public var latencyMs: Double
    }

    public struct MIDIDevice: Equatable, Sendable {
        public var name: String
        public var maker: String
        public var way: String
        public var bluetooth: Bool
    }

    private static func get<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ zero: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v = zero, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }

    /// La salida por defecto del sistema, que es la que usa LoopGrid.
    public static func output() -> Output? {
        guard let id = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioDeviceID(0)), id != 0 else { return nil }
        var name = "Salida de audio"
        var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(id, &a, 0, nil, &n, &cf) == noErr, let s = cf?.takeRetainedValue() { name = s as String }
        let out = kAudioObjectPropertyScopeOutput
        let sr = get(id, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)) ?? 48000
        let buffer = get(id, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 512
        var frames = buffer + (get(id, kAudioDevicePropertyLatency, out, UInt32(0)) ?? 0) + (get(id, kAudioDevicePropertySafetyOffset, out, UInt32(0)) ?? 0)
        var s = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: out, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(id, &s, 0, nil, &size) == noErr, size >= 4 {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(id, &s, 0, nil, &size, &streams) == noErr, let f = streams.first {
                frames += get(f, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
            }
        }
        let t = get(id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
        let bt = t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
        let way: String
        switch t {
        case kAudioDeviceTransportTypeBuiltIn: way = "integrado"
        case kAudioDeviceTransportTypeUSB: way = "cable USB"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: way = "cable de la pantalla"
        case kAudioDeviceTransportTypeThunderbolt: way = "cable Thunderbolt"
        case kAudioDeviceTransportTypeAirPlay: way = "AirPlay (wifi)"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: way = "virtual, dentro del Mac"
        default: way = bt ? "Bluetooth" : "otro"
        }
        return Output(name: name, way: way, bluetooth: bt, sampleRate: sr, bufferFrames: Int(buffer), latencyMs: sr > 0 ? Double(frames) / sr * 1000 : 0)
    }

    /// Los aparatos MIDI encendidos (sin los buses internos del Mac).
    public static func midi() -> [MIDIDevice] {
        func text(_ o: MIDIObjectRef, _ k: CFString) -> String {
            var s: Unmanaged<CFString>?
            return MIDIObjectGetStringProperty(o, k, &s) == noErr ? (s?.takeRetainedValue() as String?) ?? "" : ""
        }
        return (0..<MIDIGetNumberOfDevices()).map(MIDIGetDevice).compactMap { d in
            var off: Int32 = 0
            MIDIObjectGetIntegerProperty(d, kMIDIPropertyOffline, &off)
            let driver = text(d, kMIDIPropertyDriverOwner), name = text(d, kMIDIPropertyName)
            guard off == 0, !name.isEmpty, !driver.contains("IAC"), MIDIDeviceGetNumberOfEntities(d) > 0 else { return nil }
            let bt = driver.contains("Bluetooth"), net = driver.contains("RTP") || driver.contains("Network")
            // La sesión de red del Mac sale siempre, aunque nadie la use.
            if net { return nil }
            return MIDIDevice(name: name, maker: text(d, kMIDIPropertyManufacturer), way: bt ? "Bluetooth" : "cable USB", bluetooth: bt)
        }
    }
}
#endif
