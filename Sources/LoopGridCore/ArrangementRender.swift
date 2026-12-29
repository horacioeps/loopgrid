import Foundation

/// An arrangement written to an audio file, without a sound card and faster than real time.
public enum ArrangementRender {
    public enum Failure: Error, CustomStringConvertible {
        case empty, silent
        public var description: String {
            switch self {
            case .empty: return "the arrangement is empty, or its clips are not in this session"
            case .silent: return "the arrangement came out silent"
            }
        }
    }

    /// `tail`: seconds left at the end for the effects to die away.
    public static func audio(file: SessionController.File, blocks: [Arrangement.Block], sampleRate sr: Double = 48000, tail: Double = 1) throws -> StereoBuffer {
        let session = SessionController(mixer: Mixer(sampleRate: sr, bpm: file.bpm), synchronous: true)
        session.useCache = true
        session.scapes.persist = false
        session.auto.learning = false
        session.restore(file)
        session.arranger.use(blocks)
        session.pump()
        guard session.arranger.play(from: blocks.first?.id) else { throw Failure.empty }
        let total = Int((Double(blocks.reduce(0) { $0 + $1.bars } * 4) * 60 / file.bpm + tail) * sr)
        var out = StereoBuffer(frames: total, sampleRate: sr)
        var f = 0
        out.left.withUnsafeMutableBufferPointer { l in
            out.right.withUnsafeMutableBufferPointer { r in
                while f < total {
                    let n = min(480, total - f)
                    session.mixer.render(frames: n, left: l.baseAddress! + f, right: r.baseAddress! + f)
                    session.pump()
                    f += n
                }
            }
        }
        guard out.left.contains(where: { abs($0) > 1e-4 }) else { throw Failure.silent }
        return out
    }
}
