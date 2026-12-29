import AVFoundation
import CoreGraphics
import CoreText
import CoreVideo
import Foundation

/// A slice of what just played, as video (the waveform advancing, for social media) or audio only.
public enum ShareClip {
    public enum Shape: String, CaseIterable, Sendable {
        case square, vertical
        public var title: String { self == .square ? "Square" : "Vertical" }
        var size: (w: Int, h: Int) { self == .square ? (1080, 1080) : (1080, 1920) }
    }

    public enum ShareError: Error, CustomStringConvertible {
        case write(String)
        public var description: String { if case .write(let m) = self { return m }; return "" }
    }

    static let fps: Int32 = 30

    /// AAC a 256 kbps.
    public static func writeAudio(_ b: StereoBuffer, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: b.sampleRate, AVNumberOfChannelsKey: 2,
                                                            AVEncoderBitRateKey: 256_000], commonFormat: .pcmFormatFloat32, interleaved: false)
        let step = 1 << 16
        var i = 0
        while i < b.frames {
            let n = min(step, b.frames - i)
            guard let p = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(n)) else { throw ShareError.write("out of memory") }
            p.frameLength = AVAudioFrameCount(n)
            b.left.withUnsafeBufferPointer { p.floatChannelData![0].update(from: $0.baseAddress! + i, count: n) }
            b.right.withUnsafeBufferPointer { p.floatChannelData![1].update(from: $0.baseAddress! + i, count: n) }
            try f.write(from: p)
            i += n
        }
        f.close()
    }

    /// H.264 + AAC. `title` goes large and `subtitle` below: only what is passed shows in the picture.
    public static func writeVideo(_ b: StereoBuffer, title: String, subtitle: String, shape: Shape, to url: URL) throws {
        let audio = url.deletingPathExtension().appendingPathExtension("tmp.m4a")
        defer { try? FileManager.default.removeItem(at: audio) }
        try writeAudio(b, to: audio)
        try? FileManager.default.removeItem(at: url)
        let (w, h) = shape.size
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
                                                                           AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        let reader = try AVAssetReader(asset: AVURLAsset(url: audio))
        guard let track = reader.asset.tracks(withMediaType: .audio).first else { throw ShareError.write("no audio") }
        // The AAC passes through as is: not compressed twice.
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(out)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: (track.formatDescriptions.first as! CMFormatDescription))
        writer.add(video)
        writer.add(sound)
        writer.shouldOptimizeForNetworkUse = true
        guard writer.startWriting(), reader.startReading() else { throw ShareError.write("\(writer.error ?? reader.error ?? ShareError.write("could not start"))") }
        writer.startSession(atSourceTime: .zero)

        let seconds = Double(b.frames) / b.sampleRate, count = max(1, Int((seconds * Double(fps)).rounded(.up)))
        let bars = 90, peaks = envelope(b, points: bars)
        let done = DispatchGroup()
        let q = DispatchQueue(label: "loopgrid.share.video"), qa = DispatchQueue(label: "loopgrid.share.audio")
        done.enter()
        var i = 0
        video.requestMediaDataWhenReady(on: q) {
            while video.isReadyForMoreMediaData {
                guard i < count, let pool = adaptor.pixelBufferPool else { video.markAsFinished(); done.leave(); return }
                var pb: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                guard let pb else { video.markAsFinished(); done.leave(); return }
                draw(pb, w: w, h: h, progress: Double(i) / Double(count), peaks: peaks, title: title, subtitle: subtitle)
                if !adaptor.append(pb, withPresentationTime: CMTime(value: Int64(i), timescale: fps)) { video.markAsFinished(); done.leave(); return }
                i += 1
            }
        }
        done.enter()
        sound.requestMediaDataWhenReady(on: qa) {
            while sound.isReadyForMoreMediaData {
                guard let s = out.copyNextSampleBuffer(), sound.append(s) else { sound.markAsFinished(); done.leave(); return }
            }
        }
        done.wait()
        let end = DispatchSemaphore(value: 0)
        writer.finishWriting { end.signal() }
        end.wait()
        guard writer.status == .completed else { throw ShareError.write("\(writer.error.map { "\($0)" } ?? "the video could not be finished")") }
    }

    static func envelope(_ b: StereoBuffer, points: Int) -> [Double] {
        let p = (0..<points).map { k -> Double in
            let a = k * b.frames / points, e = max(a + 1, (k + 1) * b.frames / points)
            var s = 0.0
            for i in stride(from: a, to: min(e, b.frames), by: 3) { s += Double(b.left[i] * b.left[i] + b.right[i] * b.right[i]) }
            return (s / Double(max(1, (e - a) / 3))).squareRoot()
        }
        let top = max(p.max() ?? 0, 1e-6)
        return p.map { max(0.04, pow($0 / top, 0.7)) }
    }

    private static func draw(_ pb: CVPixelBuffer, w: Int, h: Int, progress: Double, peaks: [Double], title: String, subtitle: String) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        let W = CGFloat(w), H = CGFloat(h), margin: CGFloat = 90
        c.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let green = CGColor(red: 0.38, green: 0.78, blue: 0.42, alpha: 1), gray = CGColor(red: 0.32, green: 0.32, blue: 0.32, alpha: 1)
        let step = (W - 2 * margin) / CGFloat(peaks.count), mid = H * 0.46, tall = min(W, H) * 0.2
        for (i, p) in peaks.enumerated() {
            c.setFillColor(Double(i) / Double(peaks.count) <= progress ? green : gray)
            let y = tall * CGFloat(p)
            c.fill(CGRect(x: margin + CGFloat(i) * step, y: mid - y, width: step * 0.62, height: 2 * y))
        }
        text(c, title, size: 64, bold: true, x: margin, y: mid + tall + 130, width: W - 2 * margin, color: CGColor(gray: 0.95, alpha: 1))
        text(c, subtitle, size: 36, bold: false, x: margin, y: mid + tall + 70, width: W - 2 * margin, color: CGColor(gray: 0.62, alpha: 1))
        text(c, "LoopGrid", size: 34, bold: true, x: margin, y: mid - tall - 110, width: W - 2 * margin, color: green)
    }

    private static func text(_ c: CGContext, _ s: String, size: CGFloat, bold: Bool, x: CGFloat, y: CGFloat, width: CGFloat, color: CGColor) {
        guard !s.isEmpty, let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil) else { return }
        let a = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, a))
        let dots = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "…" as CFString, a))
        c.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateTruncatedLine(line, Double(width), .end, dots) ?? line, c)
    }
}
