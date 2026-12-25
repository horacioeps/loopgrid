import AVFoundation
import Foundation
import LoopGridRemote

/// `voice-test`: lo dicho → la orden, sin micrófono.
public enum VoiceTest {
    /// El búfer de lo último que ha sonado, y el vídeo y el audio que salen de él, vueltos a leer.
    public static func share() -> [CheckResult] {
        var out: [CheckResult] = []
        let sr = 48000.0, r = RecentAudio(sampleRate: sr, seconds: 60)
        // 75 s de un tono que sube 1 Hz por segundo, en bloques como los de la tarjeta: da la vuelta al búfer.
        var n = 0
        while n < Int(75 * sr) {
            let k = 512, x = (0..<k).map { Float(0.4 * sin(2 * .pi * 440 * Double(n + $0) / sr)) }, y = (0..<k).map { Float(n + $0) / Float(75 * sr) }
            r.write(x, y, frames: k)
            n += k
        }
        let last = r.last(60)
        let ramp = last.map { b in abs(Double(b.right[0]) * 75 * sr - Double(n - b.frames)) < 8 && abs(Double(b.right[b.frames - 1]) * 75 * sr - Double(n - 1)) < 8 } ?? false
        out.append(CheckResult("últimos 60 s: justo los últimos, en orden, tras dar la vuelta", pass: last?.frames == Int(60 * sr) && ramp, "\(last?.frames ?? 0) muestras"))
        guard var b = r.last(12) else { return out }
        // Silencio delante: se quita.
        for i in 0..<Int(4 * sr) { b.left[i] = 0; b.right[i] = 0 }
        guard let p = b.readyToShare() else { return out + [CheckResult("trozo sin silencios", pass: false, "nada")] }
        out.append(CheckResult("se quita el silencio de delante", pass: abs(Double(p.frames) / sr - 8) < 0.02, "\(Double(p.frames) / sr) s"))
        let dir = FileManager.default.temporaryDirectory
        for shape in ShareClip.Shape.allCases {
            let url = dir.appendingPathComponent("loopgrid-share-\(shape.rawValue).mp4")
            do {
                let t0 = Date()
                try ShareClip.writeVideo(p, title: "Canción de prueba", subtitle: "120 BPM", shape: shape, to: url)
                let took = Date().timeIntervalSince(t0), a = AVURLAsset(url: url)
                let v = a.tracks(withMediaType: .video).first?.naturalSize ?? .zero, back = try AudioIO.load(url: url, targetRate: sr)
                func rms(_ x: ArraySlice<Float>) -> Double { 20 * log10(max(1e-9, (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count)).squareRoot())) }
                let mid = Int(2 * sr)..<Int(6 * sr), d = rms(back.left[mid]) - rms(p.left[mid])
                out.append(CheckResult("vídeo \(shape.rawValue): dura lo mismo y suena igual", pass: abs(a.duration.seconds - 8) < 0.1 && v.width == 1080 && abs(d) < 0.3,
                                       String(format: "%.2f s, %.0fx%.0f, %+.2f dB, hecho en %.1f s", a.duration.seconds, v.width, v.height, d, took)))
            } catch { out.append(CheckResult("vídeo \(shape.rawValue)", pass: false, "\(error)")) }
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
            // Charla de alrededor: nada.
            ("esto es para mi hermana", nil), ("me gusta mucho esta canción", nil), ("qué bonito", nil), ("", nil), ("quedamos a las cinco", nil), ("mañana llamo a dos personas", nil),
        ]
        return cases.map { text, want in
            let got = VoiceCommands.parse(text, state: s)
            return CheckResult("voz: «\(text)»", pass: got?.commands == want, got.map { "\($0.said)" } ?? "nada")
        }
    }
}
