import LoopGridCore
import LoopGridRemote

/// What the help bubble (3 s with the mouse over it) says for controls identified by their
/// name: the panel rows and the options for share, sequences, generate and Mac + iPad.
enum ControlHelp {
    static func text(_ id: String) -> String {
        if let t = fixed[id] { return t }
        // The numbered ones («share.sec.0», «seq.step.3»): by their family.
        if let dot = id.lastIndex(of: "."), let t = fixed[String(id[...dot])] { return t }
        return ""
    }

    static let fixed: [String: String] = [
        // Menu of a clip
        "slot.load": "Choose an audio file and put it in this cell. You can also drag it from the Finder.",
        "slot.scratch": "Opens this clip on the SCRATCH page, to move it like a record.",
        "slot.distinct": "This clip is a near duplicate of another one in the column: replaces it with a different one of the same instrument, from the song or your library.",
        "slot.morph": "Moves gradually from what's playing in this column to this clip. If they are not very alike, it goes through another clip in between.",
        "slot.morphBars": "How many bars the fade between clips lasts. Each click moves to the next value.",
        "slot.seq": "Opens this column's sequences: several clips that launch by themselves, one after another.",
        "slot.degree-": "Moves the clip down one scale degree, so it stays in tune with the rest.",
        "slot.degree+": "Moves the clip up one scale degree, so it stays in tune with the rest.",
        "slot.degree0": "Returns the clip to its normal pitch.",
        "slot.scale": "The scale the clips move up and down along. Each click moves to the next one.",
        "slot.kind": "Loop: repeats and follows the tempo. One-shot: plays once, as is. Automatic: LoopGrid decides.",
        "slot.autoPitch": "When on, LoopGrid changes the clip's pitch to match the session's key.",
        "slot.finder": "Shows this clip's audio file in the Finder.",
        "slot.copy": "Copies what LoopGrid has measured in the clip (tempo, key, notes…) as JSON text.",
        "slot.arm": "Gets the clip ready to be cut into slices and played on the pads. Then, SLICE.",
        "slot.mark": "Adds or removes this clip from SELECT, the group that launches and stops together.",
        "slot.clear": "Removes the clip from the cell. The audio file is not deleted.",
        "slot.rename": "Changes this column's name.",
        "slot.sort": "Sorts this column from less to more intensity: soft clips with few notes at the top; loud, full ones at the bottom.",
        "slot.clone": "Makes three clones of this drum or bass clip: copies played again by the computer, from nearly the same to quite different. It takes 10 to 30 seconds and what is playing goes on.",
        "slot.variant": "Switches between the song's real sound and its clones, one after another. If it is playing, it comes in at the same point.",
        "tablet.on": "Turns the Wi-Fi controller on or off. When off, nobody can connect.",
        "tablet.copy": "Copies the address to open on the tablet.",
        "tablet.code": "Changes the code. Connected tablets are dropped and must enter the new one.",
        // Manual and settings
        "manual.back": "Goes back to the page you were on.",
        "manual.file": "Shows the manual's Markdown file in the Finder.",
        "slot.listen": "Plays only in the headphones, in time, without touching what the speakers play. Again: stop.",
        "out.main": "Where the main sound comes out. By default, the output set on the Mac. The key moves to the next one.",
        "out.phones": "Where what you send to the headphones comes out. By default, the same as the main sound. The key moves to the next one.",
        "out.vol-": "Turns the headphones down; the speakers don't change.",
        "out.vol+": "Turns the headphones up; the speakers don't change.",
        "out.align": "Bluetooth arrives late: with this on, the speakers wait for it and everything lines up. For playing the pads, better off.",
        "out.trim-": "The speakers wait 5 ms less. Press it if you hear the speakers after the headphones.",
        "out.trim+": "The speakers wait 5 ms more. Press it if you hear the speakers before the headphones.",
        "out.track.": "Sends this column to the headphones and out of the speakers. Again: back.",
        "out.none": "Stops the single clip and returns all columns to the speakers.",
        "set.help": "Turns these bubbles on or off (also with ⇧º).",
        "set.delay-": "The bubble comes out sooner: fewer seconds with the mouse still.",
        "set.delay+": "The bubble takes longer: more seconds with the mouse still, up to 30.",
        "set.text-": "Smaller text in the whole window (⌘−).",
        "set.text+": "Larger text in the whole window (⌘+).",
        "set.hints": "Shows or hides the key drawn on each control (also with º).",
        "set.sort": "When on, each column always goes from less to more intensity: soft at the top, loud and full at the bottom.",
        // Sharing
        "share.sec.": "How much is shared: the last seconds that have played.",
        "share.square": "The video comes out square, for posts.",
        "share.vertical": "The video comes out vertical, for stories and reels.",
        "share.title": "Writes the song's name inside the video.",
        "share.video": "Makes a video of what has just played and opens the Mac's share menu.",
        "share.audio": "Saves only the audio of what has just played and opens the Mac's share menu.",
        "share.folder": "Opens the folder where shared recordings are saved.",
        "share.link.video": "Uploads the video to your server and copies a link to send. It lasts 30 days.",
        "share.link.audio": "Uploads the audio to your server and copies a link to send. It lasts 30 days.",
        "share.link.copy": "Copies the last link again.",
        "share.link.open": "Opens the last link in the browser, to see what others will see.",
        "share.link.remove": "Deletes the last link's content from the server: it stops working for everyone.",
        // Sequences
        "seq.back": "Removes the last scene you added to the sequence.",
        "seq.play": "Launches the column's clips in that order and starts over at the end.",
        "seq.save": "Saves the sequence above the column, to play it with one click. If it is already saved, removes it.",
        "seq.bars": "How long each clip plays before moving to the next. Each click changes the value.",
        "seq.fav.": "Sequence you saved. Click: play it, or leave it if it is already playing.",
        "seq.sug.": "Sequence suggested by LoopGrid: the steps between clips that fit best. Click: play it or leave it.",
        // Generating
        "gen.min-": "Lowers the minimum score: more combinations come out, even if they fit less well.",
        "gen.min+": "Raises the minimum score: only the best-fitting ones come out.",
        "gen.routes": "Finds the best routes between landscapes: an energy build, an arc and a breakdown.",
        "gen.bars": "How many bars each step of the route lasts. Each click changes the value.",
        "gen.stop": "Stops the route. What's playing keeps playing.",
        "gen.route.": "Plays this route: goes from one landscape to the next, fading between them.",
        // Arrange
        "arr.play": "Plays the arrangement from the chosen block, or from the beginning, and stops at the end. While it plays: stops following it, and what's playing keeps playing.",
        "arr.now": "Adds a block with the clips that are playing now.",
        "arr.four": "Adds the best suggestion four times in a row, each one from the previous one.",
        "arr.more": "Looks for other ways to go on, without repeating these.",
        "arr.undo": "Undoes the last change to the arrangement.",
        "arr.audio": "Writes the whole arrangement to a WAV in Music › LoopGrid › Compartidos, without playing it.",
        "arr.prev": "Chooses the previous block.",
        "arr.next": "Chooses the next block. After the last one, none: what you add goes at the end.",
        "arr.bars": "How many bars the chosen block lasts. Each click changes the value.",
        "arr.left": "Swaps the chosen block with the previous one.",
        "arr.right": "Swaps the chosen block with the next one.",
        "arr.copy": "Puts a copy of the chosen block after it.",
        "arr.delete": "Removes the chosen block. Undo brings it back.",
        // Sample
        "mic.rec": "Records. With the music playing, it waits for the next bar and stops by itself; with “Free”, press again to stop.",
        "mic.bars.": "How long the recording is. Free: until you stop it.",
        "mic.track": "Which column the recording goes to. Each click changes it.",
        "mic.launch": "Whether the recording starts playing as soon as it is ready.",
        "mic.song": "Separates the last recording into instruments and makes a session with its loops. It takes two or three minutes and stays on this Mac.",
        // Mac + iPad
        "link.auto": "LoopGrid decides what the Launch Control controls: the iPad if it is connected by cable with a song open and the Mac isn't playing; otherwise, this Mac.",
        "link.mac": "The Launch Control always controls this Mac.",
        "link.pad": "The Launch Control always controls the iPad.",
        "link.visible": "The Launch Control controls whichever deck you have in view.",
        "link.a": "The Launch Control always controls deck A.",
        "link.b": "The Launch Control always controls deck B.",
        "link.theirs": "Starts playing together with the iPad, using the song open on the iPad.",
        "link.mine": "Starts playing together with the iPad, using the song open on this Mac.",
        "link.soundPad": "The sound comes out of the iPad.",
        "link.soundMac": "The sound comes out of this Mac.",
        "link.stop": "Each device goes its own way again.",
    ]

