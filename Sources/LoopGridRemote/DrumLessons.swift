import Foundation

// Lecciones de la página PADS: el modelo (`Lesson`) y el catálogo por niveles.
extension DrumCatalog {
    /// Niveles de las lecciones, de lo más fácil a lo más difícil.
    public static let levels = ["Inicio", "Básico", "Medio", "Avanzado", "Experto"]

    public struct Lesson: Identifiable, Sendable {
        public let id: Int
        public let title: String
        /// 1...5 (`DrumCatalog.levels`).
        public let level: Int
        /// Tempo del estilo (el de la lección; el otro objetivo posible es el de la sesión).
        public let bpm: Double
        public let bars: Int
        /// Consejo de técnica (qué dedos, qué escuchar).
        public let tip: String
        /// Una fila por papel (puede repetirse con otra rejilla). Un carácter por paso: «x» golpe,
        /// «X» acentuado, «g» nota fantasma (suave), «.» nada; «|» y los espacios no cuentan.
        /// Los pasos por compás dan la rejilla: 16 semicorcheas, 24 tresillos de semicorchea,
        /// 12 tresillos de corchea, 8 corcheas, 32 fusas.
        public let rows: [(Role, String)]
        /// Dedos puestos a mano para algún papel; el resto se reparte solo (`fingering`).
        public let fingers: [(Role, Finger)]
        /// Lecciones hechas de trozos de un clip: cada nota en su pad, en tiempos.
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

        /// Largo de la lección en tiempos (lo que dura una vuelta).
        public var beats: Double { lengthOverride ?? Double(bars * 4) }

        public struct Note: Sendable, Equatable {
            /// En tiempos desde el principio de la vuelta.
            public let beat: Double
            public let role: Role?
            /// Pad fijo (lecciones de trozos); si no, el del papel en el banco.
            public let fixedPad: Int?
            public let accent: Bool
            public let ghost: Bool

            /// Semicorchea más cercana (para la rejilla de pasos).
            public var step: Int { Int((beat * 4).rounded()) }
            public func pad(names: [String]) -> Int { fixedPad ?? DrumCatalog.pad(for: role ?? .perc, names: names) }
            /// Fuerza con la que suena en la demostración.
            public var velocity: Double { accent ? 1 : (ghost ? 0.45 : 0.75) }
        }

        static func clean(_ pattern: String) -> [Character] { pattern.filter { $0 != " " && $0 != "|" } }

