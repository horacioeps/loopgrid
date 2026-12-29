#!/usr/bin/env python3
"""Prototype: drum and bass loops similar to others, synthesised from what is measured in them.

    python3 scripts/imitate_loops.py CARPETA_DE_LA_CANCION [--out DIR] [--semilla 1]

From each loop the hits or notes are measured (where, how much and which) and, across all the song's, how
each hit sounds (spectrum and decay) or each note (strength of its harmonics over time). With that it is
played again from scratch, with sines and noise: not one sample of the original audio is copied. Three versions of each:

    casi igual   the same, played with the computed sounds
    parecida     the strong hits or notes in place and the rest changed; somewhat different sound
    libre        another rhythm and other notes with the same feel (time signature, density, scale, register)

Overwrites nothing: new folder `<canción>-imitada_vN`. Only needs numpy.
"""
import argparse
import json
import multiprocessing
import re
import subprocess
import tempfile
import unicodedata
import wave
from pathlib import Path

import numpy as np

EPS = 1e-9
# Drums: three layers by frequency, each with its hits. So a kick and a cymbal at once don't get in the way.
LAYERS = {"grave": (20, 170), "medio": (170, 5000), "agudo": (5000, 18000)}
HIT = {"grave": 0.45, "medio": 0.32, "agudo": 0.22}      # seconds measured from each hit
KINDS = {"grave": 2, "medio": 4, "agudo": 3}             # distinct sounds per layer
VERSIONS = ["casi igual", "parecida", "libre"]


# Audio ------------------------------------------------------------------------------------------------

def load(path):
    with wave.open(str(path)) as w:
        n, c, width, sr = w.getnframes(), w.getnchannels(), w.getsampwidth(), w.getframerate()
        raw = np.frombuffer(w.readframes(n), np.uint8)
    if width == 3:
        b = raw.reshape(-1, 3).astype(np.int32)
        a = ((b[:, 0] << 8 | b[:, 1] << 16 | b[:, 2] << 24) >> 8) / 8388608
    elif width == 2:
        a = raw.view("<i2") / 32768
    else:
        raise SystemExit(f"{path.name}: {width * 8} bits no se admite")
    return a.reshape(n, c), sr


def save(path, x, sr):
    """24 bits, stereo."""
    v = np.clip(np.round(x * 8388607), -8388608, 8388607).astype("<i4")
    with open(path, "xb") as f, wave.open(f, "wb") as w:
        w.setnchannels(x.shape[1])
        w.setsampwidth(3)
        w.setframerate(sr)
        w.writeframes(v.reshape(-1, 1).view(np.uint8).reshape(-1, 4)[:, :3].tobytes())


def band(x, sr, lo, hi):
    """Zero-phase, circular filter: the loop still closes."""
    f = np.fft.rfftfreq(len(x), 1 / sr)
    g = lambda c, up: 0.5 * (1 + np.tanh(np.clip(np.log2(np.maximum(f, 1) / c) * (8 if up else -8), -20, 20)))
    return np.fft.irfft(np.fft.rfft(x) * g(lo, True) * g(hi, False), len(x))


