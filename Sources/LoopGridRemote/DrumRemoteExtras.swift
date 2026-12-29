import Foundation

/// Slicing by attacks (v33): the clip armed in the grid, the one sliced onto the pads,
/// where each slice starts and its waveform. Commands: `param("drums/arm/<pista>/<escena>")`
/// (1 arms, 0 disarms), `param("drums/slicearmed")` (takes the armed one to the pads) and
/// `param("drums/slice/<pista>/<escena>")` (1 by attacks, 2 into 16 equal parts).
public struct RemoteSlices: Codable, Sendable, Equatable {
    /// [track, scene] of the armed clip.
    public var armed: [Int]?
    public var armedName: String?
    /// [track, scene] of the clip currently sliced onto the pads.
    public var source: [Int]?
    public var name: String?
    /// In equal parts (requested, or the clip has no clear attacks).
    public var even: Bool
    /// Per pad: time in the clip where its slice starts (-1 = empty pad).
    public var starts: [Double]
    /// Length of the clip, in beats.
    public var length: Double
    /// Per pad: waveform of the slice, 24 peaks from 0 to 255 in base64 ("" = empty).
    public var waves: [String]

    public init(armed: [Int]?, armedName: String?, source: [Int]?, name: String?, even: Bool, starts: [Double],
                length: Double, waves: [String]) {
        self.armed = armed
        self.armedName = armedName
        self.source = source
        self.name = name
        self.even = even
        self.starts = starts
        self.length = length
        self.waves = waves
    }

    public func waveBytes(_ pad: Int) -> [UInt8] {
        guard waves.indices.contains(pad), !waves[pad].isEmpty else { return [] }
        return Data(base64Encoded: waves[pad]).map(Array.init) ?? []
    }
}

/// A judged hit, to draw it in the rain.
public struct LessonMark: Codable, Sendable, Equatable {
    public enum Kind: Int, Codable, Sendable { case perfect = 0, early, late, missed, extra }
    /// Absolute time: that of the note (hit or not played) or that of the (extra) hit.
    public var beat: Double
    public var pad: Int
    public var kind: Kind
    /// Hit offset in ms (negative = early).
    public var ms: Int

    public init(beat: Double, pad: Int, kind: Kind, ms: Int = 0) {
        self.beat = beat
        self.pad = pad
        self.kind = kind
        self.ms = ms
    }
}

/// Best result of a lesson in one day.
public struct LessonDay: Codable, Sendable, Equatable {
    public var lesson: Int
    /// "2026-11-14"
    public var day: String
    /// Best score of the attempt (0...100), after at least two passes.
    public var score: Int
    /// Highest tempo with a pass at 90 % or more (0 = none).
    public var bpm: Double
    /// Passes played that day.
    public var passes: Int

    public init(lesson: Int, day: String, score: Int, bpm: Double, passes: Int) {
        self.lesson = lesson
        self.day = day
        self.score = score
        self.bpm = bpm
        self.passes = passes
    }
}

/// What goes with the lesson: tempo (starts slow and rises by itself), what was judged for the rain and
/// the progress by day. Commands: `param("drums/tempo")` (0 the session's, 1 the lesson's)
/// and `param("drums/ramp")` (1 rises by itself, 0 fixed).
public struct RemoteCoach: Codable, Sendable, Equatable {
    /// Tempo the lesson is going at now.
    public var bpm: Double
    /// Tempo it wants to reach.
    public var target: Double
    /// Where it rises from (65 % of the target).
    public var floor: Double
    /// First (absolute) beat that counts: pass 0 starts there.
    public var start: Double
    /// 0: the session's tempo; 1: the lesson's.
    public var tempoMode: Int
    public var ramp: Bool
    /// Complete passes and score of the last one.
    public var passes: Int
    public var lastPass: Int?
    public var marks: [LessonMark]
    /// Last days with practice (all lessons).
    public var progress: [LessonDay]

    public init(bpm: Double, target: Double, floor: Double, start: Double, tempoMode: Int, ramp: Bool, passes: Int,
                lastPass: Int?, marks: [LessonMark], progress: [LessonDay]) {
        self.bpm = bpm
        self.target = target
        self.floor = floor
        self.start = start
        self.tempoMode = tempoMode
        self.ramp = ramp
        self.passes = passes
        self.lastPass = lastPass
        self.marks = marks
        self.progress = progress
    }
}

extension RemoteDrums {
    /// The lesson in progress, also that of rebuilding a sliced clip.
    public var currentLesson: DrumCatalog.Lesson? {
        if lesson == DrumCatalog.sliceLessonID, let s = slices {
            return DrumCatalog.sliceLesson(starts: s.starts, length: s.length, name: s.name ?? "clip", bpm: coach?.target ?? 120)
        }
        return DrumCatalog.lesson(lesson)
    }
}