    static func session(_ a: KeyboardMap.Action) -> String {
        switch a {
        case .sessionNew: return "Starts an empty session. If there are unsaved changes, asks first."
        case .sessionOpen: return "Opens a session from any folder."
        case .sessionSave: return "Saves the session: clips, volumes, effects, tempo and key."
        case .sessionSaveAs: return "Saves a copy under another name. The previous one stays as it was."
        case .sessionSort: return "Sorts all columns once from less to more intensity: soft at the top, loud and full at the bottom."
        case .sessionAutoSort: return "Always keeps the columns from less to more intensity: soft at the top, loud at the bottom and empty cells last. Saved with the session."
        case .sessionFolder: return "Opens the folder with your sessions in the Finder."
        case .sessionExport: return "Creates an Ableton Live project with all the clips in the grid."
        case .ui("export.sounding"): return "Creates an Ableton Live project with only the clips playing now."
        default: return ""
        }
    }

    static func effect(_ k: EffectKind) -> String {
        switch k {
        case .none: return "Removes the effect from this slot."
        case .filter: return "Filter: removes the highs; the higher the knob, the duller it sounds."
        case .delay: return "Delay: echoes in time that go from side to side."
        case .reverb: return "Reverb: sounds like inside a room; the higher the knob, the farther away."
        case .distortion: return "Distortion: dirties the sound and gives it more power."
        case .chorus: return "Chorus: widens the sound, as if several people were playing it at once."
        case .highpass: return "HP filter: removes the lows; useful to make room for the bass or prepare a build."
        case .phaser: return "Phaser: a soft sweep that comes and goes."
        case .flanger: return "Flanger: a metallic sweep, like a plane flying by."
        case .tremolo: return "Tremolo: the volume goes up and down in time."
        case .autopan: return "Autopan: the sound goes from left to right in time."
        case .gate: return "Gate: cuts the sound into short pieces, in time."
        case .bitcrusher: return "Bitcrusher: broken digital sound, like an old game console."
        case .compressor: return "Compressor: evens out quiet and loud; sounds fuller."
        case .ringmod: return "Ring mod: metallic sound, like a bell or a robot."
        case .width: return "Width: opens the sound out to the sides."
        }
    }

