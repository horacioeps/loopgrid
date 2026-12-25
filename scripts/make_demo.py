#!/usr/bin/env python3
"""Synthesizes a demo session: 64 original loops (8 tracks x 8 scenes, A minor, 112 BPM) and its JSON.

    python3 scripts/make_demo.py            # needs numpy; writes to ~/Music/LoopGrid
    python3 scripts/make_demo.py --out DIR

Every sound is computed here, so the result is free of third-party samples. Nothing is overwritten:
if the demo already exists, a new _vN is written.
"""
import argparse
import json
import wave
from pathlib import Path

import numpy as np

SR, BPM = 44100, 112
BEAT = 60 / BPM
SCALE = [0, 2, 3, 5, 7, 8, 10]                      # natural minor
CHORDS = [[0, 5, 2, 6], [0, 3, 4, 0], [0, 6, 5, 4], [5, 6, 0, 0]]  # degrees, one per bar
rng = np.random.default_rng(7)


def hz(degree, octave):
    return 440 * 2 ** ((SCALE[degree % 7] + 12 * (degree // 7 + octave) - 0) / 12)


def tone(freq, seconds, shape="saw", bright=8, attack=0.005, decay=None, detune=0.0):
    """Additive synthesis: no aliasing."""
    t = np.arange(int(seconds * SR)) / SR
    out = np.zeros_like(t)
    for cents in ([-detune, detune] if detune else [0]):
        f = freq * 2 ** (cents / 1200)
        for k in range(1, bright + 1):
            if f * k > SR * 0.45 or (shape == "square" and k % 2 == 0):
                continue
            out += np.sin(2 * np.pi * f * k * t + k) / (k if shape != "sine" else k ** 3)
    env = np.minimum(1, t / attack) * np.minimum(1, (seconds - t) / 0.01)
    return out * env * (np.exp(-t / decay) if decay else 1)


def put(buf, x, beat):
    """Wraps around the end, so tails close the loop."""
    i = (int(round(beat * BEAT * SR)) + np.arange(len(x))) % len(buf)
    np.add.at(buf, i, x)


def kick():
    t = np.arange(int(0.32 * SR)) / SR
    return np.sin(2 * np.pi * (48 * t + 26 * (1 - np.exp(-t * 38)) / 9)) * np.exp(-t * 11)


def noise(seconds, decay, high=True):
    n = rng.standard_normal(int(seconds * SR))
    n = np.diff(n, prepend=0) * 0.6 if high else np.convolve(n, np.ones(6) / 6, "same")
    return n * np.exp(-np.arange(len(n)) / SR / decay)


def snare():
    t = np.arange(int(0.2 * SR)) / SR
    return 0.5 * noise(0.2, 0.05, False) + 0.5 * np.sin(2 * np.pi * 190 * t) * np.exp(-t * 28)


KICKS = [[0, 1, 2, 3], [0, 1.5, 2, 3.5], [0, 0.75, 2.5], [0, 2, 2.75], [0, 1, 2, 3], [0, 2.5], [0, 0.5, 2, 3.25], [0]]


def drums(s, bars):
    b = np.zeros(int(round(bars * 4 * BEAT * SR)))
    for bar in range(bars):
        for k in KICKS[s]:
            put(b, 0.9 * kick(), bar * 4 + k)
        for k in ([] if s == 7 else [1, 3]):
            put(b, 0.7 * snare(), bar * 4 + k)
        for i in range(0, 16, 1 if s in (3, 6) else 2):
            put(b, 0.14 * noise(0.06, 0.015 if i % 4 else 0.03), bar * 4 + i / 4)
    return b


def perc(s, bars):
    b = np.zeros(int(round(bars * 4 * BEAT * SR)))
    hits = [(i * (s + 3)) % 16 for i in range(4 + s % 4)]
    for bar in range(bars):
        for n, h in enumerate(hits):
            put(b, 0.3 * tone([420, 560, 780][n % 3] * (1 + 0.04 * s), 0.12, "sine", 2, 0.001, 0.03), bar * 4 + h / 4)
    return b


def line(s, bars, octave, steps, shape, bright, decay, length, detune=0.0):
    b = np.zeros(int(round(bars * 4 * BEAT * SR)))
    prog = CHORDS[s % 4]
    for bar in range(bars):
        for n, st in enumerate(steps):
            degree = prog[bar % 4] + [0, 2, 4, 7, 4, 2, 6, 4][(n * (1 + s % 3) + s) % 8] * (octave > -3)
            put(b, 0.35 * tone(hz(degree, octave), length * BEAT, shape, bright, 0.004, decay, detune), bar * 4 + st)
    return b


def chords(s, bars, octave, starts, length, shape, bright, attack, decay, detune):
    b = np.zeros(int(round(bars * 4 * BEAT * SR)))
    for bar in range(bars):
        for st in starts:
            for v in (0, 2, 4, 6 if s % 2 else 7):
                put(b, 0.18 * tone(hz(CHORDS[s % 4][bar % 4] + v, octave), length * BEAT, shape, bright, attack, decay, detune), bar * 4 + st)
    return b


TRACKS = [
    ("Drums", ["Four Floor", "Broken Step", "Half Moon", "Tight Hats", "Warehouse", "Sparse", "Shuffle", "Pulse"],
     lambda s: drums(s, 2)),
    ("Percussion", ["Clave", "Wood", "Tin Roof", "Marbles", "Drops", "Ladder", "Knock", "Rain"], lambda s: perc(s, 1)),
    ("Bass", ["Root", "Walk", "Rubber", "Low Tide", "Pluck", "Offbeat", "Drive", "Sub"],
     lambda s: line(s, 4, -3, [[0, 1.5, 2.5], [0, 1, 2, 3], [0, .75, 1.5, 3], [0, 2], [0, .5, 2, 2.5], [.5, 1.5, 2.5, 3.5],
                               [i / 2 for i in range(8)], [0]][s], "saw", 5 + s, 0.35, 0.9 if s < 7 else 3.8)),
    ("Keys", ["Stabs", "Offbeats", "Glass", "Two Hands", "Syncopa", "Bells", "Late", "Held"],
     lambda s: chords(s, 4, -1, [[0, 2.5], [.5, 1.5, 2.5, 3.5], [0, 3], [0, 1, 2, 3], [.75, 2.25], [0], [1.5], [0, 2]][s],
                      0.8, "square", 5, 0.004, 0.25, 0)),
    ("Pad", ["Dawn", "Harbor", "Slow Glow", "Mist", "Wide", "Amber", "North", "Dusk"],
     lambda s: chords(s, 4, -1 - s % 2, [0], 4, "saw", 4 + s, 0.4, None, 7)),
    ("Arp", ["Up", "Spiral", "Rain Down", "Skip", "Orbit", "Zigzag", "Threes", "Spark"],
     lambda s: line(s, 4, 0, [i / 4 for i in range(16)] if s % 2 else [i / 2 for i in range(8)], "square", 4, 0.09, 0.3)),
    ("Lead", ["Question", "Answer", "Climb", "Letter", "Kite", "Return", "Window", "Coda"],
     lambda s: line(s, 4, 0, [[0, 1.5, 3], [.5, 2], [0, 1, 2.5], [1, 3], [0, .5, 1], [2, 3], [0, 3.5], [0]][s], "saw", 6, 0.5, 1.4, 6)),
    ("Texture", ["Air", "Tape", "Shore", "Wind", "Dust", "Hiss", "Swell", "Glint"],
     lambda s: chords(s, 4, 1, [0], 4, "sine", 2, 1.2, None, 4 + s) * 0.6),
]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=Path.home() / "Music/LoopGrid")
    out = ap.parse_args().out.expanduser().resolve()
    n = 1
    while (out / f"Canciones/night-drive_v{n}").exists() or (out / f"Sesiones/night-drive (v{n}).json").exists():
        n += 1
    folder = out / f"Canciones/night-drive_v{n}"
    folder.mkdir(parents=True)
    (out / "Sesiones").mkdir(parents=True, exist_ok=True)
    slots = []
    for t, (track, names, make) in enumerate(TRACKS):
        for s, name in enumerate(names):
            x = make(s)
            x = 0.6 * x / max(1e-9, np.abs(x).max())
            key = "" if t < 2 else " Am"
            path = folder / f"{name} {BPM} bpm{key}.wav"
            with wave.open(str(path), "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(SR)
                w.writeframes((x * 32767).astype("<i2").tobytes())
            slots.append({"track": t, "scene": s, "path": str(path), "kind": "loop", "autoPitch": t >= 2})
    vol = [-3, -10, -5, -10, -14, -13, -12, -16]
    session = {"bpm": BPM, "key": "Am", "quantum": 4, "masterDb": -3, "slots": slots,
               "tracks": [{"name": tr[0], "volumeDb": v, "mute": False, "solo": False} for tr, v in zip(TRACKS, vol)]}
    target = out / f"Sesiones/night-drive (v{n}).json"
    target.write_text(json.dumps(session, ensure_ascii=False, indent=2), encoding="utf-8")
    print(target)


if __name__ == "__main__":
    main()
