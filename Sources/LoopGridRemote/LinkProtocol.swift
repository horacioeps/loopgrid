import CryptoKit
import Foundation

/// What the Mac and the iPad say to each other when the iPad is in **Standalone** (over the cable or
/// wifi): who the Launch Control drives (`LaunchControlHub`) and TOGETHER mode, both with the
/// same song (`SessionMirror`). An earlier version doesn't understand these messages and ignores them.
public enum LinkSide: String, Codable, Sendable, CaseIterable {
    case mac, pad
    public var other: LinkSide { self == .mac ? .pad : .mac }
}

/// Who the Launch Control drives. `auto`: the iPad if it's on the cable with a song open.
public enum LCTarget: String, Codable, Sendable, CaseIterable { case auto, mac, pad }
/// Which deck: the one shown on screen, A or B.
public enum LCDeck: String, Codable, Sendable, CaseIterable {
    case visible, a, b
    public var title: String { self == .visible ? "The one on screen" : self == .a ? "Deck A" : "Deck B" }
}

public enum LCMessage: Codable, Sendable, Equatable {
    case status(LCStatus)
    /// From the side where it's plugged in to the one being driven: a MIDI message from the device.
    case input([UInt8])
    /// The other way: LEDs and screen, several messages together.
    case output([[UInt8]])
    /// “It now drives you” / “no longer”.
    case attach(LCDeck)
    case detach
    /// Choose from the side where it isn't plugged in.
    case choose(target: LCTarget?, deck: LCDeck?)
}

public struct LCStatus: Codable, Sendable, Equatable {
    public var side: LinkSide
    public var name: String
    /// The Launch Control is plugged in here.
    public var device: Bool
    /// There is an open song playing here (not the iPad in Remote: it drives the Mac's).
    public var ready: Bool
    public var title: String
    public var playing: Bool
    public var hasB: Bool
    public var target: LCTarget
    public var deck: LCDeck
    /// Who it drives now (only if plugged in here).
    public var controls: LinkSide?

    public init(side: LinkSide, name: String, device: Bool, ready: Bool, title: String, playing: Bool, hasB: Bool,
                target: LCTarget, deck: LCDeck, controls: LinkSide?) {
        self.side = side
        self.name = name
        self.device = device
        self.ready = ready
        self.title = title
        self.playing = playing
        self.hasB = hasB
        self.target = target
        self.deck = deck
        self.controls = controls
    }
}

/// TOGETHER: the same song open on the Mac and the iPad, and what is played on one happens on the other.
public enum MirrorMessage: Codable, Sendable, Equatable {
    case start(MirrorStart)
    /// “Send me yours” (reply with `start`).
    case ask
    /// Open; `missing`: clips whose sample isn't on that side.
    case accepted(missing: [String])
    case refused(String)
    case stop(String)
    /// Which one is playing.
    case sounds(LinkSide)
    /// What has changed (`SessionMirror.flat`), and every second, from the one playing, everything.
    case set([String: Double])
    case full([String: Double])
    case slot(track: Int, scene: Int, clip: MirrorClip?)
    case sort(track: Int)
    /// What lasts a moment: pads, scratch, stutter.
    case command(RemoteCommand)
    case clockAsk(Double)
    case clock(MirrorClock)
}

public struct MirrorStart: Codable, Sendable, Equatable {
    public var title: String
    /// The session file (JSON) as it is now, with the sender's paths.
    public var json: String
    public var sounds: LinkSide
    public init(title: String, json: String, sounds: LinkSide) {
        self.title = title
        self.json = json
        self.sounds = sounds
    }
}

public struct MirrorClip: Codable, Sendable, Equatable {
    public var path: String
    /// `SampleKind.rawValue`.
    public var kind: String?
    public var autoPitch: Bool
    public init(path: String, kind: String?, autoPitch: Bool) {
        self.path = path
        self.kind = kind
        self.autoPitch = autoPitch
    }
}

/// Where the music is in the one playing, at the time of replying.
public struct MirrorClock: Codable, Sendable, Equatable {
    /// The time sent by the asker (their clock): used to measure the round trip.
    public var asked: Double
    public var beat: Double
    public var bpm: Double
    public var playing: Bool
    /// On which beat what plays on each track came in (to be at the same point of the loop).
    public var starts: [Double?]
    public init(asked: Double, beat: Double, bpm: Double, playing: Bool, starts: [Double?]) {
        self.asked = asked
        self.beat = beat
        self.bpm = bpm
        self.playing = playing
        self.starts = starts
    }
}

/// The same sample on both devices: on the iPad it's called «nombre [huella de la ruta del Mac].wav».
public enum SampleIdentity {
    public static func digest(ofMacPath path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The hash in the file name, if it's an iPad copy; if not, that of its path.
    public static func id(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        if let r = name.range(of: #"\[[0-9a-f]{24}\]"#, options: .regularExpression) { return String(name[r].dropFirst().dropLast()) }
        return digest(ofMacPath: path)
    }
}
