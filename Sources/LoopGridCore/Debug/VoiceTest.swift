import AVFoundation
import Foundation
import LoopGridRemote

/// `voice-test`: what was said → the command, without a microphone.
public enum VoiceTest {
    /// The buffer of what last played, and the video and audio that come out of it, read back.
    public static func share() -> [CheckResult] {
        var out: [CheckResult] = []
        let sr = 48000.0, r = RecentAudio(sampleRate: sr, seconds: 60)
        // 75 s of a tone rising 1 Hz per second, in blocks like the card's: wraps the buffer.
        var n = 0
        while n < Int(75 * sr) {
            let k = 512, x = (0..<k).map { Float(0.4 * sin(2 * .pi * 440 * Double(n + $0) / sr)) }, y = (0..<k).map { Float(n + $0) / Float(75 * sr) }
            r.write(x, y, frames: k)
            n += k
        }
        let last = r.last(60)
        let ramp = last.map { b in abs(Double(b.right[0]) * 75 * sr - Double(n - b.frames)) < 8 && abs(Double(b.right[b.frames - 1]) * 75 * sr - Double(n - 1)) < 8 } ?? false
        out.append(CheckResult("last 60 s: exactly the last ones, in order, after wrapping around", pass: last?.frames == Int(60 * sr) && ramp, "\(last?.frames ?? 0) samples"))
        guard var b = r.last(12) else { return out }
        // Silence in front: removed.
        for i in 0..<Int(4 * sr) { b.left[i] = 0; b.right[i] = 0 }
        guard let p = b.readyToShare() else { return out + [CheckResult("clip without silences", pass: false, "nothing")] }
        out.append(CheckResult("the silence at the start is removed", pass: abs(Double(p.frames) / sr - 8) < 0.02, "\(Double(p.frames) / sr) s"))
        let dir = FileManager.default.temporaryDirectory
        for shape in ShareClip.Shape.allCases {
            let url = dir.appendingPathComponent("loopgrid-share-\(shape.rawValue).mp4")
            do {
                let t0 = Date()
                try ShareClip.writeVideo(p, title: "Test song", subtitle: "120 BPM", shape: shape, to: url)
                let took = Date().timeIntervalSince(t0), a = AVURLAsset(url: url)
                let v = a.tracks(withMediaType: .video).first?.naturalSize ?? .zero, back = try AudioIO.load(url: url, targetRate: sr)
                func rms(_ x: ArraySlice<Float>) -> Double { 20 * log10(max(1e-9, (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot())) }
                let mid = Int(2 * sr)..<Int(6 * sr), d = rms(back.left[mid]) - rms(p.left[mid])
                out.append(CheckResult("video \(shape.rawValue): same length and same sound", pass: abs(a.duration.seconds - 8) < 0.1 && v.width == 1080 && abs(d) < 0.3,
                                       String(format: "%.2f s, %.0fx%.0f, %+.2f dB, made in %.1f s", a.duration.seconds, v.width, v.height, d, took)))
            } catch { out.append(CheckResult("video \(shape.rawValue)", pass: false, "\(error)")) }
        }
        return out
    }

    public static func run() -> [CheckResult] {
        let names = ["Batería", "Bajo", "Guitarra", "Teclas", "Resto / pads", "Voz", "Voz frases", "Instrumental"]
        let s = RemoteState(title: "", dirty: false, bpm: 108, keyTonic: 11, keyMinor: true, quantum: 4, masterDb: -3, playing: true,
                            tracks: names.enumerated().map { .init(name: $0.element, volumeDb: 0, mute: $0.offset == 5, solo: $0.offset == 2, playingSlot: 0, queuedSlot: nil) },
                            slots: (0..<8).map { _ in (0..<8).map { .init(name: "x", detail: "", status: $0 < 6 ? "ready" : "empty") } }, sessions: [])
        let cases: [(String, [RemoteCommand]?)] = [
            ("Más rápido", [.setBpm(113)]), ("un poco más lento", [.setBpm(106)]), ("mucho más rápido.", [.setBpm(118)]), ("más despacio", [.setBpm(103)]),
            ("ponlo a 120", [.setBpm(120)]), ("tempo 95", [.setBpm(95)]),
            ("sube la batería", [.setVolume(track: 0, db: 3)]), ("Baja mucho el bajo", [.setVolume(track: 1, db: -6)]), ("sube el bajo", [.setVolume(track: 1, db: 3)]),
            ("sube un poco el piano", [.setVolume(track: 3, db: 1.5)]), ("baja el volumen de la guitarra", [.setVolume(track: 2, db: -3)]), ("más batería", [.setVolume(track: 0, db: 3)]),
            ("quita la voz", [.setMute(track: 5, on: true)]), ("vuelve la voz", [.setMute(track: 5, on: false)]), ("quita la voz frases", [.setMute(track: 6, on: true)]),
            ("solo la guitarra", [.setSolo(track: 2, on: true)]), ("todas", [.setSolo(track: 2, on: false), .setMute(track: 5, on: false)]),
            ("pon el bajo 3", [.launch(track: 1, scene: 2)]), ("pon la batería tres", [.launch(track: 0, scene: 2)]), ("pon el bajo 8", nil),
            ("pista 4 clip 2", [.launch(track: 3, scene: 1)]), ("para la guitarra", [.stopTrack(track: 2)]),
            ("escena dos", [.launchScene(scene: 1)]), ("lanza la escena 4", [.launchScene(scene: 3)]), ("estribillo", [.param(target: "section/estribillo", value: 1)]),
            ("secuencia 1 1 3 4 en la batería", [.param(target: "seq/0/toggle/1-1-3-4", value: 0)]), ("secuencia 1134 en la batería", [.param(target: "seq/0/toggle/1-1-3-4", value: 0)]),
            ("secuencia uno tres cinco en el bajo", [.param(target: "seq/1/toggle/1-3-5", value: 0)]), ("quita la secuencia de la batería", [.param(target: "seq/0/stop", value: 0)]),
            ("en la menor", [.setKey(tonic: 9, minor: true)]), ("en do sostenido menor", [.setKey(tonic: 1, minor: true)]), ("sube el tono", [.setKey(tonic: 0, minor: true)]),
            ("baja dos semitonos", [.setKey(tonic: 9, minor: true)]),
            ("enciende auto", [.param(target: "auto/on", value: 1)]), ("apaga auto", [.param(target: "auto/on", value: 0)]), ("más intensidad", [.param(target: "auto/nudge", value: 1)]),
            ("cinco estrellas", [.param(target: "auto/rate", value: 5)]), ("cambia ya", [.param(target: "auto/change", value: 1)]),
            ("para todo", [.stopAll]), ("para", [.stopAll]), ("play", [.play]), ("sube el volumen", [.setMaster(db: 0)]),
            // The same in English.
            ("Faster", [.setBpm(113)]), ("a bit slower", [.setBpm(106)]), ("much faster.", [.setBpm(118)]), ("at 110", [.setBpm(110)]),
            ("turn up the drums", [.setVolume(track: 0, db: 3)]), ("turn the bass way down", [.setVolume(track: 1, db: -6)]), ("turn the bass up", [.setVolume(track: 1, db: 3)]),
            ("mute the vocals", [.setMute(track: 5, on: true)]), ("bring back the vocals", [.setMute(track: 5, on: false)]), ("only the guitar", [.setSolo(track: 2, on: true)]),
            ("all tracks", [.setSolo(track: 2, on: false), .setMute(track: 5, on: false)]), ("mute the vocal phrases", [.setMute(track: 6, on: true)]),
            ("play bass 3", [.launch(track: 1, scene: 2)]), ("play drums three", [.launch(track: 0, scene: 2)]), ("scene two", [.launchScene(scene: 1)]),
            ("stop the guitar", [.stopTrack(track: 2)]), ("chorus", [.param(target: "section/estribillo", value: 1)]),
            ("sequence 1 1 3 4 on the drums", [.param(target: "seq/0/toggle/1-1-3-4", value: 0)]),
            ("raise the key", [.setKey(tonic: 0, minor: true)]), ("in A minor", [.setKey(tonic: 9, minor: true)]), ("in C major", [.setKey(tonic: 0, minor: false)]),
            ("in F sharp minor", [.setKey(tonic: 6, minor: true)]),
            ("turn on auto", [.param(target: "auto/on", value: 1)]), ("turn off auto", [.param(target: "auto/on", value: 0)]), ("more intensity", [.param(target: "auto/nudge", value: 1)]),
            ("change now", [.param(target: "auto/change", value: 1)]), ("drop", [.param(target: "auto/drop", value: 1)]), ("break", [.param(target: "auto/break", value: 1)]),
            ("five stars", [.param(target: "auto/rate", value: 5)]), ("stop everything", [.stopAll]), ("stop", [.stopAll]), ("turn up the volume", [.setMaster(db: 0)]),
            ("I love this song so much", nil), ("this is for my sister", nil), ("see you at five", nil), ("what a day", nil), ("I will call two people tomorrow", nil),
            // Surrounding chatter: nothing.
            ("esto es para mi hermana", nil), ("me gusta mucho esta canción", nil), ("qué bonito", nil), ("", nil), ("quedamos a las cinco", nil), ("mañana llamo a dos personas", nil),
        ]
        return cases.map { text, want in
            let got = VoiceCommands.parse(text, state: s)
            return CheckResult("voice: “\(text)”", pass: got?.commands == want, got.map { "\($0.said)" } ?? "nothing")
        }
    }
}
