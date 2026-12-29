import Foundation

// Lessons of the PADS page: the model (`Lesson`) and the catalogue by level.
extension DrumCatalog {
    /// Lesson levels, from easiest to hardest.
    public static let levels = ["Starter", "Basic", "Medium", "Advanced", "Expert"]

    public struct Lesson: Identifiable, Sendable {
        public let id: Int
        public let title: String
        /// 1...5 (`DrumCatalog.levels`).
        public let level: Int
        /// Style tempo (the lesson's; the other possible target is the session's).
        public let bpm: Double
        public let bars: Int
        /// Technique tip (which fingers, what to listen for).
        public let tip: String
        /// One row per role (may repeat with another grid). One character per step: “x” hit,
        /// “X” accented, “g” ghost note (soft), “.” nothing; “|” and spaces don't count.
        /// The steps per bar give the grid: 16 sixteenths, 24 sixteenth triplets,
        /// 12 eighth triplets, 8 eighths, 32 thirty-seconds.
        public let rows: [(Role, String)]
        /// Fingers set by hand for some role; the rest are assigned automatically (`fingering`).
        public let fingers: [(Role, Finger)]
        /// Lessons made of slices of a clip: each note on its pad, in beats.
        public let padNotes: [(beat: Double, pad: Int)]
        let lengthOverride: Double?

        public init(id: Int, title: String, level: Int = 1, bpm: Double, bars: Int, tip: String, rows: [(Role, String)],
                    fingers: [(Role, Finger)] = [], padNotes: [(beat: Double, pad: Int)] = [], length: Double? = nil) {
            self.id = id
            self.title = title
            self.level = level
            self.bpm = bpm
            self.bars = bars
            self.tip = tip
            self.rows = rows
            self.fingers = fingers
            self.padNotes = padNotes
            lengthOverride = length
        }

        /// Length of the lesson in beats (how long one pass lasts).
        public var beats: Double { lengthOverride ?? Double(bars * 4) }

        public struct Note: Sendable, Equatable {
            /// In beats from the start of the pass.
            public let beat: Double
            public let role: Role?
            /// Fixed pad (slice lessons); if not, that of the role in the kit.
            public let fixedPad: Int?
            public let accent: Bool
            public let ghost: Bool

            /// Nearest sixteenth (for the step grid).
            public var step: Int { Int((beat * 4).rounded()) }
            public func pad(names: [String]) -> Int { fixedPad ?? DrumCatalog.pad(for: role ?? .perc, names: names) }
            /// Velocity at which it sounds in the demonstration.
            public var velocity: Double { accent ? 1 : (ghost ? 0.45 : 0.75) }
        }

        static func clean(_ pattern: String) -> [Character] { pattern.filter { $0 != " " && $0 != "|" } }

        /// Steps per beat of a row (4 = sixteenths, 6 = sixteenth triplets…).
        public func stepsPerBeat(_ pattern: String) -> Double { Double(Self.clean(pattern).count) / beats }

        public var notes: [Note] {
            if !padNotes.isEmpty {
                return padNotes.map { Note(beat: $0.beat, role: nil, fixedPad: $0.pad, accent: false, ghost: false) }
                    .sorted { ($0.beat, $0.fixedPad ?? 0) < ($1.beat, $1.fixedPad ?? 0) }
            }
            return rows.flatMap { role, pattern -> [Note] in
                let per = stepsPerBeat(pattern)
                return Self.clean(pattern).enumerated().compactMap { i, c in
                    guard c == "x" || c == "X" || c == "g" else { return nil }
                    // Rounding to 1e-9: 1/3 of a beat added three times gives 1, not 0.99999…
                    let beat = (Double(i) / per * 1e9).rounded() / 1e9
                    return Note(beat: beat, role: role, fixedPad: nil, accent: c == "X", ghost: c == "g")
                }
            }
            .sorted { ($0.beat, $0.role?.rawValue ?? "") < ($1.beat, $1.role?.rawValue ?? "") }
        }

