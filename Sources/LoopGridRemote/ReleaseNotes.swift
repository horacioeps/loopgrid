import Foundation

/// What each version brings, broadly, for the apps' ⓘ button (for now, the iPad).
/// On raising the version in `ipad/project.yml`, add its entry at the top.
public enum ReleaseNotes {
    public struct Entry: Identifiable, Sendable {
        /// iPad app version ("0.5").
        public let id: String
        /// Version of LoopGrid on the Mac it came out with (same core).
        public let mac: String
        /// «dd-mm-aaaa hh:mm», Spain time. For the Mac one, `scripts/build-app.sh` sets it on build.
        public let date: String
        public let items: [String]

        public init(id: String, mac: String, date: String, items: [String]) {
            self.id = id
            self.mac = mac
            self.date = date
            self.items = items
        }
    }

    /// What is specific to the Mac (core changes are in the iPad notes, with their Mac version).
    public static let mac: [Entry] = [
        Entry(id: "v63", mac: "v63", date: "29-12-2026 20:40", items: [
            "Similar clips at double or half time also say how much is left to stretch, next to the tempo.",
        ]),
        Entry(id: "v62", mac: "v62", date: "29-12-2026 20:34", items: [
            "Arrange (LANDSCAPES, ⇧A): build a whole song landscape by landscape. Put the first one, LoopGrid proposes the next and ⇥ accepts it. It plays from beginning to end and is saved as audio.",
            "LIBRARY (⌘8) › Songs: the sheet of each song, with when it was processed and from which second of the original each clip comes.",
            "LIBRARY › Map: which songs sound alike and, for each clip, the ones most like it in other songs. It brings itself up to date.",
            "LIBRARY › Combine: clips of two songs that go together, with a score and the reason. Listen to them there, or open the best eight as a grid.",
            "Sample (⌃P): records the microphone while the music plays and puts it in a cell, cut to the bar.",
        ]),
        Entry(id: "v61", mac: "v61", date: "28-12-2026 15:18", items: [
            "Deck B is saved: ⌘S saves the session of the deck you are looking at. Quitting, or loading another song into B, warns you if it has unsaved changes. Decks C and D are still not saved.",
            "If the same song is on A and B, B is saved as another version, so neither overwrites the other.",
            "The iPad (0.9.10) can ask this Mac for clones, and send columns and clips to the Mac's headphones.",
        ]),
        Entry(id: "v60", mac: "v60", date: "28-12-2026 00:36", items: [
            "LoopGrid is now in English: the window, the help bubbles, the manual and the controller page for old tablets. Your sessions stay as they were.",
            "Clone this clip: in the menu of any drum or bass clip (⇧I in the menu). In 10 to 30 seconds it gets its three clones, and the real one keeps playing.",
            "Voice commands and the library search understand English and Spanish. The microphone listens in the Mac's language.",
            "The session remembers which two effects each track has on the iPad's 2D surface.",
        ]),
        Entry(id: "v59", mac: "v59", date: "27-12-2026 00:56", items: [
            "Sends the iPad the filters, the parts, the sequences and where each clip is. The iPad shows them from 0.9.8 on.",
        ]),
        Entry(id: "v58", mac: "v58", date: "27-12-2026 00:05", items: [
            "The Launch Control no longer stutters: when you move a volume or an effect, only that knob is redrawn, not the whole window.",
            "With music playing, the window uses much less processor.",
        ]),
        Entry(id: "v57", mac: "v57", date: "26-12-2026 11:25", items: [
            "The LANDSCAPES thumbnails are now the grid in miniature: each clip in its column and its row, green the ones that play and dimmed the rest. The big one shows the names.",
        ]),
        Entry(id: "v56", mac: "v56", date: "26-12-2026 11:01", items: [
            "Songs with fewer than 4 landscapes of your own also get the ready-made ones: they are added after yours, and yours stay.",
        ]),
        Entry(id: "v55", mac: "v55", date: "26-12-2026 10:57", items: [
            "Ready-made LANDSCAPES: when you open a song for the first time it brings 6 to 12, with names: Intro, Verse, Chorus (and their soft versions), Calm, Groove, Melodic and With vocals.",
            "The steps between them come too, with their score: you can go from one to another with Morphing or JOURNEY without having played anything before.",
            "Songs that already had landscapes of yours stay as they were.",
            "LOOP in PADS (⇧G): hold a pad and its whole sound repeats, from start to end, until you let go. With the slices of a clip it is already on.",
        ]),
        Entry(id: "v54", mac: "v54", date: "26-12-2026 10:16", items: [
            "Row of Filters above the grid. The bars filter (⌃0) is joined by Intensity (⌃'): soft, medium or loud; and Part (⌃¡): verse, chorus… They combine, it says how many clips are left and ⌃⌫ removes them all.",
            "Headphones (⌃Ñ): choose one output for the speakers and another for the headphones. By default, both are the Mac's.",
            "A whole column to the headphones: the headphones button next to M, S and FX. It stops coming out of the speakers.",
            "Listen to a clip before launching it: move the mouse over it and press its headphones. It stays on the beat and does not touch what is playing. If they are Bluetooth, the speakers wait so that everything arrives at once.",
        ]),
        Entry(id: "v53", mac: "v53", date: "26-12-2026 09:52", items: [
            "Progress bar in each clip: it fills up while it plays, with a small line per bar. Next to the tempo it says which beat it is on, how many are left and which pass it is: “5/16 · 12 left · pass 2”.",
            "Whatever is waiting for its bar says how long is left (“in 3”), and whatever is about to be replaced does too (“out in 3”).",
            "Filter by bars (⌃0), above the grid: choose 1, 2 or 4 and the other clips are dimmed. Scenes, parts and AUTO use only the ones left.",
        ]),
        Entry(id: "v52", mac: "v52", date: "26-12-2026 09:27", items: [
            "Clips properly sorted: in each column, the softest at the top and the loudest and fullest at the bottom. Before, only the hits counted, and badly. Now how loud it sounds counts too.",
            "MANUAL (⌘7): the program's book, with an index and a search box. Each help bubble has a link to its section at the bottom; esc takes you back to where you were.",
            "Settings (the gear, ⌥< or ⌘,): how many seconds help takes to appear (from 1 to 30), the text size, the painted keys and the order of the clips.",
            "Help on labels and meters too, not only on buttons.",
            "Real or clone, clearer: the clip's label says REAL or CLONE, and its menu (↓ and its key) shows all four, which one is playing, what each file is called and how similar it is.",
            "Opening a sorted song no longer marks it as “edited”.",
        ]),
        Entry(id: "v51", mac: "v51", date: "26-12-2026 08:57", items: [
            "Truly different loops: open “demo-song (v6)”. Each column no longer shows eight near duplicates. When the song has no more to give, the same loop is played in another way and the name says so: Slow, Cymbals only, No lows…",
            "CONNECTIONS (⌘6): a map of what is connected to this Mac: iPad, iPhone, tablet, Launch Control, Claude, speakers and server. For each one, the version, whether it goes by cable, wifi or Bluetooth, the protocol and how long it takes.",
            "Shorter names on the clips: without the song's name in front, since it is already shown at the top.",
        ]),
        Entry(id: "v50", mac: "v50", date: "26-12-2026 08:12", items: [
            "The list of changes and WHAT'S NEW also give the time of each version.",
        ]),
        Entry(id: "v49", mac: "v49", date: "26-12-2026 08:04", items: [
            "Real or imitated in the same clip: open “demo-song (v4)” and press the REAL label on a drum or bass clip. It goes to NEAR, SIMIL. and FREE without losing the bar. Above the grid (⇧0), all at once.",
            "Deck C in the background: ⇧' and choose a song. It plays underneath with only its drums. “▶ rhythm” launches the next loop and “Comes in by itself” brings it in when drums are missing.",
            "Net between songs: set C or D to “In the net” and instead of the crossfader you get a triangle. Drag the point: on a letter one plays, on a line two and inside all three. It also moves by itself.",
            "Tablet as a controller: the tablet button, top right (⇧<), gives an address and a code for the iPad 2 or any other. It launches clips, plays keys with the scale lit up and pads, and mixes.",
            "With several decks, the peaks of a song playing alone are no longer rounded off twice.",
        ]),
        Entry(id: "v48", mac: "v48", date: "26-12-2026 00:44", items: [
            "A | B on every page: with two songs loaded, the one you light up at the top (⇧← A, ⇧→ B) is the one you control in CLIPS, PADS, SCRATCH, LANDSCAPES, SELECT and “What next?”. Each with its own landscapes. The other keeps playing.",
            "Automatic crossfader: with two songs, press ⇧⏎ and it moves by itself on the beat. Five ways: Sway, Turns, Random, Cuts and Listen (it looks at what is playing in each one and decides). Every 1, 2, 4, 8 or 16 bars.",
            "Help on everything, not only on buttons: landscapes, lines and numbers of the Net, pattern cells, columns, meters…",
            "Cleaner playback: a loop at its own tempo and without transposing no longer goes through the stretcher, and the highs are not dulled when adjusting.",
            "New songs with a much better separator (BS-RoFormer SW): compare “demo-song (v2)” with (v1).",
            "“Help: on / off” button at the top right (⇧º) to turn the bubbles on or off.",
        ]),
        Entry(id: "v47", mac: "v47", date: "25-12-2026 23:59", items: [
            "Help on every button: leave the mouse over it for 3 seconds and a bubble says what it is for. It goes away when you move the mouse off, when you click or with any key.",
        ]),
        Entry(id: "v46", mac: "v46", date: "25-12-2026 12:25", items: [
            "Share with a link: in ⌥P, E (video) or R (audio) uploads the piece to your server and copies the link. It lasts 30 days and ⌫ takes it down.",
            "Version in view: at the top right, the version number and the build date and time.",
            "Fixed: after stopping everything and quickly launching a landscape, the clip that had been playing before was missing.",
        ]),
        Entry(id: "v45", mac: "v45", date: "25-12-2026 12:01", items: [
            "Pitch of each clip by degrees: in a clip's menu (↓ and its key), + and − move it up or down within the scale, and you see how much of it stays in it. The scale (Dorian, Phrygian, flamenco…) is in the Key panel.",
            "Sequences per column: above each track, its favorites and the suggested ones. One click plays it; “+” (⌃1 to ⌃8) to type one, like 1-1-3-4, and save it.",
            "Generate landscapes: in LANDSCAPES, “Generate” (A) combines your clips by type, with a minimum score, and looks for the best routes between them to play them blended.",
            "Blend two clips of a column: a clip's menu, V. If they are not very similar, it goes through another one that acts as a bridge. The knob appears above the column.",
            "Share a piece: ⌥P gets the last 15, 30 or 60 seconds as video or audio, without having recorded.",
            "Voice commands: ⇧P and speak: “más rápido” (faster), “quita la voz” (remove the vocals), “pon el bajo 3” (play bass 3), “estribillo” (chorus). Everything is recognized on the Mac.",
            "Song parts: intro, verse, chorus… above the grid; press one and its clips come in.",
            "Claude controls LoopGrid: with the app open, from Claude Code in this project.",
            "Only what is playing to Ableton: ⌥⏎, above the grid.",
            "Slower AUTO: ⌃. stretches the phrases to 16 or 32 bars.",
            "AUTO try: ⌃9 looks for new transitions between the clips with the most stars.",
            "WHAT'S NEW: this list, to tick off what you try (⌘5; X ticks, F shows only what is left).",
        ]),
        Entry(id: "v44", mac: "v44", date: "25-12-2026 11:04", items: [
            "Tidy top bar: all the buttons the same height and each key in its own row, below its control, without covering it.",
            "“Shortcuts” button (º): shows or hides at once the painted keys in the whole window. Also in the View menu.",
        ]),
        Entry(id: "v43", mac: "v43", date: "18-12-2026 22:48", items: [
            "The Launch Control plugged into the Mac controls the iPad in Standalone, over the USB cable or wifi. “Mac + iPad” panel (⇧Ñ): automatic, this Mac or the iPad; and the deck on screen, A or B.",
            "On the device: Shift + Mute/Select switches between the Mac and the iPad; Shift + Track ‹ ›, deck A or B. When switching, the faders wait until they pass through each track's volume: nothing jumps.",
            "TOGETHER: the same song on the Mac and on the iPad, in the same bar. One of them sounds (you choose which) and you can play from either.",
        ]),
        Entry(id: "v41", mac: "v41", date: "07-12-2026 06:32", items: [
            "TWO DECKS on the Mac, as on the iPad: another song on deck B, playing at the same time as A, at its tempo and in its bar.",
            "At the bottom, DECKS: A and B (⇧← ⇧→ change the one shown in the grid and the mixer), the crossfader (⌥← ⌥→, ⌥↓ to the center), the curve (⌥↑) and the key: A's, B's or in between (⇧↑).",
            "⇧↓: load a song on B, save the mashup of the two decks (Music › LoopGrid › Mashups) or open one; space for both.",
        ]),
        Entry(id: "v40", mac: "v40", date: "07-12-2026 06:23", items: [
            "Keyboard everywhere, with the key painted on each control: PADS, SCRATCH, LANDSCAPES, SELECT and a clip's menu.",
            "PADS: 5 kit, 6 DRUMS/NOTES, T REC, Y metronome, U quantize, I O swing, G REPEAT, J undo, K ×2, L clear pad, B lessons…; ⌥ + arrows and ⌥⏎ for the pattern.",
            "SCRATCH: 1-8 the track, Q W E R zoom, F CUT and H J K the record (stopped, back, forward) while you hold them.",
            "LANDSCAPES: V view, 1-5 the next ones, ↑ ↓ mark, L launch, S star, T JOURNEY; in JOURNEY and MORPHING, their whole panel and the crossfader (, .).",
            "⇥ SELECT with the keyboard (a clip's key marks it) and ↓ a clip's menu (the right-click one, with letters).",
        ]),
        Entry(id: "v39", mac: "v39", date: "07-12-2026 05:39", items: [
            "Effects, key, quantize and session open on top of the window with their keys painted inside; while they are open, the keyboard is theirs and esc closes them.",
            "Effects: each slot is a row of the keyboard (1… / Q… / A…): turn on, knob − and + (in steps of 5; hold it to keep going), previous and next effect, remove.",
            "Key: the 12 notes on the number row (1 = C … ¡ = B). Quantize: 1-5. Session: N, A, G, C, D, S, F, E, and ↑ ↓ ⏎ to open a saved one.",
            "“What next?”: ⌥9 ⌥O ⌥L choose the cards and ⌥. asks for others.",
        ]),
        Entry(id: "v38", mac: "v38", date: "06-12-2026 23:25", items: [
            "Text size: A− / A+ at the top right (or ⌘− / ⌘+, ⌘0 for 100%), from 80% to 200%. Everything grows: clips, mixer, buttons and the painted keys.",
            "With large text, the top bar goes to two rows so that the window fits on the screen.",
        ]),
        Entry(id: "v37", mac: "v37", date: "06-12-2026 23:08", items: [
            "Keyboard: each control has its key painted on it (º shows or hides them).",
            "1-8 / Q-I / A-K / Z-, launch the clips of scenes 1-4 (one column of keys = one track) and 9 O L . the scenes; with ⇧, scenes 5-8.",
            "⌥ + the same block: stop track, mute, solo and effects. ⌃: volume and the AUTO buttons.",
            "⏎ play, space stop, ← → page, + − BPM, ' ¡ key, ç major/minor, ` quantize, 0 AUTO, P What next?, Ñ ARM, ´ SLICE, < this window.",
        ]),
        Entry(id: "v36", mac: "v36", date: "28-11-2026 16:03", items: [
            "It shows in light or dark, whichever your Mac uses.",
            "ⓘ button at the top right: the version and what each version brings.",
        ]),
    ]

