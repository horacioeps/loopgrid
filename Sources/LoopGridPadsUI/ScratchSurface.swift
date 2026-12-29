import Foundation
import LoopGridRemote
import SwiftUI

/// What belongs to the SCRATCH screen and not to the session: the finger, the zoom, the CUT button and
/// where to draw the playhead. Turns the finger into commands (`ScratchCommand`) with the time of each
/// touch: the engine (on the Mac or on the iPad itself) replays them with that rhythm.
public final class ScratchPad: ObservableObject {
    public var send: (RemoteCommand) -> Void = { _ in }
    /// How long the engine delays the finger to absorb network jitter. If a point arrives
    /// later, the engine stretches it by itself.
    public var delay = 0.012
    /// The playhead read from the engine, if it's on this device (Mac, iPad in Standalone). If not, that of
    /// the meters (15 per second), which is advanced at tempo between one and the next.
    public var localHead: (() -> Double)?
    /// Beats that fit in the width of the surface.
    @Published public var span = 2.0
    @Published public private(set) var touching = false
    @Published public private(set) var cut = false

    private var refHead = 0.0
    private var refTime = 0.0
    private var rate = 0.0
    private var ignoreUntil = 0.0
    private var grabHead = 0.0
    private var d = 0.0
    private var y = 1.0
    private var lastSent = 0.0
    private var lastT = 0.0
    private var lastX = 0.0
    /// Touch in progress: fraction of the clip per screen point (negative: the record goes with the finger).
    private var perPoint = 0.0

    public init() {}

    static func now() -> Double { Date().timeIntervalSince1970 }

    /// The Y-axis cut: closed at the very bottom (10 %), open from 22 % up.
    public static func faderCurve(_ y: Double) -> Double { min(1, max(0, (y - 0.10) / 0.12)) }

    private var fader: Double { cut ? 0 : Self.faderCurve(y) }

    /// Playhead sent by the meters. `rate`: fraction of the clip per second if playing (0 if not).
    public func report(head: Double?, rate: Double) {
        let t = Self.now()
        self.rate = rate
        guard let head, !touching, t >= ignoreUntil else { return }
        refHead = head
        refTime = t
    }

    /// Where to draw the playhead (fraction of the clip, without wrapping while there's a finger).
    public func head(loop: Bool) -> Double {
        if touching { return grabHead + d }
        var h: Double
        if let localHead, Self.now() >= ignoreUntil { h = localHead() } else { h = refHead + (Self.now() - refTime) * rate }
        if loop { h -= h.rounded(.down) } else { h = min(1, max(0, h)) }
        return h
    }

    /// Finger on the surface: `x` in points, `y` 0 (bottom) ... 1 (top), `time` that of the touch.
    /// `perPoint`: fraction of the clip that one screen point moves.
    public func touch(x: Double, y: Double, time: Double, perPoint: Double, loop: Bool) {
        self.y = y
        if !touching {
            touching = true
            grabHead = head(loop: loop)
            self.perPoint = perPoint
            d = 0
            lastX = x
            lastT = time
            lastSent = time
            send(.scratch(.grab(t: time, fader: fader, delay: delay)))
            return
        }
        d -= (x - lastX) * self.perPoint
        lastX = x
        lastT = time
        // Up to 120 points per second: what's missing between two, the engine joins with a straight line.
        if time - lastSent >= 1.0 / 125 {
            lastSent = time
            send(.scratch(.move(t: time, d: d, fader: fader)))
        }
    }

    public func lift(time: Double) {
        guard touching else { return }
        send(.scratch(.move(t: max(time, lastT), d: d, fader: fader)))
        send(.scratch(.release(t: max(time, lastT))))
        send(.scratch(.fader(cut ? 0 : 1)))
        touching = false
        y = 1
        // On release you hear what's underneath, which kept tempo: the playhead keeps the count from before
        // the touch while the meters still say where the record was.
        ignoreUntil = Self.now() + 0.25
    }

    /// CUT button (hold): closes the volume instantly, with or without a finger on the record.
    public func setCut(_ on: Bool) {
        guard on != cut else { return }
        cut = on
        if touching {
            let t = Self.now()
            lastSent = t
            send(.scratch(.move(t: max(t, lastT), d: d, fader: fader)))
        } else {
            send(.scratch(.fader(on ? 0 : 1)))
        }
    }

    /// The zooms on offer: beats that fit in the width.
    public static let zooms: [(Double, String)] = [(1.0, "1 bt"), (2.0, "2 bt"), (4.0, "1 bar"), (8.0, "2 bar")]