        /// Grids the lesson uses, in beats (0.25 = sixteenth; 1/6 = sixteenth triplet).
        public var divisions: [Double] {
            if !padNotes.isEmpty { return [0.25] }
            var out: [Double] = []
            for (_, p) in rows {
                let d = 1 / stepsPerBeat(p)
                if !out.contains(where: { abs($0 - d) < 1e-9 }) { out.append(d) }
            }
            return out.sorted()
        }

        /// Per sixteenth, the pads that play (16-bit mask) with the kit of `names`.
        /// Triplets go to the nearest sixteenth (the rain shows them in their place).
        public func stepMasks(names: [String]) -> [Int] {
            var m = [Int](repeating: 0, count: max(1, Int((beats * 4).rounded())))
            for n in notes {
                m[n.step % m.count] |= 1 << n.pad(names: names)
            }
            return m
        }

        /// What is wrong in the lesson with the `names` kit (empty: it's fine).
        public func problems(names: [String]) -> [String] {
            var out: [String] = []
            if title.isEmpty || tip.isEmpty { out.append("no title or no tip") }
            if !(1...DrumCatalog.levels.count).contains(level) { out.append("level \(level)") }
            if !(50...200).contains(bpm) { out.append("tempo \(bpm)") }
            for (role, p) in rows {
                let c = Self.clean(p)
                let perBar = c.count / max(1, bars)
                if c.count % max(1, bars) != 0 || ![8, 12, 16, 24, 32].contains(perBar) {
                    out.append("\(role.rawValue): \(c.count) steps in \(bars) bars")
                }
                if let bad = c.first(where: { !"xXg.".contains($0) }) { out.append("\(role.rawValue): character “\(bad)”") }
            }
            let ns = notes
            if ns.isEmpty { out.append("no notes") }
            var seen = Set<String>()
            for n in ns {
                let pad = n.pad(names: names)
                if !(0..<DrumCatalog.padCount).contains(pad) || pad >= names.count || names[pad].isEmpty {
                    out.append("note on pad \(pad + 1), empty")
                }
                if n.beat < 0 || n.beat >= beats - 1e-9 { out.append("note outside the bar: \(n.beat)") }
                let key = "\(pad)@\(Int((n.beat * 1000).rounded()))"
                if !seen.insert(key).inserted { out.append("two identical notes: pad \(pad + 1) at \(n.beat)") }
            }
            return out
        }
    }

    /// The lesson of rebuilding a sliced clip: each slice on its pad and in its place.
    public static let sliceLessonID = 100

    /// `starts`: beat where each pad's slice starts within the clip (negative = empty pad).
    public static func sliceLesson(starts: [Double], length: Double, name: String, bpm: Double) -> Lesson? {
        let notes = starts.enumerated().compactMap { i, b in b >= 0 && b < length ? (beat: b, pad: i) : nil }
        guard !notes.isEmpty, length > 0 else { return nil }
        return Lesson(id: sliceLessonID, title: "Rebuild: \(name)", level: 3, bpm: bpm,
                      bars: max(1, Int((length / 4).rounded(.up))),
                      tip: "Play the slices in order and in their place: pad 1 opens the loop. First “Listen”; then, from memory.",
                      rows: [], padNotes: notes, length: length)
    }

    public static func lesson(_ id: Int?) -> Lesson? { id.flatMap { i in lessons.first { $0.id == i } } }

    /// Lessons of one level, in catalogue order.
    public static func lessons(level: Int) -> [Lesson] { lessons.filter { $0.level == level } }

