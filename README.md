# LoopGrid

**A native loop grid for Mac, iPad and iPhone.** Drop in loops of any tempo and key; LoopGrid measures them, stretches and transposes them to your session, and lets you launch them by clip or by scene. Then it helps you play: it finds what fits next, morphs between combinations, and can improvise on its own.

![LoopGrid: an 8×8 grid of loops, with the clips that are playing in green, the mixer below and a key painted on every control](docs/screenshot.png)

<sub>The session in the pictures is synthesized by `scripts/make_demo.py`.</sub>

## What it does

- **Every loop fits.** Tempo, key and pitch are measured from the audio (or read from the file name). Loops are stretched to an exact number of beats and transposed as little as possible; percussion is never transposed.
- **Played from the keyboard.** Every control has a key, painted on it. One column of keys is one track. `º` shows or hides them all.
- **Moves by scale degrees.** Shift a clip up or down inside a scale (Dorian, Phrygian, flamenco…) and see how much of it stays in the scale.
- **Sequences per column.** Type `1-1-3-4` and that track plays those clips in that order. It also suggests some.
- **Landscapes.** Each combination that you play is saved as a “landscape”, with a score for every transition. LoopGrid also generates new ones by type and finds the smoothest routes between them.
- **Arrange.** Build a whole song landscape by landscape: put the first one, LoopGrid proposes the next. It plays from beginning to end and is saved as audio.
- **Library.** The sheet of each song, a map of which songs and clips sound alike, and combinations of clips from two songs, with a score and the reason. It reads the folders named `<song>_v1` in `~/Music/LoopGrid/Canciones`; the separate program that splits a recording into loops is not in this repository.
- **Sample.** Record the microphone while the music plays; the take goes into a cell, cut to the bar.
- **Morphing.** Real crossfades between two clips or two whole landscapes; if they are too different, it goes through others in between.
- **AUTO.** It plays the session by itself, in phrases. You guide it (more, less, drop, break) and rate it with stars.
- **Finger drumming.** 16 pads, recording with quantize and swing, note repeat, lessons, and any clip sliced into pads.
- **Clone this clip.** Three copies of any drum or bass loop, played again from scratch by the computer: nearly the same, similar, or free (needs Python with numpy).
- **Two decks,** with crossfader, curve and key matching.
- **Effects, stutter and scratch,** and support for the Novation Launch Control XL 3.
- **Voice commands,** recognized on the device: “faster”, “remove the vocals”, “play bass 3”. Spanish works too.
- **Share the last seconds** as a square or vertical video, as audio, or as a link on your own server, without having pressed record.
- **Export to Ableton Live** as a Live Set with the original samples and warp markers: everything, or only what is playing.
- **Sorted by intensity.** Each column goes from the softest clip at the top to the loudest and busiest at the bottom.
- **Help everywhere.** Rest the pointer on any control, label or meter and a bubble explains it, with a link to its section of the [built-in manual](manual/MANUAL.md).
- **Works with Claude Code:** `LoopGrid mcp` is an MCP server, so Claude can read the session and play it.

![Generated landscapes, each with its score, and the best routes between them](docs/landscapes.png)

## iPad and iPhone

The iPad app is a controller for the Mac (2 ms over USB, or Wi-Fi) and also runs the whole engine by itself, without the Mac. The iPhone app is the same code with its own screen. See [ipad/README.md](ipad/README.md).

## Build and run

You need macOS 15 or later, and Xcode or its Command Line Tools. No dependencies.

```bash
git clone https://github.com/horacioeps/loopgrid.git
cd loopgrid
swift run -c release LoopGrid
```

To get a demo session (needs Python with numpy), then open it from the session menu, top left:

```bash
python3 scripts/make_demo.py
```

To build the app, `scripts/build-app.sh` runs the self-test, leaves a zip in `build/`, copies it to `~/Downloads` and **replaces `/Applications/LoopGrid.app`**. The app is signed ad hoc, not notarized. Voice commands need the packaged app.

Your sessions and samples are plain files in `~/Music/LoopGrid`.

### Use it from Claude Code

With the packaged app open, start Claude Code in this folder: `.mcp.json` already points to it.

## How it is made

| Folder | What it holds |
|---|---|
| `Sources/LoopGridCore` | Audio engine, analysis, warping, landscapes, AUTO, and the tests that measure the audio |
| `Sources/LoopGridRemote` | Messages between the Mac and the iPad, voice command parser |
| `Sources/LoopGridPadsUI` | SwiftUI views shared by the three platforms |
| `Sources/LoopGrid` | The Mac app and its command line |
| `ipad` | iPad and iPhone apps |
| `hub` | Optional server to sync songs and share links |

Code comments are in English. The files that LoopGrid writes keep some field and folder names in Spanish.

The tests render audio and measure it: that clips start on the beat, that crossfades keep their power, that nothing clicks or clips. The main ones:

```bash
swift run -c release LoopGrid selftest
swift run -c release LoopGrid scapes-test
swift run -c release LoopGrid play-test
```

`LoopGrid help` lists the rest. Some of them need a session or a library of your own.

## License

[PolyForm Noncommercial 1.0.0](LICENSE): free to use, copy and modify for **noncommercial** purposes (personal use, research, education, nonprofits).

**Commercial use** requires a separate license. Contact horacio@validabits.com.

Required Notice: Copyright (c) 2026 Horacio Pérez Sánchez (horacio@validabits.com)

Ableton Live, Novation and Launch Control are trademarks of their owners. LoopGrid is not affiliated with them.
