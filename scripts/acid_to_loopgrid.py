#!/usr/bin/env python3
"""ACID Pro project (.acd) → audio of the whole song and a LoopGrid session with its arrangement.

    ~/Downloads/mashup/.venv/bin/python scripts/acid_to_loopgrid.py PROJECT.acd --label NAME --layout LAYOUT.json

Reads the timeline of the project (checked with ACID Pro 6 files; the format is not documented):
tempo, tracks, volume, pan, volume envelope and where each event starts and how long it lasts. The
samples must be next to the .acd. Only projects whose loops were recorded at the project's tempo:
nothing is stretched here.

LAYOUT.json says which ACID tracks (0, 1…) go in each of LoopGrid's 8 columns; a list inside the list
is several tracks added together in the same clips:
    {"key": "F#m", "columns": [{"name": "Drums", "tracks": [0, 1]}, {"name": "Lead", "tracks": [[15, 16]]}]}

Writes, without overwriting anything:
    ~/Music/LoopGrid/Canciones/<label>_vN/   the clips, with the volume of the project, and informe.json
    ~/Music/LoopGrid/Sesiones/<label> (vN).json
    ~/Library/Application Support/LoopGrid/Arrangements/<label> (vN).json
    ~/Music/LoopGrid/Compartidos/<label>_vN/ the whole song: as it was saved and with the phase fixed
"""
import argparse
import json
import re
import struct
import subprocess
import time
import wave
from pathlib import Path

import numpy as np

SR = 44100
PPQ = 24576          # ticks per beat
MEDIA_UNIT = 1e-7    # offsets inside a sample: units of 100 ns
TRACKS, SCENES = 8, 8
HOME = Path.home()


def chunks(b, p, end):
    """(is it a list, id, start of the data, end): 16-byte id + 64-bit size, aligned to 8 bytes."""
    while p + 24 <= end:
        size = struct.unpack_from("<Q", b, p + 16)[0]
        if size < 24 or p + size > end:
            return
        is_list = b[p:p + 4] in (b"riff", b"list")
        gid = (b[p + 24:p + 40] if is_list else b[p:p + 16]).hex()[:8]
        yield is_list, gid, p + (40 if is_list else 24), p + size
        if is_list:
            yield from chunks(b, p + 40, p + size)
        p += (size + 7) & ~7


def text(d):
    return [m.group().decode("utf-16le") for m in re.finditer(rb"(?:[\x20-\xff]\x00){3,}", d)]


def read_project(path):
    b = path.read_bytes()
    if b[:4] != b"riff":
        raise SystemExit(f"{path.name} does not look like an ACID project")
    tracks, tempo = [], None
    for is_list, g, a, z in chunks(b, 0, len(b)):
        d = b[a:z]
        if is_list:
            continue
        if g == "49076c4d":
            tracks.append(dict(file=None, vol=1.0, pan=0.0, env=[], events=[], flag=bool(struct.unpack_from("<I", d, 8)[0] & 0x10)))
        elif g == "be396794":
            us = struct.unpack_from("<I", d, 8)[0]
            if 200_000 < us < 2_000_000:
                tempo = 60e6 / us
        elif not tracks:
            continue
        elif g == "276cd469":
            tracks[-1]["vol"], tracks[-1]["pan"] = struct.unpack_from("<2f", d, 12)
        elif g == "44030abf":
            tracks[-1]["file"] = text(d)[0]
        elif g == "6a208d16":
            _, _, start, length, offset = struct.unpack_from("<5q", d, 0)
            tracks[-1]["events"].append((start / PPQ, length / PPQ, offset * MEDIA_UNIT))
        elif g == "5c1b7084":
            n = struct.unpack_from("<I", d, 24)[0]
            pts = [struct.unpack_from("<qf", d, 56 + 24 * i) for i in range(n) if 56 + 24 * i + 12 <= len(d)]
            # The first two or three points are ACID's own marks before the beginning.
            tracks[-1]["env"] = [(t / PPQ, v) for t, v in pts if t > 0]
    if not tempo:
        raise SystemExit("could not find the tempo of the project")
    return tracks, tempo


def load(path):
    with wave.open(str(path)) as w:
        if w.getframerate() != SR or w.getsampwidth() != 2:
            raise SystemExit(f"{path.name}: only 44.1 kHz and 16 bits")
        x = np.frombuffer(w.readframes(w.getnframes()), "<i2").reshape(-1, w.getnchannels()).T / 32768.0
    return np.repeat(x, 2, axis=0) if len(x) == 1 else x.copy()


def save(path, x):
    path.parent.mkdir(parents=True, exist_ok=True)
    x = np.clip(x, -1, 1)
    d = (x.T * 8388607).round().astype("<i4").reshape(-1, 1).view("u1").reshape(-1, 4)[:, :3]
    with wave.open(str(path), "wb") as w:
        w.setnchannels(2), w.setsampwidth(3), w.setframerate(SR)
        w.writeframes(d.tobytes())