        /// Pasos por tiempo de una fila (4 = semicorcheas, 6 = tresillos de semicorchea…).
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
                    // Redondeo a 1e-9: 1/3 de tiempo sumado tres veces da 1, no 0,99999…
                    let beat = (Double(i) / per * 1e9).rounded() / 1e9
                    return Note(beat: beat, role: role, fixedPad: nil, accent: c == "X", ghost: c == "g")
                }
            }
            .sorted { ($0.beat, $0.role?.rawValue ?? "") < ($1.beat, $1.role?.rawValue ?? "") }
        }

        /// Rejillas que usa la lección, en tiempos (0,25 = semicorchea; 1/6 = tresillo de semicorchea).
        public var divisions: [Double] {
            if !padNotes.isEmpty { return [0.25] }
            var out: [Double] = []
            for (_, p) in rows {
                let d = 1 / stepsPerBeat(p)
                if !out.contains(where: { abs($0 - d) < 1e-9 }) { out.append(d) }
            }
            return out.sorted()
        }

        /// Por semicorchea, los pads que tocan (máscara de 16 bits) con el banco de `names`.
        /// Los tresillos van a la semicorchea más cercana (la lluvia los enseña en su sitio).
        public func stepMasks(names: [String]) -> [Int] {
            var m = [Int](repeating: 0, count: max(1, Int((beats * 4).rounded())))
            for n in notes {
                m[n.step % m.count] |= 1 << n.pad(names: names)
            }
            return m
        }

        /// Lo que está mal en la lección con el banco `names` (vacío: está bien).
        public func problems(names: [String]) -> [String] {
            var out: [String] = []
            if title.isEmpty || tip.isEmpty { out.append("sin título o sin consejo") }
            if !(1...DrumCatalog.levels.count).contains(level) { out.append("nivel \(level)") }
            if !(50...200).contains(bpm) { out.append("tempo \(bpm)") }
            for (role, p) in rows {
                let c = Self.clean(p)
                let perBar = c.count / max(1, bars)
                if c.count % max(1, bars) != 0 || ![8, 12, 16, 24, 32].contains(perBar) {
                    out.append("\(role.rawValue): \(c.count) pasos en \(bars) compases")
                }
                if let bad = c.first(where: { !"xXg.".contains($0) }) { out.append("\(role.rawValue): carácter «\(bad)»") }
            }
            let ns = notes
            if ns.isEmpty { out.append("sin notas") }
            var seen = Set<String>()
            for n in ns {
                let pad = n.pad(names: names)
                if !(0..<DrumCatalog.padCount).contains(pad) || pad >= names.count || names[pad].isEmpty {
                    out.append("nota en el pad \(pad + 1), vacío")
                }
                if n.beat < 0 || n.beat >= beats - 1e-9 { out.append("nota fuera del compás: \(n.beat)") }
                let key = "\(pad)@\(Int((n.beat * 1000).rounded()))"
                if !seen.insert(key).inserted { out.append("dos notas iguales: pad \(pad + 1) en \(n.beat)") }
            }
            return out
        }
    }

    /// La lección de reconstruir un clip troceado: cada trozo en su pad y en su sitio.
    public static let sliceLessonID = 100

    /// `starts`: tiempo donde empieza el trozo de cada pad dentro del clip (negativo = pad vacío).
    public static func sliceLesson(starts: [Double], length: Double, name: String, bpm: Double) -> Lesson? {
        let notes = starts.enumerated().compactMap { i, b in b >= 0 && b < length ? (beat: b, pad: i) : nil }
        guard !notes.isEmpty, length > 0 else { return nil }
        return Lesson(id: sliceLessonID, title: "Reconstruir: \(name)", level: 3, bpm: bpm,
                      bars: max(1, Int((length / 4).rounded(.up))),
                      tip: "Toca los trozos en su orden y en su sitio: el pad 1 abre el loop. Primero «Escuchar»; luego, de memoria.",
                      rows: [], padNotes: notes, length: length)
    }

    public static func lesson(_ id: Int?) -> Lesson? { id.flatMap { i in lessons.first { $0.id == i } } }

    /// Lecciones de un nivel, en el orden del catálogo.
    public static func lessons(level: Int) -> [Lesson] { lessons.filter { $0.level == level } }

    /// Por niveles, de lo más fácil a lo más difícil. El número es el que viaja y se guarda: no se
    /// cambia (las nueve primeras son las de la v32).
    public static let lessons: [Lesson] = [
        // MARK: Nivel 1 · Inicio
        Lesson(id: 1, title: "Pulso: bombo a negras", level: 1, bpm: 90, bars: 1,
               tip: "Un dedo (índice o medio), relajado y desde poca altura. Cae justo encima del clic: si oyes dos golpes, vas pronto o tarde.",
               rows: [(.kick, "x...x...x...x...")]),
        Lesson(id: 2, title: "Bombo y caja", level: 1, bpm: 90, bars: 1,
               tip: "Bombo con la mano izquierda y caja con la derecha. La caja en el 2 y el 4, como una palmada.",
               rows: [(.kick, "x.......x......."), (.snare, "....x.......x...")]),
        Lesson(id: 3, title: "Rock básico", level: 1, bpm: 100, bars: 1,
               tip: "Charles a corcheas con el índice derecho, sin parar. Bombo y caja con la otra mano.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x."), (.kick, "x.......x.x....."), (.snare, "....x.......x...")]),
        Lesson(id: 4, title: "House", level: 1, bpm: 122, bars: 1,
               tip: "Bombo en cada negra (four on the floor), palmas en el 2 y el 4 y el charles abierto a contratiempo: el 'chas' entre bombos.",
               rows: [(.kick, "x...x...x...x..."), (.clap, "....x.......x..."), (.hatOpen, "..x...x...x...x.")]),
        Lesson(id: 10, title: "Disco: charles que se abre", level: 1, bpm: 116, bars: 1,
               tip: "El charles cerrado en cada negra corta al abierto, como el pie en el pedal. La derecha hace los dos: índice y medio.",
               rows: [(.kick, "x...x...x...x..."), (.snare, "....x.......x..."), (.hatClosed, "x...x...x...x..."),
                      (.hatOpen, "..x...x...x...x.")]),
        Lesson(id: 11, title: "Reggae: one drop", level: 1, bpm: 75, bars: 1,
               tip: "Nada en el 1: bombo y aro juntos solo en el 3. El hueco es el ritmo; no lo rellenes.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x."), (.kick, "........x......."), (.rim, "........x.......")]),

        // MARK: Nivel 2 · Básico
        Lesson(id: 5, title: "Charles a semicorcheas", level: 2, bpm: 85, bars: 1,
               tip: "Alterna índice y medio en el charles. Acentúa las negras: más fuerte el primero de cada cuatro.",
               rows: [(.hatClosed, "XxxxXxxxXxxxXxxx"), (.kick, "x.......x......."), (.snare, "....x.......x...")]),
        Lesson(id: 6, title: "Boom bap", level: 2, bpm: 90, bars: 1,
               tip: "El bombo cae justo antes del 3 (en la 'a' del 2). Pon SWING al 50 % y escucha cómo el charles arrastra.",
               rows: [(.kick, "x......x..x....."), (.snare, "....x.......x..."), (.hatClosed, "x.x.x.x.x.x.x.x.")]),
        Lesson(id: 7, title: "Dembow", level: 2, bpm: 95, bars: 1,
               tip: "Bombo a negras y caja en 3-3-2 (tresillo): cuenta 'uno-y-a dos-y-a'. Es el ritmo del reggaetón.",
               rows: [(.kick, "x...x...x...x..."), (.snare, "...x..x....x..x."), (.hatClosed, "x.x.x.x.x.x.x.x.")]),
        Lesson(id: 12, title: "Reggaetón: dembow con variación", level: 2, bpm: 96, bars: 2,
               tip: "El primer compás es el dembow de siempre; en el segundo la caja se adelanta al final. Bombo con la izquierda sin parar.",
               rows: [(.kick, "x...x...x...x...|x...x...x...x..."), (.snare, "...x..x....x..x.|...x..x...x.x.x."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.")]),
        Lesson(id: 13, title: "Shuffle a tresillos", level: 2, bpm: 90, bars: 1,
               tip: "Cada tiempo en tres: uno-(dos)-tres. El charles toca el primero y el tercero: suena 'dum-ta, dum-ta'. Es el swing al 100 %.",
               rows: [(.hatClosed, "x.xx.xx.xx.x"), (.kick, "x.....x....."), (.snare, "...x.....x..")]),
        Lesson(id: 14, title: "Primer relleno", level: 2, bpm: 100, bars: 2,
               tip: "Un compás de ritmo y, en el segundo, la caja rellena los dos últimos tiempos. El crash marca la vuelta al 1.",
               rows: [(.crash, "x...............|................"), (.hatClosed, "..x.x.x.x.x.x.x.|x.x.x.x........."),
                      (.kick, "x.......x.x.....|x.......x......."), (.snare, "....x.......x...|....x...x.x.xxxx")]),

        // MARK: Nivel 3 · Medio
        Lesson(id: 8, title: "Breakbeat", level: 3, bpm: 100, bars: 2,
               tip: "Dos compases distintos: el segundo cambia el bombo y añade cajas sueltas. Practica cada compás por separado.",
               rows: [(.kick, "x.x.......x.....x.x.......x.x..."), (.snare, "....x.......x..x....x..x.x..x..."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.x.")]),
        Lesson(id: 9, title: "Trap: medio tiempo", level: 3, bpm: 140, bars: 1,
               tip: "Medio tiempo: caja solo en el 3. Para los redobles del charles, mantén el pad con REPEAT a 1/16 o 1/32.",
               rows: [(.kick, "x......x..x....."), (.snare, "........x......."), (.hatClosed, "x.x.x.x.xxxxx.x.")]),
        Lesson(id: 15, title: "Funk: notas fantasma", level: 3, bpm: 95, bars: 1,
               tip: "Las fantasmas (las suaves) van entre el 2 y el 4: tócalas ligeras y sin prisa. El groove está en la diferencia con las fuertes.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x."), (.kick, "x.x.......x..x.."), (.snare, "....X..g.g..X..g")]),
        Lesson(id: 16, title: "Garage 2-step", level: 3, bpm: 132, bars: 2,
               tip: "Sin bombo en el 3: el segundo bombo cae justo después. Sube el SWING al 55 % para el balanceo del garage.",
               rows: [(.kick, "x.........x.....|x......x..x....."), (.clap, "....x.......x...|....x.......x..."),
                      (.hatClosed, "..x...x.x.x...x.|..x...x...x.x.x.")]),
        Lesson(id: 17, title: "Afrobeat", level: 3, bpm: 110, bars: 2,
               tip: "La percusión hace la clave (tres golpes y luego dos). El bombo no cae en el 3: déjate llevar por la clave.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x."), (.kick, "x.....x...x.....|x.x.......x..x.."),
                      (.snare, "....x.......x...|....x..g....x..."), (.perc, "x.....x.....x...|....x...x.......")]),
        Lesson(id: 18, title: "Relleno con toms", level: 3, bpm: 100, bars: 2,
               tip: "El relleno baja de la caja a los toms: agudo y luego grave. Derecha al tom agudo, izquierda al grave.",
               rows: [(.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x........."), (.kick, "x.......x.x.....|x..............."),
                      (.snare, "....x.......x...|....x...xx......"), (.tomHigh, "................|..........xx...."),
                      (.tomLow, "................|............xxxx")]),
        Lesson(id: 19, title: "Drum & bass: two-step", level: 3, bpm: 174, bars: 2,
               tip: "Rápido pero sencillo: bombo en el 1 y justo después del 3, caja en el 2 y el 4. Empieza lento: sube solo cuando aciertes.",
               rows: [(.kick, "x.........x.....|x.........x..x.."), (.snare, "....x.......x...|....x.......x..."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.")]),

        // MARK: Nivel 4 · Avanzado
        Lesson(id: 20, title: "Jungle: el Amen", level: 4, bpm: 165, bars: 2,
               tip: "El break más sampleado: bombo doble al principio y caja con fantasmas en medio. Ride con la derecha; bombo y caja con la izquierda.",
               rows: [(.ride, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x."), (.kick, "x.x.......xx....|x.x.......x....."),
                      (.snare, "....X..g.g..X..g|....X..g.g....X.")]),
        Lesson(id: 21, title: "Trap: charles en tresillos", level: 4, bpm: 140, bars: 1,
               tip: "El charles cambia de rejilla: corcheas y, en el último tiempo, seis golpes de tresillo. Alterna índice y medio en el redoble.",
               rows: [(.kick, "x......x..x....."), (.snare, "........x......."), (.hatClosed, "x..x..x..x..x..x..xxxxxx")]),
        Lesson(id: 22, title: "Trap: tresillos de corchea", level: 4, bpm: 145, bars: 1,
               tip: "Dos rejillas en el mismo compás: corcheas en la primera mitad y tresillos de corchea (tres por tiempo) en la segunda.",
               rows: [(.kick, "x.........x....."), (.snare, "........x......."), (.hatClosed, "x.x.x.x........."),
                      (.hatClosed, "......xxxxxx")]),
        Lesson(id: 23, title: "Funk a semicorcheas", level: 4, bpm: 100, bars: 1,
               tip: "Las dos manos ocupadas: la derecha alterna índice y medio en el charles; la izquierda lleva bombo y caja. Primero sin fantasmas.",
               rows: [(.hatClosed, "XxxxXxxxXxxxXxxx"), (.kick, "x..x..x...x..x.."), (.snare, "....X..g.g..X..g")]),
        Lesson(id: 24, title: "Redoble con crescendo", level: 4, bpm: 100, bars: 2,
               tip: "El redoble crece: suave, normal, fuerte. A semicorcheas rápidas, alterna dos dedos en la caja.",
               rows: [(.crash, "x...............|................"), (.hatClosed, "..x.x.x.x.x.x.x.|x.x.x.x........."),
                      (.kick, "x.......x.......|x..............."), (.snare, "....x.......x...|....x...ggggxxXX")]),
        Lesson(id: 25, title: "Tres contra cuatro", level: 4, bpm: 100, bars: 1,
               tip: "Polirritmo: el bombo divide el compás en cuatro y la percusión en tres. Solo coinciden en el 1. Cada mano, su cuenta.",
               rows: [(.kick, "x...x...x...x..."), (.perc, "x...x...x...")]),

        // MARK: Nivel 5 · Experto
        Lesson(id: 26, title: "Amen completo", level: 5, bpm: 170, bars: 4,
               tip: "Los cuatro compases del Amen: dos iguales, el tercero sin el bombo doble y el cuarto con el crash. Apréndelo compás a compás.",
               rows: [(.ride, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.|x.x.x.x.x...x.x."),
                      (.kick, "x.x.......xx....|x.x.......xx....|x.x.......x.....|..xx......x....."),
                      (.snare, "....X..g.g..X..g|....X..g.g..X..g|....X..g.g....X.|.g..X..g.g....X."),
                      (.crash, "................|................|................|..........x.....")]),
        Lesson(id: 27, title: "Footwork", level: 5, bpm: 160, bars: 2,
               tip: "Bombo en tresillos contra palmas rectas: 160 BPM con sensación de medio tiempo. Izquierda solo al bombo; derecha a palmas y charles.",
               rows: [(.kick, "x..x..x.x..x|x..x.x..x..x"), (.clap, "....x.......x...|....x.......x..."),
                      (.hatClosed, "..x...x...x...x.|..x...x...x...xx")],
               fingers: [(.kick, Finger(.left, 2)), (.clap, Finger(.right, 2)), (.hatClosed, Finger(.right, 3))]),
        Lesson(id: 28, title: "Afrobeat completo", level: 5, bpm: 115, bars: 2,
               tip: "Todo a la vez: charles que se abre en la última semicorchea de cada tiempo, la clave, bombo sincopado y fantasmas.",
               rows: [(.hatClosed, "xxx.xxx.xxx.xxx.|xxx.xxx.xxx.xxx."), (.hatOpen, "...x...x...x...x|...x...x...x...x"),
                      (.kick, "x.....x...x.....|x.x.......x..x.."), (.snare, "....x..g....x..g|....x..g.g..x..."),
                      (.perc, "x.....x.....x...|....x...x.......")]),
        Lesson(id: 29, title: "Drum & bass: rolling", level: 5, bpm: 174, bars: 2,
               tip: "El two-step con fantasmas que ruedan entre las cajas fuertes. Cuanto más ligeras las fantasmas, más rueda.",
               rows: [(.kick, "x.........x.....|x.....x...x....."), (.snare, "....X..g.g..X..g|....X.g...g.X..."),
                      (.hatClosed, "x.x.x.x.x.x.x.x.|x.x.x.x.x.x.x.x.")]),
    ]
}