    /// With the keyboard (Mac): the record moved at fixed speed while the key is held.
    /// `speed`: times normal speed (1 forward, −1 back, 0 stopped); `seconds`: how long the clip lasts.
    private var keyTimer: Timer?
    private var keyX = 0.0

    public func keyGrab(speed: Double, seconds: Double, loop: Bool) {
        keyTimer?.invalidate()
        if touching { lift(time: Self.now()) }
        // 1000 points per second = normal speed: each point moves 1/(1000·duration) of the clip.
        let perPoint = 1 / (1000 * max(0.05, seconds))
        keyX = 0
        touch(x: 0, y: 1, time: Self.now(), perPoint: perPoint, loop: loop)
        var last = Self.now()
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Self.now()
            // Leftwards, forward: x goes down when the record advances.
            self.keyX -= speed * 1000 * (now - last)
            last = now
            self.touch(x: self.keyX, y: 1, time: now, perPoint: perPoint, loop: loop)
        }
        RunLoop.main.add(t, forMode: .common)
        keyTimer = t
    }

    public func keyRelease() {
        keyTimer?.invalidate()
        keyTimer = nil
        lift(time: Self.now())
    }

    /// Off screen: nothing is left grabbed or cut.
    public func reset() {
        keyTimer?.invalidate()
        keyTimer = nil
        if touching { lift(time: Self.now()) }
        if cut { setCut(false) }
    }
}

/// The SCRATCH surface: the clip's waveform passes under the finger like a record (the
/// playhead is fixed in the centre). Dragging moves it: to the left, forwards; to the
/// right, backwards; the finger's speed is the playback speed. At the very bottom, the volume is
/// cut (crossfader); CUT, with the other hand, cuts too. On release, it returns to tempo.
/// The same view on the Mac (mouse or trackpad), the iPad and the iPhone.
public struct ScratchSurface: View {
    @ObservedObject var pad: ScratchPad
    let info: RemoteScratch?
    let trackNames: [String]
    /// Tracks with something playing (to choose their clip).
    let playingTracks: Set<Int>
    let bpm: Double
    let compact: Bool
    let pick: (Int) -> Void
    let close: () -> Void
    @State private var finger: CGPoint?

    public init(pad: ScratchPad, info: RemoteScratch?, trackNames: [String], playingTracks: Set<Int>, bpm: Double,
                compact: Bool = false, pick: @escaping (Int) -> Void, close: @escaping () -> Void) {
        self.pad = pad
        self.info = info
        self.trackNames = trackNames
        self.playingTracks = playingTracks
        self.bpm = bpm
        self.compact = compact
        self.pick = pick
        self.close = close
    }

    private var font: CGFloat { compact ? 12 : 15 }
    private var control: CGFloat { compact ? 32 : 44 }

