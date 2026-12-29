#if os(macOS)
import CoreAudio
import CoreMIDI
import Foundation

/// What macOS knows about the audio output and MIDI devices: name, route and latency.
public enum SystemWiring {
    public struct Output: Equatable, Sendable {
        public var name: String
        /// "cable USB", "Bluetooth", "integrado"…
        public var way: String
        public var bluetooth: Bool
        public var sampleRate: Double
        public var bufferFrames: Int
        /// From the mixer to the speaker according to macOS: buffer + margin + what the device declares.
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

    private static func text(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &cf) == noErr ? cf?.takeRetainedValue() as String? : nil
    }

    /// A device sound can come out of. `uid` does not change when unplugged.
    public struct Device: Equatable, Sendable, Identifiable {
        public var id: AudioDeviceID
        public var uid: String
        public var name: String
        public var bluetooth: Bool
    }

    /// The system default output.
    public static var defaultOutput: AudioDeviceID? {
        Self.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioDeviceID(0)).flatMap { $0 == 0 ? nil : $0 }
    }

    /// Devices with output, by name. Without those other programs create only for themselves.
    public static func outputs() -> [Device] {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var s = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr, n > 0, let uid = text(id, kAudioDevicePropertyDeviceUID) else { return nil }
            if get(id, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal, UInt32(0)) == 1 || uid.hasPrefix("CADefaultDeviceAggregate") { return nil }
            let t = get(id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
            return Device(id: id, uid: uid, name: text(id, kAudioObjectPropertyName) ?? uid, bluetooth: t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What an output is like (without saying which, the system one).
    public static func output(_ device: AudioDeviceID? = nil) -> Output? {
        guard let id = device ?? defaultOutput else { return nil }
        let name = text(id, kAudioObjectPropertyName) ?? "Audio output"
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
        case kAudioDeviceTransportTypeBuiltIn: way = "built-in"
        case kAudioDeviceTransportTypeUSB: way = "USB cable"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: way = "display cable"
        case kAudioDeviceTransportTypeThunderbolt: way = "Thunderbolt cable"
        case kAudioDeviceTransportTypeAirPlay: way = "AirPlay (wifi)"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: way = "virtual, inside the Mac"
        default: way = bt ? "Bluetooth" : "other"
        }
        return Output(name: name, way: way, bluetooth: bt, sampleRate: sr, bufferFrames: Int(buffer), latencyMs: sr > 0 ? Double(frames) / sr * 1000 : 0)
    }

    /// The MIDI devices that are on (without the Mac's internal buses).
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
            // The Mac's network session always shows up, even if nobody uses it.
            if net { return nil }
            return MIDIDevice(name: name, maker: text(d, kMIDIPropertyManufacturer), way: bt ? "Bluetooth" : "USB cable", bluetooth: bt)
        }
    }
}
#endif