    public static let pad: [Entry] = [
        Entry(id: "0.9.10", mac: "v61", date: "28-12-2026", items: [
            "Headphones: send a column, or listen to one clip, without the audience hearing it. In Remote it uses the Mac's headphones. In Standalone it needs a DJ split cable: turn it on in the session menu › Headphones…",
            "Clones: SELECT › CLONE asks the Mac for three clones of a drum or bass clip and lets you choose between them and the real one. In Standalone you can play the ones a session already has.",
            "The crossfader between A and B can move by itself: “Auto” button next to it.",
            "Standalone: each song also brings its ready-made LANDSCAPES, without the Mac.",
        ]),
        Entry(id: "0.9.9", mac: "v60", date: "28-12-2026", items: [
            "FX opens the 2D surface directly, with this track's two effects. The pair is remembered for each track and saved with the session.",
            "On the surface, each axis has its own on/off button and a menu to change its effect. “Effects” opens the panel with the three effects.",
            "The whole app is in English. Voice commands and search understand English and Spanish.",
            "Standalone: after updating the app, the library can be listened to right away; it no longer has to be measured again.",
        ]),
        Entry(id: "0.9.8", mac: "v59", date: "27-12-2026", items: [
            "Filters button (next to SELECT): keeps at hand only the clips of so many bars, soft, medium or loud, or from one part of the song. The others are dimmed. The button says what you have set.",
            "Song parts in that same panel: tap Intro, Chorus… and their clips come in.",
            "Sequences per column: tap the track's name to play a suggested one, make your own or save it.",
            "Progress bar inside each clip that is playing, with the beat it is on. In orange, how long until it comes in.",
        ]),
        Entry(id: "0.9.7", mac: "v57", date: "26-12-2026", items: [
            "LOOP in PADS: hold a pad and its whole sound repeats, from start to end, until you let go. With the slices of a clip it is already on.",
            "The LANDSCAPES thumbnails are the grid in miniature: each clip in its place and in green the ones that play.",
            "When controlling the Mac you see the ready-made landscapes that each song brings.",
        ]),
        Entry(id: "0.9.6", mac: "v51", date: "26-12-2026", items: [
            "The Mac shows this device in CONNECTIONS with its version, its system and how long the connection takes.",
            "Columns sorted by intensity: the softest at the top, the loudest and fullest at the bottom.",
        ]),
        Entry(id: "0.9.5", mac: "v43", date: "18-12-2026 22:36", items: [
            "The Launch Control plugged into the Mac also controls this device in Standalone, over the USB cable or wifi. And the other way round: plugged in here, it can control the Mac.",
            "TOGETHER: the same song here and on the Mac, in the same bar. One of them sounds (you choose which) and you can play from either.",
            "It is all in “Mac and Launch Control”: tap the Mac button, at the top right, next to “?”, or the session menu.",
            "“?”, “Aa” and ⓘ move to the decks strip: on an 11\" iPad they were off the screen.",
        ]),
        Entry(id: "0.9.4", mac: "v36", date: "29-11-2026 11:40", items: [
            "The iPad 2 (Landscapes app) can also show the landscapes as a Net, not only as a list: all placed as they are here, with their 3 best steps; tap to launch, hold to star, morph or forget.",
        ]),
        Entry(id: "0.9.3", mac: "v36", date: "28-11-2026 23:25", items: [
            "Whatever is already complete on the device opens right away, without waiting for the hub.",
            "SONGS can be sorted by genre, BPM, key, artist or name, with genre and BPM filters.",
        ]),
        Entry(id: "0.9.1", mac: "v36", date: "28-11-2026 16:16", items: [
            "Opening a song from the hub no longer loses any clip while they download (before, one was sometimes missing and the song was saved as “_v2” without you having changed it).",
            "Saving and reopening a two-deck mashup saves each song under its own name.",
            "LANDSCAPES controller on the iPad 2: with the iPad 2's Landscapes app on the same wifi, you see Next up, the trail and all of them, and you launch, star, morph or forget from there (Standalone only).",
        ]),
        Entry(id: "0.9", mac: "v35", date: "28-11-2026 16:16", items: [
            "TWO DECKS: swipe left (outside the pads) to go to grid B and load another song; they play at the same time on A's clock.",
            "Crossfader A ↔ B, key of A / of B / in between, and “Mix A·B” with both mixers.",
            "Save the combination of the two decks to the hub (mashups/) and open it again.",
        ]),
        Entry(id: "0.8.6", mac: "v35", date: "27-11-2026 23:11", items: [
            "Net: Morphing button. Tapping a landscape blends it with the one playing (a real crossfade, both clips at once); if they are very different, it goes through in-between ones.",
            "Crossfader A ↔ B at the bottom, like a DJ's: it moves by itself on the beat or you move it with your finger.",
            "JOURNEY: new “Crossfade” interpolation.",
            "Start screen with three tabs: SONGS (by song), SESSIONS (what you saved) and MASHUPS.",
            "“Mix columns of 2 songs”: you choose which song each column comes from; it is saved to the hub in mashups/.",
            "● REC in the top bar (Standalone): records what is playing as WAV, saves it on the iPad (Files › LoopGrid Pad › Autónomo › Grabaciones) and uploads it to the hub (grabaciones/).",
        ]),
        Entry(id: "0.8.5", mac: "v35", date: "27-11-2026 23:07", items: [
            "Adjustable text size in the whole app (80–200%): “Aa” button at the top, next to ? and ⓘ, or in the session menu. It is remembered.",
        ]),
        Entry(id: "0.8.4", mac: "v35", date: "27-11-2026 23:02", items: [
            "Columns with very different colors between neighbors (red, sky blue, yellow, violet, orange, turquoise, magenta, blue).",
            "Launch Control XL 3: LEDs with fully saturated color, and the dimmed ones easier to see too.",
            "Launch Control XL 3: the 3 knobs of each column in the color of their column (brighter the more effect there is).",
        ]),
        Entry(id: "0.8.2", mac: "v35", date: "27-11-2026 22:31", items: [
            "LANDSCAPES: landscapes saved before the change to FLAC launch again (the sample is recognized by its name, not by its folder).",
            "Net: tapping a landscape launches it, as in Next up.",
            "Net: the landscape that is playing blinks; the chosen one goes to the center of the map.",
            "Landscapes come in on the next bar of the song, even if the session quantizes to less.",
            "“To CLIPS with this one” (at the top of LANDSCAPES and in the menu): goes back to the grid with that landscape playing.",
        ]),
        Entry(id: "0.8", mac: "v35", date: "25-11-2026 23:44", items: [
            "Help: “?” button next to ⓘ, with 18 topics and adjustable text (A− / A+).",
            "LANDSCAPES: the Net view is back (3 best steps per landscape, zoom, focus on tap) next to Next up and Linear.",
            "Near duplicates: an orange “≈” on the clip; in its menu, “Swap for a different one”.",
            "Search “Similar in” rhythm, timbre, harmony, dynamics or exact copy, with 5 sliders.",
        ]),
        Entry(id: "0.7.2", mac: "v35", date: "25-11-2026 21:06", items: [
            "Hub: the session opens at once and its clips come in as they download, the ones in scene 1 first.",
            "Hub: samples download as FLAC (same audio, bit for bit), almost half the bytes and half the space on the iPad.",
            "Simpler LANDSCAPES: the one playing in the center and its 5 best next ones with a score and the reason; tapping one launches it. Press and hold: JOURNEY to it.",
            "Centered grid: the top bar no longer pushes the columns to the right in Standalone mode.",
        ]),
        Entry(id: "0.7.1", mac: "v35", date: "25-11-2026 19:54", items: [
            "Hub: syncing only downloads the sessions (a few KB); a session's samples download when you open it, and only the missing ones.",
            "Hub: “Free up space” deletes the downloaded samples that the open session does not use (they stay on the hub and come back when you open it).",
        ]),
        Entry(id: "0.7", mac: "v35", date: "24-11-2026 00:29", items: [
            "LANDSCAPES Net: two-finger zoom, nodes that place themselves without overlapping, Linear / Net / Time × energy / Circle views and color from blue to red by order (like PyMOL) or by score.",
            "Tapping a landscape focuses on it and its neighbors; launch, “From here” and “To here” in the focus bar.",
            "JOURNEY: from one landscape to another by the smoothest route (with in-between landscapes if needed), with intensity, speed and interpolation (fade, filter, cut, track by track). The hardest step is marked with ‡.",
            "FOLLOW: listens to the music around you through the mic, works out its tempo and its “one”, and LoopGrid comes in at its rhythm without following itself.",
            "Storage on the VPS: download and upload songs, sessions and samples (Standalone mode).",
            "Search the library with an ordinary phrase (“bajo oscuro a 120 sin voz”: dark bass at 120, no vocals) and a net map per column.",
        ]),
        Entry(id: "0.6", mac: "v34", date: "23-11-2026", items: [
            "LANDSCAPES tab: every combination that plays for 4 bars is saved as a thumbnail; linear or net view, with a 0-100 score and the reason for each transition. Tapping a landscape launches it.",
            "“What next?” explains why it suggests each route (what is missing or too much, energy, key, similarity, stars).",
            "Compact top bar when it does not fit, and a margin for the rounded corners of the screen.",
        ]),
        Entry(id: "0.5", mac: "v33", date: "15-11-2026 10:20", items: [
            "SCRATCH tab next to CLIPS and PADS.",
            "Light or dark mode, whichever the iPad is using at the time.",
            "ⓘ button: version, when it was built and these changes.",
            "Shorter top bar so that it all fits on the 11\" iPad (the key is a single button, “D minor”).",
        ]),
        Entry(id: "0.4", mac: "v33", date: "14-11-2026 23:35", items: [
            "SELECT: mark several clips and launch them, stop them, vary them or move an effect on all of them at once.",
            "SCRATCH: the waveform as a record, a crossfader-style cut and back to tempo when you let go.",
            "AUTO: LoopGrid plays by itself; more/less intensity, hold still, change now, drop, break and stars it learns from.",
            "“What next?”: two or three ways to carry on, with similar samples from the library.",
            "PADS: ARM and SLICE a clip by its hits, and 29 lessons with a tempo that goes up, fingers, rain and progress.",
        ]),
        Entry(id: "0.3", mac: "v32", date: "07-11-2026 20:19", items: [
            "PADS page (finger drumming): kits from Ableton's Drum Racks, recording with quantize and swing, REPEAT, NOTES with scales, slicing a clip and 9 lessons.",
        ]),
        Entry(id: "0.2", mac: "v24–v30", date: "01-11-2026 22:16", items: [
            "STUTTER: holding pads repeats the slice (1/2 to 1/32), plus reverse, tape stop, half-time, gate and reorder modes.",
            "Effects: ⏻ to turn one off without losing its knob setting, and a 2D surface with two effects.",
            "Waveform on each clip and “always sort by density”.",
            "Launch Control XL 3 plugged into the iPad in Standalone; a clip cache that cleans itself.",
        ]),
        Entry(id: "0.1", mac: "v12–v23", date: "25-10-2026 22:50", items: [
            "Push-style controller for the Mac: grid, mixer, scenes, tempo and key.",
            "USB cable connection (2 ms latency) that falls back to wifi.",
            "Effects panel (15 per track) and the same colors as on the Mac.",
            "Standalone mode: copies the Mac's sessions and plays them without it.",
        ]),
    ]
}