    /// By level, from easiest to hardest. The number is what travels and is saved: it doesn't
    /// change (the first nine are those of v32).
    public static let lessons: [Lesson] = [
        // MARK: Level 1 · Start
        Lesson(id: 1, title: "Pulse: kick on every beat", level: 1, bpm: 90, bars: 1,
               tip: "One finger (index or middle), relaxed and from a low height. Land right on top of the click: if you hear two hits, you are early or late.",
               rows: [(.kick, "x...x...x...x...")]),
        Lesson(id: 2, title: "Kick and snare", level: 1, bpm: 90, bars: 1,
               tip: "Kick with the left hand and snare with the right. The snare on 2 and 4, like a clap.",
               rows: [(.kick, "x.......x......."), (.snare, "....x.......x...")]),
        Lesson(id: 3, title: "Basic rock", level: 1, bpm: 100, bars: 1,
               tip: "Eighth-note hi-hat with the right index, nonstop. Kick and snare with the other hand.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x."), (.kick, "x.......x.x....."), (.snare, "....x.......x...")]),
        Lesson(id: 4, title: "House", level: 1, bpm: 122, bars: 1,
               tip: "Kick on every beat (four on the floor), claps on 2 and 4 and the open hi-hat on the offbeat: the 'tss' between kicks.",
               rows: [(.kick, "x...x...x...x..."), (.clap, "....x.......x..."), (.hatOpen, "..x...x...x...x.")]),
        Lesson(id: 10, title: "Disco: the hi-hat that opens", level: 1, bpm: 116, bars: 1,
               tip: "The closed hi-hat on every beat cuts off the open one, like a foot on the pedal. The right hand plays both: index and middle.",
               rows: [(.kick, "x...x...x...x..."), (.snare, "....x.......x..."), (.hatClosed, "x...x...x...x..."),
                      (.hatOpen, "..x...x...x...x.")]),
        Lesson(id: 11, title: "Reggae: one drop", level: 1, bpm: 75, bars: 1,
               tip: "Nothing on the 1: kick and rim together only on the 3. The gap is the rhythm; don't fill it.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x."), (.kick, "........x......."), (.rim, "........x.......")]),

        // MARK: Level 2 · Basic
        Lesson(id: 5, title: "Sixteenth-note hi-hat", level: 2, bpm: 85, bars: 1,
               tip: "Alternate index and middle on the hi-hat. Accent the beats: the first of every four is louder.",
               rows: [(.hatClosed, "XxxxXxxxXxxxXxxx"), (.kick, "x.......x......."), (.snare, "....x.......x...")]),
        Lesson(id: 6, title: "Boom bap", level: 2, bpm: 90, bars: 1,
               tip: "The kick lands just before the 3 (on the 'a' of 2). Set SWING to 50% and hear how the hi-hat drags.",
               rows: [(.kick, "x......x..x....."), (.snare, "....x.......x..."), (.hatClosed, "x.x.x.x.x.x.x.x.")]),
        Lesson(id: 7, title: "Dembow", level: 2, bpm: 95, bars: 1,
               tip: "Kick on every beat and snare in 3-3-2 (tresillo): count 'one-and-a two-and-a'. It is the reggaeton rhythm.",
               rows: [(.kick, "x...x...x...x..."), (.snare, "...x..x....x..x."), (.hatClosed, "x.x.x.x.x.x.x.x.")]),
        Lesson(id: 12, title: "Reggaeton: dembow with a variation", level: 2, bpm: 96, bars: 2,
               tip: "The first bar is the usual dembow; in the second the snare comes early at the end. Kick with the left hand, nonstop.",
               rows: [(.kick, "x...x...x...x...|x...x...x...x..."), (.snare, "...x..x....x..x.|...x..x...x.x.x."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.")]),
        Lesson(id: 13, title: "Triplet shuffle", level: 2, bpm: 90, bars: 1,
               tip: "Each beat in three: one-(two)-three. The hi-hat plays the first and the third: it sounds like 'dum-ta, dum-ta'. It is swing at 100%.",
               rows: [(.hatClosed, "x.xx.xx.xx.x"), (.kick, "x.....x....."), (.snare, "...x.....x..")]),
        Lesson(id: 14, title: "First fill", level: 2, bpm: 100, bars: 2,
               tip: "One bar of rhythm and, in the second, the snare fills the last two beats. The crash marks the return to the 1.",
               rows: [(.crash, "x...............|................"), (.hatClosed, "..x.x.x.x.x.x.x.|x.x.x.x........."),
                      (.kick, "x.......x.x.....|x.......x......."), (.snare, "....x.......x...|....x...x.x.xxxx")]),

        // MARK: Level 3 · Medium
        Lesson(id: 8, title: "Breakbeat", level: 3, bpm: 100, bars: 2,
               tip: "Two different bars: the second changes the kick and adds loose snares. Practice each bar on its own.",
               rows: [(.kick, "x.x.......x.....x.x.......x.x..."), (.snare, "....x.......x..x....x..x.x..x..."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.")]),
        Lesson(id: 9, title: "Trap: half-time", level: 3, bpm: 140, bars: 1,
               tip: "Half-time: snare only on the 3. For the hi-hat rolls, hold the pad with REPEAT at 1/16 or 1/32.",
               rows: [(.kick, "x......x..x....."), (.snare, "........x......."), (.hatClosed, "x.x.x.x.xxxxx.x.")]),
        Lesson(id: 15, title: "Funk: ghost notes", level: 3, bpm: 95, bars: 1,
               tip: "The ghost notes (the soft ones) go between the 2 and the 4: play them light and unhurried. The groove is in the contrast with the loud ones.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x."), (.kick, "x.x.......x..x.."), (.snare, "....X..g.g..X..g")]),
        Lesson(id: 16, title: "Garage 2-step", level: 3, bpm: 132, bars: 2,
               tip: "No kick on the 3: the second kick lands just after it. Turn SWING up to 55% for the garage bounce.",
               rows: [(.kick, "x.........x.....|x......x..x....."), (.clap, "....x.......x...|....x.......x..."),
                      (.hatClosed, "..x...x.x.x...x.|..x...x...x.x.x.")]),
        Lesson(id: 17, title: "Afrobeat", level: 3, bpm: 110, bars: 2,
               tip: "The percussion plays the clave (three hits, then two). The kick doesn't land on the 3: let the clave carry you.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x."), (.kick, "x.....x...x.....|x.x.......x..x.."),
                      (.snare, "....x.......x...|....x..g....x..."), (.perc, "x.....x.....x...|....x...x.......")]),
        Lesson(id: 18, title: "Fill with toms", level: 3, bpm: 100, bars: 2,
               tip: "The fill goes down from the snare to the toms: high, then low. Right hand on the high tom, left on the low one.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x........."), (.kick, "x.......x.x.....|x..............."),
                      (.snare, "....x.......x...|....x...xx......"), (.tomHigh, "................|..........xx...."),
                      (.tomLow, "................|............xxxx")]),
        Lesson(id: 19, title: "Drum & bass: two-step", level: 3, bpm: 174, bars: 2,
               tip: "Fast but simple: kick on the 1 and just after the 3, snare on 2 and 4. Start slow: only speed up when you get it right.",
               rows: [(.kick, "x.........x.....|x.........x..x.."), (.snare, "....x.......x...|....x.......x..."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.")]),

        // MARK: Level 4 · Advanced
        Lesson(id: 20, title: "Jungle: the Amen", level: 4, bpm: 165, bars: 2,
               tip: "The most sampled break: double kick at the start and snare with ghost notes in between. Ride with the right hand; kick and snare with the left.",
               rows: [(.ride, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x."), (.kick, "x.x.......xx....|x.x.......x....."),
                      (.snare, "....X..g.g..X..g|....X..g.g....X.")]),
        Lesson(id: 21, title: "Trap: triplet hi-hat", level: 4, bpm: 140, bars: 1,
               tip: "The hi-hat changes grid: eighth notes and, on the last beat, six triplet hits. Alternate index and middle on the roll.",
               rows: [(.kick, "x......x..x....."), (.snare, "........x......."), (.hatClosed, "x..x..x..x..x..x..xxxxxx")]),
        Lesson(id: 22, title: "Trap: eighth-note triplets", level: 4, bpm: 145, bars: 1,
               tip: "Two grids in the same bar: eighth notes in the first half and eighth-note triplets (three per beat) in the second.",
               rows: [(.kick, "x.........x....."), (.snare, "........x......."), (.hatClosed, "x.x.x.x........."),
                      (.hatClosed, "......xxxxxx")]),
        Lesson(id: 23, title: "Sixteenth-note funk", level: 4, bpm: 100, bars: 1,
               tip: "Both hands busy: the right alternates index and middle on the hi-hat; the left plays kick and snare. Without ghost notes at first.",
               rows: [(.hatClosed, "XxxxXxxxXxxxXxxx"), (.kick, "x..x..x...x..x.."), (.snare, "....X..g.g..X..g")]),
        Lesson(id: 24, title: "Roll with crescendo", level: 4, bpm: 100, bars: 2,
               tip: "The roll grows: soft, normal, loud. For fast sixteenths, alternate two fingers on the snare.",
               rows: [(.crash, "x...............|................"), (.hatClosed, "..x.x.x.x.x.x.x.|x.x.x.x........."),
                      (.kick, "x.......x.......|x..............."), (.snare, "....x.......x...|....x...ggggxxXX")]),
        Lesson(id: 25, title: "Three against four", level: 4, bpm: 100, bars: 1,
               tip: "Polyrhythm: the kick splits the bar in four and the percussion in three. They only meet on the 1. Each hand, its own count.",
               rows: [(.kick, "x...x...x...x..."), (.perc, "x...x...x...")]),

        // MARK: Level 5 · Expert
        Lesson(id: 26, title: "Full Amen", level: 5, bpm: 170, bars: 4,
               tip: "The four bars of the Amen: two the same, the third without the double kick and the fourth with the crash. Learn it bar by bar.",
               rows: [(.ride, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.|x.x.x.x.x...x.x."),
                      (.kick, "x.x.......xx....|x.x.......xx....|x.x.......x.....|..xx......x....."),
                      (.snare, "....X..g.g..X..g|....X..g.g..X..g|....X..g.g....X.|.g..X..g.g....X."),
                      (.crash, "................|................|................|..........x.....")]),
        Lesson(id: 27, title: "Footwork", level: 5, bpm: 160, bars: 2,
               tip: "Triplet kicks against straight claps: 160 BPM with a half-time feel. Left hand only on the kick; right on claps and hi-hat.",
               rows: [(.kick, "x..x..x.x..x|x..x.x..x..x"), (.clap, "....x.......x...|....x.......x..."),
                      (.hatClosed, "..x...x...x...x.|..x...x...x...xx")],
               fingers: [(.kick, Finger(.left, 2)), (.clap, Finger(.right, 2)), (.hatClosed, Finger(.right, 3))]),
        Lesson(id: 28, title: "Full Afrobeat", level: 5, bpm: 115, bars: 2,
               tip: "Everything at once: a hi-hat that opens on the last sixteenth of each beat, the clave, syncopated kick and ghost notes.",
               rows: [(.hatClosed, "xxx.xxx.xxx.xxx.|xxx.xxx.xxx.xxx."), (.hatOpen, "...x...x...x...x|...x...x...x...x"),
                      (.kick, "x.....x...x.....|x.x.......x..x.."), (.snare, "....x..g....x..g|....x..g.g..x..."),
                      (.perc, "x.....x.....x...|....x...x.......")]),
        Lesson(id: 29, title: "Drum & bass: rolling", level: 5, bpm: 174, bars: 2,
               tip: "The two-step with ghost notes that roll between the loud snares. The lighter the ghost notes, the more it rolls.",
               rows: [(.kick, "x.........x.....|x.....x...x....."), (.snare, "....X..g.g..X..g|....X.g...g.X..."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.")]),
    ]
}