class Song:
    def __init__(self, path, fix_phase):
        self.tracks, self.tempo = read_project(path)
        self.fpb = SR * 60 / self.tempo
        self.audio, self.fixed = {}, []
        for t in self.tracks:
            x = load(path.parent / t["file"])
            # A channel upside down cancels out on a mono speaker (a phone, a club).
            if fix_phase and np.corrcoef(x)[0, 1] < -0.5:
                x[1] *= -1
                self.fixed.append(t["file"])
            self.audio[t["file"]] = x
        self.beats = max(s + n for t in self.tracks for s, n, _ in t["events"])

    def frames(self, beat):
        return int(round(beat * self.fpb))

    def piece(self, i, a, b, pan=True):
        """Track i between beats a and b, as it sounds in the project. None if it is silent."""
        t = self.tracks[i]
        x = self.audio[t["file"]]
        fa, fb = self.frames(a), self.frames(b)
        out, any_ = np.zeros((2, fb - fa)), False
        for s, n, off in t["events"]:
            lo, hi = max(fa, self.frames(s)), min(fb, self.frames(s + n))
            if hi <= lo:
                continue
            any_ = True
            k = (np.arange(lo, hi) - self.frames(s) + int(round(off * SR))) % x.shape[1]
            seg = x[:, k].copy()
            # 3 ms at the ends, so that cutting a sample short does not click.
            f = min(132, seg.shape[1] // 2)
            if lo == self.frames(s) and off > 0:
                seg[:, :f] *= np.linspace(0, 1, f)
            if hi == self.frames(s + n) and k[-1] != x.shape[1] - 1:
                seg[:, -f:] *= np.linspace(1, 0, f)
            out[:, lo - fa:hi - fa] += seg
        if not any_:
            return None
        g = np.full(fb - fa, t["vol"])
        if t["env"]:
            bt, v = zip(*([(0.0, 0.0)] + t["env"]))
            g = g * np.interp(np.arange(fa, fb) / self.fpb, bt, v)
        out *= g
        if pan:
            out[0] *= 1 - max(0, t["pan"])
            out[1] *= 1 + min(0, t["pan"])
        return out

    def print_of(self, group, a, b):
        """What identifies the piece between two beats: samples, points in them and volume. Two equal
        ones sound the same (the audio can differ by one sample, from rounding the beats)."""
        out = []
        for i in group:
            t = self.tracks[i]
            size = self.audio[t["file"]].shape[1] / self.fpb
            level = [round(float(np.interp(x, *zip(*([(0.0, 0.0)] + t["env"])))), 2) for x in np.linspace(a + 0.05, b - 0.05, 9)] if t["env"] else []
            for s, n, off in sorted(t["events"]):
                lo, hi = max(a, s), min(b, s + n)
                if hi > lo:
                    # A whole turn of the sample is its beginning again, whatever the decimals say.
                    at = round((lo - s + off * SR / self.fpb) % size, 2)
                    out.append((i, round(lo - a, 2), round(hi - a, 2), 0.0 if size - at < 0.02 else at, tuple(level)))
        return tuple(out)

    def mix(self, skip=()):
        out = np.zeros((2, self.frames(self.beats)))
        for i, t in enumerate(self.tracks):
            if i in skip or not t["events"]:
                continue
            out += self.piece(i, 0, self.beats)
        return out


def free(make):
    return next(n for n in range(1, 999) if not make(n).exists())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("project", type=Path)
    ap.add_argument("--label", required=True)
    ap.add_argument("--layout", type=Path, required=True)
    ap.add_argument("--print", action="store_true", dest="show", help="only print the timeline")
    a = ap.parse_args()
    song = Song(a.project, True)
    layout = json.loads(a.layout.read_text())
    if a.show:
        for i, t in enumerate(song.tracks):
            print(i, t["file"], f"vol {t['vol']:.2f} pan {t['pan']:+.2f}", "flag" if t["flag"] else "", [(s / 4 + 1, n / 4) for s, n, _ in t["events"]])
        return
    canciones, sesiones = HOME / "Music/LoopGrid/Canciones", HOME / "Music/LoopGrid/Sesiones"
    v = max(free(lambda n: canciones / f"{a.label}_v{n}"), free(lambda n: sesiones / f"{a.label} (v{n}).json"))
    out, title = canciones / f"{a.label}_v{v}", f"{a.label} (v{v})"
    shared = HOME / f"Music/LoopGrid/Compartidos/{a.label}_v{v}"

    fixed, raw = song.mix(), Song(a.project, False).mix()
    gain = 0.89 / max(np.abs(fixed).max(), np.abs(raw).max())
    bars = int(round(song.beats / 4))
    columns = layout["columns"]
    state = [[None] * bars for _ in range(TRACKS)]
    tracks, slots, report = [], [], []
    for c in range(TRACKS):
        col = columns[c] if c < len(columns) else dict(name=str(c + 1), tracks=[])
        tracks.append(dict(name=col["name"], volumeDb=0.0, mute=False, solo=False))
        clips = []

        def add(x, mark, name, first, beats):
            for i, k in enumerate(clips):
                if k["mark"] == mark:
                    return i
            clips.append(dict(x=x, mark=mark, name=name, first=first, beats=beats))
            return len(clips) - 1

        for member in col["tracks"]:
            group = member if isinstance(member, list) else [member]
            name = " + ".join(Path(song.tracks[i]["file"]).stem.replace("Toma de Registro", "Take") for i in group)

            def cut(b0, b1):
                parts = [p for p in (song.piece(i, b0 * 4, b1 * 4) for i in group) if p is not None]
                return sum(parts) if parts else None

            events = sorted({(s, n) for i in group for s, n, _ in song.tracks[i]["events"]})
            if not events:
                # In the project but never used in the song: it goes in as a spare.
                i = group[0]
                add(song.audio[song.tracks[i]["file"]][:, :song.frames(4)] * song.tracks[i]["vol"], name, name + " (unused)", None, 4)
                continue
            for s, n in events:
                b0, nb = int(s // 4), max(1, int(round(n / 4)))
                if s % 4 or n % 4:
                    nb = 1
                loop = round(song.audio[song.tracks[group[0]]["file"]].shape[1] / song.fpb)
                unit = 1 if loop <= 4 else nb
                mark = lambda x, y: song.print_of(group, x * 4, y * 4)
                if unit < nb and len({mark(b0 + k, b0 + k + unit) for k in range(0, nb, unit)}) > 1:
                    unit = nb       # a fade: the whole event is one clip
                for k in range((nb + unit - 1) // unit):
                    x, y = b0 + k * unit, b0 + (k + 1) * unit
                    i = add(cut(x, y), mark(x, y), name, x, unit * 4)
                    for bar in range(b0 + k * unit, min(bars, b0 + (k + 1) * unit)):
                        if state[c][bar] not in (None, i):
                            raise SystemExit(f"two tracks at once in column “{col['name']}”, bar {bar + 1}: change the layout")
                        state[c][bar] = i
        if len(clips) > SCENES:
            raise SystemExit(f"column “{col['name']}” needs {len(clips)} clips; only {SCENES} fit")
        names, loops = {}, []
        for s, k in enumerate(clips):
            names[k["name"]] = names.get(k["name"], 0) + 1
            many = sum(x["name"] == k["name"] for x in clips) > 1
            label = k["name"] + (f" {'abcdefgh'[names[k['name']] - 1]}" if many else "")
            file = out / f"{a.label} {col['name']} {label} {song.tempo:.0f} bpm {k['beats'] // 4}c.wav"
            save(file, k["x"] * gain)
            k.update(path=str(file), label=label)
            slots.append(dict(track=c, scene=s, path=str(file), kind="loop", autoPitch=False))
            t0 = None if k["first"] is None else round(k["first"] * 240 / song.tempo, 3)
            loops.append(dict(file=file.name, beats=k["beats"], t0=t0, bpm=round(song.tempo, 3), made="ACID project, with its volume"))
        report.append(dict(name=col["name"], source="ACID", loops=loops))
        state[c] = [None if i is None else dict(path=clips[i]["path"], name=Path(clips[i]["path"]).stem) for i in state[c]]

    # The arrangement: a new block each time something changes.
    blocks = []
    for bar in range(bars):
        now = [state[c][bar] for c in range(TRACKS)]
        if blocks and blocks[-1]["parts"] == now:
            blocks[-1]["bars"] += 1
        else:
            blocks.append(dict(id=len(blocks) + 1, parts=now, bars=1))
    sesiones.mkdir(parents=True, exist_ok=True)
    (sesiones / f"{title}.json").write_text(json.dumps(dict(
        bpm=round(song.tempo, 2), key=layout.get("key", "Am"), quantum=4, masterDb=0.0, tracks=tracks, slots=slots), indent=2, ensure_ascii=False))
    arr = HOME / "Library/Application Support/LoopGrid/Arrangements" / f"{title}.json"
    arr.parent.mkdir(parents=True, exist_ok=True)
    arr.write_text(json.dumps(dict(version=1, session=title, blocks=blocks), indent=1, ensure_ascii=False))
    (out / "informe.json").write_text(json.dumps(dict(
        song=a.project.name, label=a.label, version=f"v{v}", motor="ACID project", bpm=round(song.tempo, 2), key=layout.get("key"),
        made=time.strftime("%Y-%m-%d %H:%M"), phase_fixed=song.fixed, columns=report,
        origin=dict(title=a.label, artist=layout.get("artist"), source="ACID Pro project of the author", license="own work")), indent=2, ensure_ascii=False))
    save(shared / f"{a.label} - as it was saved.wav", raw * gain)
    save(shared / f"{a.label} - phase fixed.wav", fixed * gain)
    for f in shared.glob("*.wav"):
        subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "256000", str(f), str(f.with_suffix(".m4a"))], check=True)
    print(f"{title}: {song.tempo:.2f} BPM, {bars} bars, {song.beats * 60 / song.tempo:.0f} s, {len(slots)} clips, {len(blocks)} blocks")
    print("one channel upside down, fixed:", ", ".join(song.fixed) or "none")
    print(out, shared, sep="\n")


if __name__ == "__main__":
    main()
