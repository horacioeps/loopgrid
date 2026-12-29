import Foundation

/// SCRATCH surface: the chosen clip, to draw it (`RemoteState.scratch`).
public struct RemoteScratch: Codable, Sendable, Equatable {
    public var track: Int
    public var scene: Int
    public var name: String
    /// Fine waveform: `ScratchWave.points` peaks from 0 to 255, in base64.
    public var wave: String
    /// Length in beats (0 for a one-shot hit) and in seconds at the current tempo.
    public var beats: Double
    public var seconds: Double
    /// The clip is playing on its track (the playhead moves on its own when there is no finger).
    public var playing: Bool

    public init(track: Int, scene: Int, name: String, wave: String, beats: Double, seconds: Double, playing: Bool) {
        self.track = track
        self.scene = scene
        self.name = name
        self.wave = wave
        self.beats = beats
        self.seconds = seconds
        self.playing = playing
    }

    public var waveBytes: [UInt8] { Data(base64Encoded: wave).map(Array.init) ?? [] }
}

public enum ScratchWave {
    /// Peaks of the fine waveform: with 1 bar on screen and an 8-bar clip, 64 per bar.
    public static let points = 2048
}

/// Commands of the SCRATCH surface.
///
/// The finger doesn't send absolute positions, but how far it has moved the record since it
/// touched it (`d`, in fractions of the clip, positive = forward): that way, on touch, the record
/// stays where it was and doesn't jump. Each sample carries the time of the sending device (`t`,
/// seconds on its clock): the engine plays it with a fixed delay (`delay`) and joins the points
/// with straight lines, so what arrives in bursts over the network sounds with the finger's rhythm.
public enum ScratchCommand: Codable, Sendable, Equatable {
    /// Choose the clip (opens the surface; what is playing doesn't change yet).
    case arm(track: Int, scene: Int)
    /// Finger on the record: it stops in ~12 ms. `fader` 0...1 (the Y axis cut).
    case grab(t: Double, fader: Double, delay: Double)
    case move(t: Double, d: Double, fader: Double)
    /// On release, it fades back to what is playing underneath, which kept going in tempo.
    case release(t: Double)
    /// The cut without a finger on the record (CUT button with the other hand): instantly.
    case fader(Double)
    case disarm
}