def smooth(x, n):
    """Moving average of n samples, two passes (triangular window); at the edges, with what there is."""
    h = max(1, n // 4)
    lo, hi = np.maximum(np.arange(len(x)) - h, 0), np.minimum(np.arange(len(x)) + h + 1, len(x))
    for _ in range(2):
        c = np.r_[0, np.cumsum(x)]
        x = (c[hi] - c[lo]) / (hi - lo)
    return x


def envelope(x, sr, ms):
    """Nivel eficaz, circular."""
    n = max(4, int(sr * ms / 1000))
    return np.sqrt(np.maximum(0, smooth(np.r_[x[-n:], x, x[:n]] ** 2, n)[n:-n]))


def around(x, start, n):
    return x[(start + np.arange(n)) % len(x)]


def put(buf, x, start):
    np.add.at(buf, (int(start) + np.arange(len(x))) % len(buf), x)


# Drums: measuring ------------------------------------------------------------------------------------

def hits(x, sr, layer, steps):
    """Hits of a layer: [step, offset in steps, strength, start sample]."""
    e = envelope(x, sr, 8 if layer != "grave" else 22)
    hop = 64
    e = e[: len(e) // hop * hop].reshape(-1, hop).mean(1)
    lag = max(1, int(sr * (0.012 if layer != "grave" else 0.03) / hop))
    rise = np.maximum(0, e - np.roll(e, lag))
    gap = int(sr * 0.07 / hop)
    out, top, step = [], rise.max(), len(x) / steps
    for i in np.argsort(-rise):
        if rise[i] < 0.11 * top:
            break
        if any(min(abs(i - j), len(rise) - abs(i - j)) < gap for j, _ in out):
            continue
        # A rise that doesn't stand out over what was already playing is tail, not a hit.
        if rise[i] > 0.25 * e[i]:
            out.append((i, rise[i]))
    res = []
    for i, _ in out:
        start = int((i - lag * 0.6) * hop)
        pos = (start / step) % steps
        s = int(round(pos))
        peak = around(e, i, max(2, int(0.03 * sr / hop))).max()
        res.append({"step": s % steps, "off": pos - s, "vel": float(peak), "start": start})
    return sorted(res, key=lambda h: h["step"])


def spectrum_shape(seg, sr):
    f = np.geomspace(60, 16000, 25)
    P = np.abs(np.fft.rfft(seg * np.hanning(len(seg)))) ** 2
    q = np.fft.rfftfreq(len(seg), 1 / sr)
    v = np.array([P[(q >= a) & (q < b)].sum() + 1e-10 for a, b in zip(f[:-1], f[1:])])
    return np.log10(v / v.sum() + 1e-4)


def cluster(F, k, rng):
    k = min(k, len(F))
    C = F[[0]]
    while len(C) < k:
        C = np.vstack([C, F[np.argmax(((F[:, None] - C) ** 2).sum(2).min(1))]])
    for _ in range(30):
        lab = ((F[:, None] - C) ** 2).sum(2).argmin(1)
        C = np.array([F[lab == j].mean(0) if (lab == j).any() else C[j] for j in range(len(C))])
    return lab


def learn_drums(loops, rng):
    """The song's sounds, across all its loops: mean fine spectrum and decay by bands."""
    layers = {}
    for name, (lo, hi) in LAYERS.items():
        all_hits = []
        for lp in loops:
            y = band(lp["mono"], lp["sr"], lo, hi)
            lp["bands"][name] = y
            lp["hits"][name] = hits(y, lp["sr"], name, lp["steps"])
            all_hits += [(lp, h) for h in lp["hits"][name]]
        sr = loops[0]["sr"]
        n = int(HIT[name] * sr)
        segs = np.array([around(lp["bands"][name], h["start"], n) for lp, h in all_hits])
        lab = cluster(np.array([spectrum_shape(s[: int(0.12 * sr)], sr) for s in segs]), KINDS[name], rng)
        voices = []
        for j in range(lab.max() + 1):
            m = np.where(lab == j)[0]
            if not len(m):
                voices.append(None)
                continue
            for i in m:
                all_hits[i][1]["kind"] = j
            # The cleanest ones (those that die away most) rule: less tail from other hits.
            tail = [np.sqrt((segs[i][n // 2:] ** 2).mean()) / (np.sqrt((segs[i][: n // 4] ** 2).mean()) + EPS) for i in m]
            best = m[np.argsort(tail)[: max(2, int(np.ceil(len(m) * 0.6)))]]
            voices.append(measure_voice(segs[best], [all_hits[i][1]["vel"] for i in best], sr, name))
        layers[name] = voices
    return layers


def typical(envs, sr):
    """Typical decay: the median on the attack and then the lowest (the rest is other hits coming)."""
    E = np.array(envs)
    n = E.shape[1]
    w = np.clip((np.arange(n) / sr - 0.03) / 0.06, 0, 1)
    return (1 - w) * np.median(E, 0) + w * np.quantile(E, 0.2, axis=0)


def measure_voice(S, vel, sr, name):
    S = S / (np.array(vel)[:, None] + EPS)
    n = S.shape[1]
    f = np.fft.rfftfreq(n, 1 / sr)
    lo, hi = LAYERS[name]
    v = {"n": n}
    if name == "grave":
        # A falling sine: the frequency comes from the zero crossings, hit by hit.
        tracks = []
        for s in S:
            s = s - s.mean()
            z = np.where((s[:-1] < 0) & (s[1:] >= 0))[0] + 0.0
            if len(z) > 3:
                fr = sr / np.diff(z)
                tracks.append(np.interp(np.arange(n), (z[:-1] + z[1:]) / 2, np.clip(fr, 30, 170)))
        fr = np.median(tracks, 0) if tracks else np.full(n, 60.0)
        k = np.hanning(int(0.03 * sr))
        pad = len(k)
        v["freq"] = np.convolve(np.pad(fr, pad, "edge"), k / k.sum(), "same")[pad:-pad]
        v["env"] = typical([envelope(np.pad(s, (0, n)), sr, 25)[:n] for s in S], sr)
        return v
    mag = np.sqrt((np.abs(np.fft.rfft(S * np.hanning(2 * n)[n:], axis=1)) ** 2).mean(0))
    v["mag"] = mag
    # Own decay for each band.
    edges = np.geomspace(lo, hi, 9 if name == "medio" else 5)
    v["edges"] = edges
    v["envs"] = [typical([envelope(band(np.pad(s, (0, n)), sr, a, b), sr, 5)[:n] for s in S], sr) for a, b in zip(edges[:-1], edges[1:])]
    return v


# Drums: playing --------------------------------------------------------------------------------------

def drum_voice(v, sr, name, rng, tune=1.0, decay=1.0):
    """A new hit every time: the noise comes out different, as when someone plays."""
    n = v["n"]
    t = np.minimum(np.arange(n) / decay, n - 1)
    fade = np.minimum(1, (n - np.arange(n)) / (0.03 * sr)) * np.minimum(1, np.arange(n) / (0.0008 * sr))
    if name == "grave":
        f = np.interp(t, np.arange(n), v["freq"]) * tune
        return np.sin(2 * np.pi * np.cumsum(f) / sr) * np.interp(t, np.arange(n), v["env"]) * 1.41 * fade
    out = np.zeros(n)
    f = np.arange(n + 1) * sr / (2 * n)
    mag = np.interp(f / tune, np.fft.rfftfreq(n, 1 / sr), v["mag"])
    noise = np.fft.irfft(mag * np.exp(2j * np.pi * rng.random(n + 1)), 2 * n)
    for a, b, env in zip(v["edges"][:-1], v["edges"][1:], v["envs"]):
        y = band(noise, sr, a * tune, b * tune)[:n]
        out += y / (np.sqrt((y ** 2).mean()) + EPS) * np.interp(t, np.arange(n), env)
    return out * fade


def play_drums(lp, pattern, layers, rng, kit):
    sr, n = lp["sr"], len(lp["mono"])
    out, step, takes = np.zeros((n, 2)), n / lp["steps"], {}
    for name, hs in pattern.items():
        for i, h in enumerate(hs):
            v = layers[name][h["kind"]]
            if v is None:
                continue
            key = (name, h["kind"], i % 3)      # three takes of each sound, in turns
            if key not in takes:
                takes[key] = drum_voice(v, sr, name, rng, *kit[key[:2]])
            y = takes[key] * h["vel"]
            pan = 0 if name == "grave" else {"medio": 0.10, "agudo": 0.22}[name] * (-1) ** h["kind"]
            at = (h["step"] + h["off"]) * step
            for c in (0, 1):
                put(out[:, c], y * (1 + pan * (1 if c else -1)), at)
    return out


def vary_drums(lp, loops, version, rng):
    src = {k: [dict(h) for h in v] for k, v in lp["hits"].items()}
    if version == "casi igual":
        return src
    bars = lp["steps"] // 16
    others = [(o, b) for o in loops for b in range(o["steps"] // 16)]
    out = {k: [] for k in src}
    for b in range(bars):
        for beat in range(4):
            steps = range(b * 16 + beat * 4, b * 16 + beat * 4 + 4)
            # Libre: each beat comes from another bar of the song, often from two (lows from one, highs from another).
            pick = {}
            for name in src:
                o, ob = others[rng.integers(len(others))]
                pick[name] = (o, ob * 16 + beat * 4)
            for name in src:
                peak = max(h["vel"] for h in lp["hits"][name])
                here = [h for h in src[name] if h["step"] in steps]
                if version == "parecida":
                    for h in here:
                        weak = h["vel"] < 0.55 * peak
                        if weak and rng.random() < 0.35:
                            if rng.random() < 0.6:      # moves by a sixteenth
                                h["step"] = (h["step"] + rng.choice([-1, 1])) % lp["steps"]
                            else:
                                continue                # or goes silent
                        h["vel"] *= rng.uniform(0.8, 1.2) if weak else rng.uniform(0.92, 1.08)
                        out[name].append(h)
                    if name != "grave" and rng.random() < 0.35:
                        kind = int(rng.choice([h["kind"] for h in lp["hits"][name]]))
                        out[name].append({"step": int(rng.choice(list(steps))), "off": 0.0, "vel": peak * rng.uniform(0.15, 0.35), "kind": kind})
                else:
                    o, first = pick[name]
                    scale = peak / max(h["vel"] for h in o["hits"][name])
                    for h in o["hits"][name]:
                        if first <= h["step"] < first + 4:
                            s = h["step"] - first
                            if s and rng.random() < 0.3:
                                s = int(rng.integers(1, 4))
                            out[name].append({"step": steps[0] + s, "off": h["off"], "vel": h["vel"] * scale * rng.uniform(0.85, 1.1), "kind": h["kind"]})
    for name, hs in out.items():     # two equal hits in the same spot: the strong one stays
        seen = {}
        for h in sorted(hs, key=lambda h: h["vel"]):
            seen[h["step"]] = h
        out[name] = sorted(seen.values(), key=lambda h: h["step"])
    return out


def make_kit(layers, version, rng):
    spread = {"casi igual": 0.0, "parecida": 0.08, "libre": 0.2}[version]
    return {(name, j): (2 ** rng.uniform(-spread, spread) * (1 if name == "grave" else 1 + spread * 0.5), 1 + rng.uniform(-1.5, 1) * spread)
            for name, vs in layers.items() for j in range(len(vs))}


# Bajo: medir ------------------------------------------------------------------------------------------

def pitch_track(x, sr, hop=256, fmin=36, fmax=330):
    """YIN at a quarter of the frequency; circular. Columns: Hz, aperiodicity, level."""
    q = 4
    y, r = band(x, sr, 25, 1500)[::q], sr / q
    t0, t1, w = int(r / fmax), int(r / fmin), 1024
    Y, out = np.r_[y[-w:], y, y[: w + t1 + w]], []
    for i in range(0, len(y), hop // q):
        s = Y[w + i - w // 2: w + i + w // 2 + t1]
        a = s[:w]
        c = np.fft.irfft(np.conj(np.fft.rfft(a, 2048)) * np.fft.rfft(s, 2048))[: t1 + 1]
        cs = np.r_[0, np.cumsum(s * s)]
        lag = np.arange(t1 + 1)
        d = cs[w] + cs[lag + w] - cs[lag] - 2 * c
        cm = np.r_[1, d[1:] * lag[1:] / np.maximum(1e-12, np.cumsum(d[1:]))]
        z = np.where(cm[t0:t1] < 0.15)[0]
        t = t0 + (z[0] if len(z) else int(np.argmin(cm[t0:t1])))
        while t + 1 < t1 and cm[t + 1] < cm[t]:
            t += 1
        den = cm[t - 1] - 2 * cm[t] + cm[t + 1]
        out.append((r / (t + (0.5 * (cm[t - 1] - cm[t + 1]) / den if den > 1e-12 else 0)), cm[t], np.sqrt((a * a).mean())))
    return np.array(out)


def notes(lp):
    """[step, offset, duration in steps, MIDI note with decimals, strength, own envelope]."""
    x, sr, hop = lp["mono"], lp["sr"], 256
    T = lp["track"] = pitch_track(x, sr, hop)
    midi = 69 + 12 * np.log2(T[:, 0] / 440)
    e = envelope(x, sr, 12)[::hop][: len(midi)]
    slow = envelope(x, sr, 45)[::hop][: len(midi)]      # longer than one cycle of the lowest note
    lag = 6
    attack = (slow - np.roll(slow, lag)) > 0.2 * slow.max()
    ok = (T[:, 1] < 0.25) & (T[:, 2] > 0.07 * T[:, 2].max()) | (T[:, 1] < 0.5) & (T[:, 2] > 0.3 * T[:, 2].max())
    m = len(midi)
    # Starts at the clearest gap (or attack), so as not to split a note at the loop's seam.
    first = int(np.argmin(e))
    order = (first + np.arange(m)) % m
    segs, cur = [], []
    for i in order:
        cut = cur and (not ok[i] or abs(midi[i] - np.median(midi[cur[-6:]])) > 0.7
                       or (attack[i] and not attack[(i - 1) % m] and len(cur) > 16))
        if cut:
            segs.append(cur)
            cur = []
        if ok[i]:
            cur.append(i)
    segs.append(cur)
    step, out = len(x) / lp["steps"], []
    for s in segs:
        if len(s) * hop < 0.055 * sr:
            continue
        # The real attack: where the level rises most, near where the note begins to be heard.
        near = np.arange(s[0] - int(0.06 * sr / hop), s[0] + int(0.05 * sr / hop))
        rise = np.maximum(0, np.roll(e, -2) - np.roll(e, 2))[near % m]
        at = near[int(rise.argmax())] if rise.max() > 0.12 * e.max() else s[0]
        end = s[0] + len(s)
        if end - at < 6:
            continue
        s = [i % m for i in range(at, end)]
        start, n = at * hop - int(0.006 * sr), len(s) * hop
        pos = (start / step) % lp["steps"]
        out.append({"step": int(round(pos)) % lp["steps"], "off": pos - round(pos), "len": n / step, "midi": float(np.median(midi[s])),
                    "vel": float(e[s].max()), "start": start, "n": n, "env": e[s] / (e[s].max() + EPS)})
    return sorted(out, key=lambda h: h["step"] + h["off"])


HARMONICS, FRAME = 28, 0.01


def learn_bass(loops):
    """Strength of each harmonic by time since the attack, across all the song's notes."""
    grid = int(1.4 / FRAME)
    acc = []
    for lp in loops:
        x, sr = lp["mono"], lp["sr"]
        lp["notes"] = notes(lp)
        for h in lp["notes"]:
            n = min(h["n"], int(1.4 * sr))
            seg = around(x, h["start"], n) / (h["vel"] + EPS)
            f = 440 * 2 ** ((h["midi"] - 69) / 12)
            w = max(int(2.0 / f * sr), int(0.02 * sr))
            A = np.full((HARMONICS, grid), np.nan)
            at = np.arange(0, n, int(FRAME * sr))
            for j in range(HARMONICS):
                fj = f * (j + 1)
                if fj > 0.45 * sr:
                    break
                z = np.abs(smooth(seg * np.exp(-2j * np.pi * fj * np.arange(n) / sr), w)) * 2
                A[j, : len(at)] = z[at]
            acc.append(A)
    with np.errstate(all="ignore"):
        import warnings
        warnings.simplefilter("ignore")
        M = np.nanmedian(np.array(acc), 0)
    for j in range(HARMONICS):          # where there are no notes that long, the decay continues
        row = M[j]
        good = np.where(~np.isnan(row))[0]
        if not len(good):
            M[j] = 0
            continue
        last = good[-1]
        row[last + 1:] = row[last] * np.exp(-np.arange(1, grid - last) * FRAME / 0.5)
        M[j] = np.convolve(np.pad(row, 2, "edge"), np.ones(5) / 5, "valid")
    return M


# Bajo: tocar ------------------------------------------------------------------------------------------

def bass_note(h, M, sr, bright, rng, own_env):
    n = int(h["n"] + 0.03 * sr)
    t = np.arange(n) / sr
    f = 440 * 2 ** ((h["midi"] - 69) / 12)
    out = np.zeros(n)
    grid = np.arange(M.shape[1]) * FRAME
    for j in range(HARMONICS):
        fj = f * (j + 1) * np.sqrt(1 + 6e-5 * (j + 1) ** 2)      # string: the upper harmonics, a hair sharp
        if fj > 0.42 * sr:
            break
        out += np.interp(t, grid, M[j]) * (j + 1) ** bright * np.sin(2 * np.pi * fj * t + rng.uniform(0, 2 * np.pi))
    if own_env is not None:             # follows the measured dynamics of that note
        now = envelope(np.r_[out, np.zeros(len(out))], sr, 25)[:n]
        want = np.interp(np.arange(n), np.arange(len(own_env)) * 256 + 0.006 * sr, own_env)
        out *= np.clip(want / (now + 0.05 * now.max() + EPS), 0, 6)
    out *= np.sin(np.pi / 2 * np.minimum(1, t / 0.009)) * np.minimum(1, (n - np.arange(n)) / (0.03 * sr))
    return out / (envelope(np.r_[out, np.zeros(len(out))], sr, 12).max() + EPS) * h["vel"]


def play_bass(lp, ns, M, rng, bright):
    sr, n = lp["sr"], len(lp["mono"])
    out, step = np.zeros(n), n / lp["steps"]
    for h in ns:
        put(out, bass_note(h, M, sr, bright, rng, h.get("env")), (h["step"] + h["off"]) * step)
    return np.repeat(out[:, None], 2, 1)


def vary_bass(lp, loops, scale, tuning, version, rng):
    src = [dict(h, midi=round(h["midi"] - tuning) + tuning) for h in lp["notes"]]
    if version == "casi igual":
        return src
    steps, step = lp["steps"], len(lp["mono"]) / lp["steps"]
    lo, hi = min(h["midi"] for o in loops for h in o["notes"]) - 0.5, max(h["midi"] for o in loops for h in o["notes"]) + 0.5
    pool = [p for p in range(int(np.ceil(lo)), int(hi) + 1) if p % 12 in scale]
    near = lambda p, d: pool[int(np.clip(np.argmin([abs(q - p) for q in pool]) + d, 0, len(pool) - 1))] + tuning
    top = max(h["vel"] for h in src)
    if version == "parecida":
        out = []
        for i, h in enumerate(src):
            strong = h["step"] % 4 == 0 or h["len"] > 2.5 or i == 0
            r = rng.random()
            if not strong and r < 0.6:
                h["midi"] = near(h["midi"], int(rng.choice([-2, -1, 1, 2])))
            elif not strong and r < 0.75:
                continue
            h["vel"] *= rng.uniform(0.88, 1.1)
            h["env"] = None
            out.append(h)
            if h["len"] > 3 and rng.random() < 0.5:   # a passing note before the next one
                cut = 1.0
                h["len"] -= cut
                h["n"] = int(h["len"] * step)
                out.append({"step": int(h["step"] + round(h["len"])) % steps, "off": 0.0, "len": cut * 0.85, "n": int(0.85 * step),
                            "midi": near(h["midi"], int(rng.choice([-1, 1, 2]))), "vel": h["vel"] * 0.75})
        return out
    # Libre: rhythm drawn from the song's habit (how often each sixteenth is struck) and notes by
    # short steps in its scale; in each bar one of the song's long notes rules.
    prob = np.zeros(16)
    for o in loops:
        for h in o["notes"]:
            prob[h["step"] % 16] += 16 / o["steps"]
    prob = 0.75 * prob / len(loops) + 0.25 * prob.mean() / len(loops)
    weight = {}
    for o in loops:
        for h in o["notes"]:
            p = int(round(h["midi"] - tuning))
            weight[p] = weight.get(p, 0) + h["len"] * 16 / o["steps"]
    roots = sorted(weight, key=weight.get)[-3:]
    lens = [h["len"] for o in loops for h in o["notes"] if h["len"] < 8]
    want = len(src) * 16 / steps
    out = []
    for b in range(steps // 16):
        p = prob * want / prob.sum()
        on = np.where(rng.random(16) < np.minimum(0.95, p))[0].tolist()
        if 0 not in on and rng.random() < 0.7:
            on = [0] + on
        if not on:
            on = [0]
        cur = root = roots[-1] if b == 0 else int(rng.choice(roots))
        for i, s in enumerate(on):
            end = on[i + 1] if i + 1 < len(on) else 16
            if i and rng.random() < 0.75:
                cur = int(round(near(cur, int(rng.choice([-2, -1, 1, 2])) if abs(cur - root) < 8 else int(np.sign(root - cur))) - tuning))
            elif i:
                cur = root
            length = max(0.6, min(end - s - 0.1, float(rng.choice(lens)) * rng.uniform(0.85, 1.15)))
            out.append({"step": b * 16 + s, "off": float(rng.normal(0, 0.03)), "len": length, "n": int(length * step), "midi": cur + tuning,
                        "vel": top * (1.0 if s % 4 == 0 else rng.uniform(0.6, 0.9))})
    return out


# Comparar ---------------------------------------------------------------------------------------------

def grid(x, sr, steps):
    """Onsets per sixteenth in three bands."""
    out = []
    for lo, hi in LAYERS.values():
        e = envelope(band(x, sr, lo, hi), sr, 12)
        e = e[: len(e) // 64 * 64].reshape(-1, 64).mean(1)
        d = np.maximum(0, e - np.roll(e, 6))
        w = len(d) / steps
        v = np.array([d[np.arange(int((i - 0.4) * w), int((i + 0.6) * w)) % len(d)].max() for i in range(steps)])
        out.append((v - v.mean()) / (v.std() + EPS))
    return np.array(out)


def alike(a, b, sr, steps):
    """0-1: rhythm (onset correlation) and timbre (distance between spectra in 24 bands)."""
    rhythm = float(np.mean(grid(a, sr, steps) * grid(b, sr, steps)))
    d = 10 * (spectrum_shape(a, sr) - spectrum_shape(b, sr))
    return max(0, rhythm), float(np.exp(-np.sqrt((d ** 2).mean()) / 12))


def alike_bass(lp, y):
    """0-1: note (the same one at the same time, weighting the strong) and timbre."""
    a, b = lp["track"], pitch_track(y, lp["sr"])
    n = min(len(a), len(b))
    a, b = a[:n], b[:n]
    on = (a[:, 1] < 0.25) & (a[:, 2] > 0.07 * a[:, 2].max())
    same = (np.abs(12 * np.log2(a[:, 0] / b[:, 0])) < 0.5) & (b[:, 2] > 0.05 * b[:, 2].max())
    # Where the original is silent, being silent also counts.
    quiet = a[:, 2] < 0.05 * a[:, 2].max()
    hush = quiet & (b[:, 2] < 0.1 * b[:, 2].max())
    w = np.where(on, a[:, 2], 0) + quiet * a[:, 2].mean()
    d = 10 * (spectrum_shape(lp["mono"], lp["sr"]) - spectrum_shape(y, lp["sr"]))
    return float((w * ((on & same) | hush)).sum() / w.sum()), float(np.exp(-np.sqrt((d ** 2).mean()) / 12))


# All together ----------------------------------------------------------------------------------------

def match_level(y, ref):
    """The same volume as the original; if the peak overshoots, a soft limiter."""
    if y.shape == ref.shape and y.ndim == 2:     # each side as loud as in the original: it stays where it was
        y = y * np.sqrt((ref ** 2).mean(0) / ((y ** 2).mean(0) + EPS))
    else:
        y = y * np.sqrt((ref ** 2).mean() / ((y ** 2).mean() + EPS))
    over = np.abs(y).max()
    if over > 0.89:
        y = np.where(np.abs(y) > 0.6, np.sign(y) * (0.6 + 0.29 * np.tanh((np.abs(y) - 0.6) / 0.29)), y)
    return y


def read_loops(folder, word):
    out = []
    for p in sorted(folder.glob(f"*{word} *.wav"), key=lambda p: int(re.search(word + r" (\d+)", p.name)[1])):
        a, sr = load(p)
        bars = int(re.search(r"(\d+)c\.wav$", p.name)[1])
        out.append({"path": p, "audio": a, "mono": a.mean(1), "sr": sr, "steps": 16 * bars, "bands": {}, "hits": {}, "num": int(re.search(word + r" (\d+)", p.name)[1])})
    return out


G = {}      # what was measured, for the processes that play


def imitate(job):
    kind, num = job
    loops = G["drums"] if kind == "Batería" else G["bass"]
    lp = next(l for l in loops if l["num"] == num)
    rng = np.random.default_rng([G["seed"], num, len(kind)])
    report = []
    for version in VERSIONS:
        best = None
        for _ in range({"casi igual": 3, "parecida": 12, "libre": 12}[version]):
            if kind == "Batería":
                ev = vary_drums(lp, loops, version, rng)
                y = play_drums(lp, ev, G["layers"], rng, make_kit(G["layers"], version, rng))
                r, t = alike(lp["mono"], y.mean(1), lp["sr"], lp["steps"])
            else:
                ev = vary_bass(lp, loops, G["scale"], G["tuning"], version, rng)
                bright = {"casi igual": 0, "parecida": rng.uniform(-0.25, 0.15), "libre": rng.uniform(-0.5, 0.3)}[version]
                y = play_bass(lp, ev, G["M"], rng, bright)
                r, t = alike_bass(lp, y[:, 0])
            # What is sought in each version: the same, halfway or barely.
            score = -abs(r - {"casi igual": 1.0, "parecida": 0.68, "libre": 0.3}[version]) + 0.4 * t
            if best is None or score > best[0]:
                best = (score, y, r, t, ev)
        _, y, r, t, ev = best
        y = match_level(y, lp["audio"])
        name = f"{kind} {version} {G['stem']}.wav" if G.get("stem") else re.sub(rf".*{kind} {num}", f"{kind} {num} {version}", unicodedata.normalize("NFC", lp["path"].name))
        save(G["out"] / name, y, lp["sr"])
        n = sum(map(len, ev.values())) if kind == "Batería" else len(ev)
        report.append({"file": name, "original": lp["path"].name, "version": version, "ritmo o notas": round(r, 2), "timbre": round(t, 2),
                       "cuántos": n, "pico": round(float(np.abs(y).max()), 3)})
    return report


def write_sessions(source, song, out, base, report):
    """Two loops per session: scenes 1-4 (original, casi igual, parecida, libre) and 5-8 (same with another loop)."""
    d = json.loads(source.read_text(encoding="utf-8"))
    groups = {k: list(dict.fromkeys(r["original"] for r in report if f" {k} " in r["original"])) for k in ("Batería", "Bajo")}
    for part in range(0, max(map(len, groups.values())), 2):
        slots = []
        for t, k in enumerate(groups):
            for i, original in enumerate(groups[k][part: part + 2]):
                files = [song / original] + [out / r["file"] for r in report if r["original"] == original]
                slots += [{"track": t, "scene": i * 4 + j, "path": str(f), "kind": "loop", "autoPitch": False} for j, f in enumerate(files)]
        # Song accompaniment, equal in all scenes: each version is heard in its place.
        for t, k in enumerate(("Guitarra", "Resto", "Voz"), 2):
            f = next(iter(sorted(song.glob(f"*{k} 1 *.wav"))), None)
            if f:
                slots += [{"track": t, "scene": s, "path": str(f), "kind": "loop", "autoPitch": False} for s in range(8)]
        names = ["Batería", "Bajo", "Guitarra", "Resto", "Voz", "", "", ""]
        d["slots"], d["tracks"] = slots, [{"name": x or f"Pista {i + 1}", "volumeDb": -3.0, "mute": False, "solo": False} for i, x in enumerate(names)]
        n, letter = 1, "ABCD"[part // 2]
        while (target := source.parent / f"{base}-imitada {letter} (v{n}).json").exists():
            n += 1
        target.write_text(json.dumps({k: d[k] for k in ("bpm", "key", "quantum", "masterDb", "tracks", "slots")}, ensure_ascii=False, indent=2), encoding="utf-8")
        print("session:", target)


def write_variants(source, song, out, report):
    """Copy of the session, with the real loop and its clones in the same cell (in LoopGrid it's swapped with a click)."""
    d = json.loads(source.read_text(encoding="utf-8"))
    n = 0
    for s in d["slots"]:
        files = {r["version"]: out / r["file"] for r in report if unicodedata.normalize("NFC", r["original"]) == unicodedata.normalize("NFC", Path(s["path"]).name)}
        if files:
            s["variants"] = [{"label": "Real", "path": s["path"]}] + [{"label": v.capitalize(), "path": str(files[v])} for v in VERSIONS if v in files]
            n += 1
    if not n:
        raise SystemExit("no loop in that session has clones in that folder")
    base, v = re.sub(r" \(v\d+\)$", "", source.stem), 1
    while (target := source.parent / f"{base} (v{v}).json").exists():
        v += 1
    with open(target, "x", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=2)
    print(f"session: {target} · {n} cells with versions")


def clone_clip(clip, kind, bars, root, seed, seconds=None):
    """One clip of any origin, for the app's “Clone this clip”. In a song folder the sounds are learned from
    all its loops of that kind; anywhere else, from the clip alone. Last line of the output: JSON."""
    word = {"drums": "Batería", "bass": "Bajo"}[kind]
    clip = clip.expanduser().resolve()
    stem = unicodedata.normalize("NFC", clip.stem)
    song = re.search(rf"^(.*) {word} (\d+)\b.* (\d+)c$", stem)
    with tempfile.TemporaryDirectory() as tmp:
        loops = []
        if song:
            for p in sorted(clip.parent.glob("*.wav")):
                p = clip if p.samefile(clip) else p     # accents: the same name can come written in two ways
                m = re.search(rf"^(.*) {word} (\d+)\b.* (\d+)c$", unicodedata.normalize("NFC", p.stem))
                if m and m[1] == song[1]:
                    loops.append(loop_of(p, int(m[3]) if p != clip else bars, int(m[2]), tmp))
            rate = next(l["sr"] for l in loops if l["path"] == clip)
            loops = [l for l in loops if l["sr"] == rate]
        else:
            loops.append(loop_of(clip, bars, 1, tmp))
    for l in loops:     # a loop with a tail: only the whole bars
        if l["path"] == clip and seconds and round(seconds * l["sr"]) < len(l["mono"]) - 1:
            l["audio"] = l["audio"][: round(seconds * l["sr"])]
            l["mono"] = l["audio"].mean(1)
    num = next(l["num"] for l in loops if l["path"] == clip)
    if max(float(np.abs(l["mono"]).max()) for l in loops if l["path"] == clip) < 1e-3:
        raise SystemExit("the clip is silent")
    G.update(drums=[], bass=[], layers=None, M=None, tuning=0.0, scale=set(), seed=seed, stem=None if song else stem)
    if kind == "drums":
        G.update(drums=loops, layers=learn_drums(loops, np.random.default_rng(seed)))
        if not any(next(l for l in loops if l["num"] == num)["hits"].values()):
            raise SystemExit("no hits found in the clip")
    else:
        M = learn_bass(loops)
        if not next(l for l in loops if l["num"] == num)["notes"]:
            raise SystemExit("no clear notes found in the clip")
        loops = [l for l in loops if l["notes"]]
        tuning, scale = bass_scale(loops)
        G.update(bass=loops, M=M, tuning=tuning, scale=scale)
    root = root.expanduser()
    root.mkdir(parents=True, exist_ok=True)
    n = 1
    while True:
        out = root / f"{stem}_v{n}"
        try:
            out.mkdir()
            break
        except FileExistsError:
            n += 1
    G["out"] = out
    report = imitate((word, num))
    (out / "imitacion.json").write_text(json.dumps({"origen": clip.parent.name, "semilla": seed, "loops": report}, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"folder": str(out), "clones": [{"label": r["version"].capitalize(), "path": str(out / r["file"]),
                      "match": r["ritmo o notas"], "sound": r["timbre"]} for r in report]}, ensure_ascii=False))


def loop_of(p, bars, num, tmp):
    try:
        a, sr = load(p)
    except (wave.Error, SystemExit, EOFError):      # mp3, AIFF, float…: macOS converts it
        w = Path(tmp) / f"{num}.wav"
        subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI24", str(p), str(w)], check=True, capture_output=True)
        a, sr = load(w)
    return {"path": p, "audio": a, "mono": a.mean(1), "sr": sr, "steps": 16 * bars, "bands": {}, "hits": {}, "num": num}


def bass_scale(bass):
    every = np.array([h["midi"] for lp in bass for h in lp["notes"]])
    long = np.array([h["len"] for lp in bass for h in lp["notes"]])
    tuning = float(np.angle((long * np.exp(2j * np.pi * every)).sum()) / 2 / np.pi)
    count = np.zeros(12)
    for m, l in zip(every, long):
        count[int(round(m - tuning)) % 12] += l
    scale = {i for i in range(12) if count[i] > 0.02 * count.sum()}
    key = re.search(r" ([A-G][#b]?)(m?) \d+c\.wav$", bass[0]["path"].name)
    if key:         # and the five notes of the key's pentatonic
        tonic = ("C D EF G A B".index(key[1][0]) + {"#": 1, "b": -1}.get(key[1][1:], 0)) % 12
        scale |= {(tonic + i) % 12 for i in ((0, 3, 5, 7, 10) if key[2] else (0, 2, 4, 7, 9))}
    return tuning, scale


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("song", type=Path, help="song folder; with --kind, the clip")
    ap.add_argument("--kind", choices=["drums", "bass"], help="clone just one clip (what the app does)")
    ap.add_argument("--bars", type=int, default=4, help="with --kind: how many bars the clip lasts")
    ap.add_argument("--out", type=Path, help="folder where <song>-imitada_vN is created (by default, next to the song)")
    ap.add_argument("--baterias", default="1,2,3,5")
    ap.add_argument("--bajos", default="1,2,3,5")
    ap.add_argument("--sesion", type=Path, help="LoopGrid session of the song: makes others with the original and its versions side by side")
    ap.add_argument("--versiones", type=Path, help="LoopGrid session: makes a copy with the clones inside each cell (real ↔ clone with one click)")
    ap.add_argument("--de", type=Path, help="with --versiones: uses the clones already made in this folder, without playing them again")
    ap.add_argument("--semilla", type=int, default=1)
    ap.add_argument("--seconds", type=float, help="with --kind: how much of the file those bars are (all of it by default)")
    a = ap.parse_args()
    if a.kind:
        return clone_clip(a.song, a.kind, a.bars, a.out or Path("~/Music/LoopGrid/Clones"), a.semilla, a.seconds)
    if a.de:
        done = a.de.expanduser().resolve()
        return write_variants(a.versiones.expanduser(), a.song.expanduser(), done, json.loads((done / "imitacion.json").read_text(encoding="utf-8"))["loops"])
    song = a.song.expanduser().resolve()
    base = re.sub(r"_v\d+$", "", song.name)
    root = (a.out or song.parent).expanduser()
    n = 1
    while (root / f"{base}-imitada_v{n}").exists():
        n += 1
    out = root / f"{base}-imitada_v{n}"
    out.mkdir(parents=True)
    drums, bass = read_loops(song, "Batería"), read_loops(song, "Bajo")
    layers, M = learn_drums(drums, np.random.default_rng(a.semilla)), learn_bass(bass)
    tuning, scale = bass_scale(bass)
    jobs = [("Batería", l["num"]) for l in drums if str(l["num"]) in a.baterias.split(",")]
    jobs += [("Bajo", l["num"]) for l in bass if str(l["num"]) in a.bajos.split(",")]
    G.update(drums=drums, bass=bass, layers=layers, M=M, tuning=tuning, scale=scale, out=out, seed=a.semilla)
    with multiprocessing.get_context("fork").Pool(4) as pool:
        report = [r for rs in pool.map(imitate, jobs, chunksize=1) for r in rs]
    for r in report:
        print(f"{r['file']:44} {'notas' if ' Bajo ' in r['file'] else 'ritmo'} {r['ritmo o notas']:4.2f} · timbre {r['timbre']:4.2f} · {r['cuántos']}")
    names = "C C# D D# E F F# G G# A A# B".split()
    info = {"origen": song.name, "semilla": a.semilla, "afinación (cents)": round(tuning * 100, 1), "notas del bajo": [names[i] for i in sorted(scale)], "loops": report}
    (out / "imitacion.json").write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")
    if a.sesion:
        write_sessions(a.sesion.expanduser(), song, out, base, report)
    if a.versiones:
        write_variants(a.versiones.expanduser(), song, out, report)
    print("bass scale:", " ".join(info["notas del bajo"]), f"· tuning {tuning * 100:+.0f} cents")
    print(out)


if __name__ == "__main__":
    main()