    public var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            topBar
            if let info {
                let wave = info.waveBytes
                Overview(pad: pad, wave: wave, info: info, spanFrac: spanFrac(info))
                    .frame(height: compact ? 26 : 40)
                    .contentShape(Rectangle())
                    .lgHelp("The whole clip in miniature. The amber frame is the part you see below; the line, where it is playing.")
                HStack(spacing: compact ? 6 : 12) {
                    surface(info, wave: wave)
                    cutButton
                }
            } else {
                Spacer()
                Text("Choose a track that is playing, or go back and tap a clip in the grid.")
                    .font(.lg(size: font + 2)).foregroundColor(PadsColor.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(compact ? 10 : 20)
        .foregroundColor(PadsColor.text)
        .background(Color.lgShade(0.07).ignoresSafeArea())
        .onDisappear { pad.reset() }
    }

    private var topBar: some View {
        HStack(spacing: compact ? 6 : 12) {
            Button(action: close) {
                Label("Back", systemImage: "chevron.left").font(.lg(size: font + 1, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: control).background(PadsColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .lgKey("scratch.back")
            .lgHelp("Goes back to the clip grid.")
            Text(info.map { "\(trackNames.indices.contains($0.track) ? trackNames[$0.track] : "") · \($0.name)" } ?? "SCRATCH")
                .font(.lg(size: font + 1, weight: .semibold)).lgFit()
                .frame(maxWidth: compact ? 150 : 260, alignment: .leading)
                .lgHelp("The track and the clip you have on the record.")
            // The clip playing on each track.
            HStack(spacing: 3) {
                ForEach(0..<min(8, trackNames.count), id: \.self) { t in
                    let on = playingTracks.contains(t)
                    let sel = info?.track == t
                    Button { pick(t) } label: {
                        Text("\(t + 1)").font(.lg(size: font, weight: sel ? .bold : .regular).monospacedDigit())
                            .frame(width: compact ? 26 : 36, height: control - 6)
                            .background(sel ? Color(hue: LoopGridPalette.hue(t), saturation: 0.5, brightness: 0.85)
                                        : Color.lgHue(LoopGridPalette.hue(t), saturation: 0.35, brightness: on ? 0.42 : 0.18))
                            .foregroundColor(sel ? .black : (on ? PadsColor.text : PadsColor.secondary))
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .disabled(!on)
                    .lgKey("scratch.track.\(t)")
                    .lgHelp("Picks up the clip playing on track \(t + 1), if there is one.")
                }
            }
            Spacer(minLength: 0)
            // Zoom: how many beats fit in the width (fewer = finer).
            HStack(spacing: 2) {
                ForEach(Array(ScratchPad.zooms.enumerated()), id: \.offset) { i, z in
                    Button { pad.span = z.0 } label: {
                        Text(z.1).font(.lg(size: font, weight: pad.span == z.0 ? .semibold : .regular))
                            .frame(width: compact ? 36 : 48, height: control - 8)
                            .background(pad.span == z.0 ? Color.lgShade(0.3) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .lgKey("scratch.zoom.\(i)")
                    .lgHelp("How much of the clip you see: \(z.0 == 1 ? "1 beat" : z.0 == 2 ? "2 beats" : z.0 == 4 ? "1 bar" : "2 bars"). With less, the movement is finer.")
                }
            }
            .padding(2).background(PadsColor.panel).clipShape(RoundedRectangle(cornerRadius: 7))
        }
    }

    /// Fraction of the clip that fits in the width.
    private func spanFrac(_ info: RemoteScratch) -> Double {
        let secPerBeat = info.beats > 0 ? info.seconds / info.beats : 60 / max(1, bpm)
        return min(1, pad.span * secPerBeat / max(0.01, info.seconds))
    }

    private func surface(_ info: RemoteScratch, wave: [UInt8]) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let frac = spanFrac(info)
            let loop = info.beats > 0
            let hue = LoopGridPalette.hue(info.track)
            ZStack {
                TimelineView(.animation) { _ in
                    Canvas { ctx, sz in
                        drawSurface(ctx, sz, wave: wave, head: pad.head(loop: loop), frac: frac, info: info, hue: hue)
                    }
                }
                if let p = finger {
                    Circle().stroke(PadsColor.amber, lineWidth: 2).frame(width: 54, height: 54).position(p)
                }
                VStack {
                    // With the Mac keyboard: the record with three keys (hold them).
                    HStack(spacing: 4) {
                        LGKeyHint("scratch.hold", suffix: " stop the record")
                        LGKeyHint("scratch.rev", suffix: " back")
                        LGKeyHint("scratch.fwd", suffix: " forward")
                        Spacer()
                    }
                    .padding(8)
                    Spacer()
                    HStack {
                        Text("CUT").font(.lg(size: font - 2, weight: .bold)).foregroundColor(PadsColor.rec.opacity(0.8))
                        Spacer()
                        Text(pad.touching ? "" : "Drag the waveform like a record: left, forward; right, back. When you let go, it returns to tempo.")
                            .font(.lg(size: font - 2)).foregroundColor(PadsColor.secondary).lgFit(min: 0.6)
                    }
                    .padding(.horizontal, 10).padding(.bottom, 4)
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    finger = g.location
                    let y = 1 - Double(g.location.y / max(1, size.height))
                    pad.touch(x: Double(g.location.x), y: min(1, max(0, y)), time: g.time.timeIntervalSince1970,
                              perPoint: frac / Double(max(1, size.width)), loop: loop)
                }
                .onEnded { g in
                    finger = nil
                    pad.lift(time: g.time.timeIntervalSince1970)
                })
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .lgHelpAt { p in
                p.y > size.height * 0.78
                    ? LGHelpText("Cut zone: if you drag down here, the volume drops to silence, like with a DJ's fader.")
                    : LGHelpText("The record: the shape of the sound, with the line fixed on what is playing. Drag left to go forward and right to go back.")
            }
        }
    }

    private func drawSurface(_ ctx: GraphicsContext, _ sz: CGSize, wave: [UInt8], head: Double, frac: Double,
                             info: RemoteScratch, hue: Double) {
        let w = sz.width, h = sz.height
        ctx.fill(Path(CGRect(origin: .zero, size: sz)), with: .color(PadsColor.panel))
        // Cut zone (bottom) and the ramp up to open.
        let cutH = h * 0.10, rampH = h * 0.12
        ctx.fill(Path(CGRect(x: 0, y: h - cutH, width: w, height: cutH)), with: .color(PadsColor.rec.opacity(0.16)))
        ctx.fill(Path(CGRect(x: 0, y: h - cutH - rampH, width: w, height: rampH)), with: .color(PadsColor.rec.opacity(0.06)))
        guard !wave.isEmpty else { return }
        let n = wave.count
        let loop = info.beats > 0
        // Beat grid.
        if loop {
            let beats = info.beats
            let first = ((head - frac / 2) * beats).rounded(.up), last = ((head + frac / 2) * beats).rounded(.down)
            if last - first < 64 {
                var b = first
                while b <= last {
                    let x = (b / beats - head) / frac * w + w / 2
                    let bar = Int(b.truncatingRemainder(dividingBy: 4)) == 0
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: h)) },
                               with: .color(Color.lgVeil(bar ? 0.16 : 0.06)), lineWidth: bar ? 1.5 : 1)
                    b += 1
                }
            }
        }
        // Waveform: every 2 points, the peak of what falls underneath.
        let step: CGFloat = 2
        let midY = (h - cutH) / 2
        let maxH = (h - cutH) * 0.92
        var path = Path()
        var x: CGFloat = 0
        while x < w {
            let f0 = head + (Double(x) - Double(w) / 2) / Double(w) * frac
            let f1 = f0 + Double(step) / Double(w) * frac
            var i0 = Int((f0 * Double(n)).rounded(.down)), i1 = max(i0 + 1, Int((f1 * Double(n)).rounded(.down)))
            var peak: UInt8 = 0
            if loop || (i0 >= 0 && i0 < n) {
                if !loop { i0 = max(0, i0); i1 = min(n, i1) }
                var i = i0
                while i < i1 {
                    var k = i % n
                    if k < 0 { k += n }
                    peak = max(peak, wave[k])
                    i += 1
                }
            }
            let bh = max(1, maxH * CGFloat(peak) / 255)
            path.addRect(CGRect(x: x, y: midY - bh / 2, width: step - 0.5, height: bh))
            x += step
        }
        let played = Color.lg(light: Color(hue: hue, saturation: 0.6, brightness: 0.55), dark: Color(hue: hue, saturation: 0.45, brightness: 0.95))
        ctx.fill(path, with: .color(played.opacity(0.85)))
        // Playhead fixed in the centre.
        ctx.fill(Path(CGRect(x: w / 2 - 1.5, y: 0, width: 3, height: h)), with: .color(Color.lgInk))
    }

    private var cutButton: some View {
        Text("CUT")
            .font(.lg(size: font, weight: .heavy))
            .rotationEffect(.degrees(-90))
            .fixedSize()
            .frame(width: compact ? 54 : 84)
            .frame(maxHeight: .infinity)
            .background(pad.cut ? PadsColor.rec : PadsColor.panel)
            .foregroundColor(pad.cut ? .black : PadsColor.text)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in pad.setCut(true) }
                .onEnded { _ in pad.setCut(false) })
            .lgKey("scratch.cut", .bottom)
            .lgHelp("CUT: while you hold it down, the clip goes silent.")
    }
}

