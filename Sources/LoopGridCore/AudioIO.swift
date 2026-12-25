import AVFoundation
import Foundation

/// Audio estéreo en memoria, fuera del hilo de audio. Para el hilo de audio está `ClipBuffer`.
public struct StereoBuffer: Sendable {
    public var left: [Float]
    public var right: [Float]
    public var sampleRate: Double

    public init(left: [Float], right: [Float], sampleRate: Double) {
        self.left = left
        self.right = right
        self.sampleRate = sampleRate
    }

    public init(frames: Int, sampleRate: Double) {
        left = [Float](repeating: 0, count: frames)
        right = [Float](repeating: 0, count: frames)
        self.sampleRate = sampleRate
    }

    public var frames: Int { left.count }
    public var duration: Double { Double(frames) / sampleRate }

    public var mono: [Float] {
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames { out[i] = 0.5 * (left[i] + right[i]) }
        return out
    }

    public func slice(_ range: Range<Int>) -> StereoBuffer {
        let r = range.clamped(to: 0..<frames)
        return StereoBuffer(left: Array(left[r]), right: Array(right[r]), sampleRate: sampleRate)
    }
}

public enum AudioIOError: Error, CustomStringConvertible {
    case cannotAllocate, conversionFailed(String), empty

    public var description: String {
        switch self {
        case .cannotAllocate: return "no se pudo reservar el buffer"
        case .conversionFailed(let m): return "conversión fallida: \(m)"
        case .empty: return "el fichero no tiene audio"
        }
    }
}

public enum AudioIO {
    public static let supportedExtensions: Set<String> = ["wav", "aif", "aiff", "aifc", "mp3", "m4a", "caf", "flac"]

    /// Lee cualquier formato que entienda Core Audio y lo deja en estéreo a `targetRate`.
    public static func load(url: URL, targetRate: Double) throws -> StereoBuffer {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0 else { throw AudioIOError.empty }
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw AudioIOError.cannotAllocate
        }
        try file.read(into: input)

        // Primero a estéreo a la frecuencia original (mono se duplica, más de dos canales se recortan)…
        let n = Int(input.frameLength)
        let channels = Int(format.channelCount)
        guard let data = input.floatChannelData else { throw AudioIOError.conversionFailed("sin datos float") }
        let l = Array(UnsafeBufferPointer(start: data[0], count: n))
        let r = channels > 1 ? Array(UnsafeBufferPointer(start: data[1], count: n)) : l
        let stereo = StereoBuffer(left: l, right: r, sampleRate: format.sampleRate)

        // …y luego, si hace falta, conversión de frecuencia.
        if abs(format.sampleRate - targetRate) < 0.5 { return stereo }
        return try resample(stereo, to: targetRate)
    }

    public static func resample(_ buffer: StereoBuffer, to targetRate: Double) throws -> StereoBuffer {
        guard let inFormat = AVAudioFormat(standardFormatWithSampleRate: buffer.sampleRate, channels: 2),
              let outFormat = AVAudioFormat(standardFormatWithSampleRate: targetRate, channels: 2),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let input = makePCM(buffer)
        else { throw AudioIOError.conversionFailed("formatos") }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Normal

        let capacity = AVAudioFrameCount(Double(buffer.frames) * targetRate / buffer.sampleRate) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else {
            throw AudioIOError.cannotAllocate
        }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return input
        }
        if status == .error { throw AudioIOError.conversionFailed(error?.localizedDescription ?? "?") }
        return fromPCM(output)
    }

    public static func makePCM(_ buffer: StereoBuffer) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: buffer.sampleRate, channels: 2),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(buffer.frames, 1)))
        else { return nil }
        pcm.frameLength = AVAudioFrameCount(buffer.frames)
        buffer.left.withUnsafeBufferPointer { pcm.floatChannelData![0].update(from: $0.baseAddress!, count: buffer.frames) }
        buffer.right.withUnsafeBufferPointer { pcm.floatChannelData![1].update(from: $0.baseAddress!, count: buffer.frames) }
        return pcm
    }

    public static func fromPCM(_ pcm: AVAudioPCMBuffer) -> StereoBuffer {
        let n = Int(pcm.frameLength)
        let data = pcm.floatChannelData!
        let l = Array(UnsafeBufferPointer(start: data[0], count: n))
        let r = pcm.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: n)) : l
        return StereoBuffer(left: l, right: r, sampleRate: pcm.format.sampleRate)
    }

    /// WAV float de 32 bits: lo que se escribe es exactamente lo que se ha calculado.
    public static func writeWAV(_ buffer: StereoBuffer, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: buffer.sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let pcm = makePCM(buffer) else { throw AudioIOError.cannotAllocate }
        try file.write(from: pcm)
    }
}