    static func quantum(_ q: Double) -> String {
        switch q {
        case 0: return "Whatever you launch comes in right away, without waiting."
        case 1: return "Whatever you launch comes in on the next beat of the bar."
        case 2: return "Whatever you launch comes in on the next half bar."
        case 4: return "Whatever you launch comes in at the start of the next bar."
        default: return "Whatever you launch waits for the next group of \(Int(q / 4)) bars."
        }
    }

    static func page(_ p: AppModel.Page) -> String {
        switch p {
        case .clips: return "CLIPS: the grid. Each column is a track and each cell, a loop; each track plays one at a time."
        case .pads: return "PADS: play the drums with the mouse or the keyboard, record patterns and learn with lessons."
        case .scratch: return "SCRATCH: drag a clip that's playing as if it were a record."
        case .scapes: return "LANDSCAPES: combinations of clips ready to play with one click: the ones each song brings, the ones you have already played and new ones."
        case .library: return "LIBRARY: your processed songs: where each clip comes from, which songs sound alike and which clips of two songs go together."
        case .news: return "WHAT'S NEW: what each version brings, with boxes to tick off what you have already tried."
        case .manual: return "MANUAL: the program's book, with everything explained slowly. The help bubbles lead to their section."
        case .wiring: return "CONNECTIONS: a map of what's connected to this Mac, how it's connected, with which version and how long it takes."
        }
    }
}