/// The whole clip in small: the window shown below and the playhead.
struct Overview: View {
    @ObservedObject var pad: ScratchPad
    let wave: [UInt8]
    let info: RemoteScratch
    let spanFrac: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            Canvas { ctx, sz in
                let w = sz.width, h = sz.height
                ctx.fill(Path(CGRect(origin: .zero, size: sz)), with: .color(PadsColor.panel))
                guard !wave.isEmpty else { return }
                let n = wave.count
                let per = max(1, n / max(1, Int(w / 2)))
                var path = Path()
                var x: CGFloat = 0
                var i = 0
                while i < n {
                    var p: UInt8 = 0
                    for k in i..<min(n, i + per) { p = max(p, wave[k]) }
                    let bh = max(1, h * 0.9 * CGFloat(p) / 255)
                    path.addRect(CGRect(x: x, y: (h - bh) / 2, width: 1.5, height: bh))
                    x += w * CGFloat(per) / CGFloat(n)
                    i += per
                }
                ctx.fill(path, with: .color(Color(hue: LoopGridPalette.hue(info.track), saturation: 0.35, brightness: 0.7)))
                let head = pad.head(loop: info.beats > 0)
                let hx = CGFloat(head) * w, ww = max(2, CGFloat(spanFrac) * w)
                ctx.stroke(Path(CGRect(x: hx - ww / 2, y: 1, width: ww, height: h - 2)), with: .color(PadsColor.amber), lineWidth: 1.5)
                ctx.fill(Path(CGRect(x: hx - 1, y: 0, width: 2, height: h)), with: .color(Color.lgInk))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
