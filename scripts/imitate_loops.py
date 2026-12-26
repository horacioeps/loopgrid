#!/usr/bin/env python3
"""Prototipo: loops de batería y bajo parecidos a otros, sintetizados a partir de lo que se mide en ellos.

    python3 scripts/imitate_loops.py CARPETA_DE_LA_CANCION [--out DIR] [--semilla 1]

De cada loop se miden los golpes o las notas (dónde, cuánto y cuál) y, entre todos los de la canción, cómo
suena cada golpe (espectro y caída) o cada nota (fuerza de sus armónicos en el tiempo). Con eso se vuelve a
tocar desde cero, con senos y ruido: del audio original no se copia ni una muestra. Tres versiones de cada uno:

    casi igual   lo mismo, tocado con los sonidos calculados
    parecida     los golpes o notas fuertes en su sitio y lo demás cambiado; sonido algo distinto
    libre        otro ritmo y otras notas con el mismo aire (compás, densidad, escala, registro)

No pisa nada: carpeta nueva `<canción>-imitada_vN`. Solo necesita numpy.
"""
import argparse
import json
import multiprocessing
import re
import unicodedata
import wave
from pathlib import Path

import numpy as np

EPS = 1e-9
# Batería: tres capas por frecuencia, cada una con sus golpes. Así un bombo y un plato a la vez no se estorban.
LAYERS = {"grave": (20, 170), "medio": (170, 5000), "agudo": (5000, 18000)}
HIT = {"grave": 0.45, "medio": 0.32, "agudo": 0.22}      # segundos que se miden de cada golpe
KINDS = {"grave": 2, "medio": 4, "agudo": 3}             # sonidos distintos por capa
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
    """24 bits, estéreo."""
    v = np.clip(np.round(x * 8388607), -8388608, 8388607).astype("<i4")
    with open(path, "xb") as f, wave.open(f, "wb") as w:
        w.setnchannels(x.shape[1])
        w.setsampwidth(3)
        w.setframerate(sr)
        w.writeframes(v.reshape(-1, 1).view(np.uint8).reshape(-1, 4)[:, :3].tobytes())


def band(x, sr, lo, hi):
    """Filtro sin fase y circular: el loop sigue cerrando."""
    f = np.fft.rfftfreq(len(x), 1 / sr)
    g = lambda c, up: 0.5 * (1 + np.tanh(np.clip(np.log2(np.maximum(f, 1) / c) * (8 if up else -8), -20, 20)))
    return np.fft.irfft(np.fft.rfft(x) * g(lo, True) * g(hi, False), len(x))


def smooth(x, n):
    """Media móvil de n muestras, dos pasadas (ventana en triángulo); en los bordes, con lo que haya."""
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


# Batería: medir ---------------------------------------------------------------------------------------

def hits(x, sr, layer, steps):
    """Golpes de una capa: [paso, desvío en pasos, fuerza, muestra de inicio]."""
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
        # Una subida que no destaca sobre lo que ya sonaba es cola, no golpe.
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
    """Los sonidos de la canción, entre todos sus loops: espectro fino medio y caída por bandas."""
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
            # Los más limpios (los que más se apagan) mandan: menos cola de otros golpes.
            tail = [np.sqrt((segs[i][n // 2:] ** 2).mean()) / (np.sqrt((segs[i][: n // 4] ** 2).mean()) + EPS) for i in m]
            best = m[np.argsort(tail)[: max(2, int(np.ceil(len(m) * 0.6)))]]
            voices.append(measure_voice(segs[best], [all_hits[i][1]["vel"] for i in best], sr, name))
        layers[name] = voices
    return layers


def typical(envs, sr):
    """Caída típica: la mediana en el ataque y, luego, lo más bajo (lo demás son otros golpes que vienen)."""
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
        # Un seno que baja: la frecuencia sale de los cruces por cero, golpe a golpe.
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
    # Caída propia de cada banda.
    edges = np.geomspace(lo, hi, 9 if name == "medio" else 5)
    v["edges"] = edges
    v["envs"] = [typical([envelope(band(np.pad(s, (0, n)), sr, a, b), sr, 5)[:n] for s in S], sr) for a, b in zip(edges[:-1], edges[1:])]
    return v


# Batería: tocar ---------------------------------------------------------------------------------------

def drum_voice(v, sr, name, rng, tune=1.0, decay=1.0):
    """Un golpe nuevo cada vez: el ruido sale distinto, como cuando toca alguien."""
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
            key = (name, h["kind"], i % 3)      # tres tomas de cada sonido, por turnos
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
            # Libre: cada tiempo sale de otro compás de la canción, a menudo de dos (graves de uno, agudos de otro).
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
                            if rng.random() < 0.6:      # se mueve una semicorchea
                                h["step"] = (h["step"] + rng.choice([-1, 1])) % lp["steps"]
                            else:
                                continue                # o se calla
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
    for name, hs in out.items():     # dos golpes iguales en el mismo sitio: se queda el fuerte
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
    """YIN a un cuarto de la frecuencia; circular. Columnas: Hz, aperiodicidad, nivel."""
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
    """[paso, desvío, duración en pasos, nota MIDI con decimales, fuerza, envolvente propia]."""
    x, sr, hop = lp["mono"], lp["sr"], 256
    T = lp["track"] = pitch_track(x, sr, hop)
    midi = 69 + 12 * np.log2(T[:, 0] / 440)
    e = envelope(x, sr, 12)[::hop][: len(midi)]
    slow = envelope(x, sr, 45)[::hop][: len(midi)]      # más larga que un ciclo de la nota más grave
    lag = 6
    attack = (slow - np.roll(slow, lag)) > 0.2 * slow.max()
    ok = (T[:, 1] < 0.25) & (T[:, 2] > 0.07 * T[:, 2].max()) | (T[:, 1] < 0.5) & (T[:, 2] > 0.3 * T[:, 2].max())
    m = len(midi)
    # Se empieza en el hueco (o el ataque) más claro, para no partir una nota en la costura del loop.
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
        # El ataque de verdad: donde más sube el nivel, cerca de donde se empieza a oír la nota.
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
    """Fuerza de cada armónico según el tiempo desde el ataque, entre todas las notas de la canción."""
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
    for j in range(HARMONICS):          # donde no hay notas tan largas, sigue la caída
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
        fj = f * (j + 1) * np.sqrt(1 + 6e-5 * (j + 1) ** 2)      # cuerda: los armónicos altos, un pelo agudos
        if fj > 0.42 * sr:
            break
        out += np.interp(t, grid, M[j]) * (j + 1) ** bright * np.sin(2 * np.pi * fj * t + rng.uniform(0, 2 * np.pi))
    if own_env is not None:             # sigue la dinámica medida de esa nota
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
            if h["len"] > 3 and rng.random() < 0.5:   # una nota de paso antes de la siguiente
                cut = 1.0
                h["len"] -= cut
                h["n"] = int(h["len"] * step)
                out.append({"step": int(h["step"] + round(h["len"])) % steps, "off": 0.0, "len": cut * 0.85, "n": int(0.85 * step),
                            "midi": near(h["midi"], int(rng.choice([-1, 1, 2]))), "vel": h["vel"] * 0.75})
        return out
    # Libre: ritmo sorteado con la costumbre de la canción (cuánto se ataca en cada semicorchea) y notas por
    # pasos cortos en su escala; en cada compás manda una de las notas largas de la canción.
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
    """Ataques por semicorchea en tres bandas."""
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
    """0-1: ritmo (correlación de ataques) y timbre (distancia entre espectros en 24 bandas)."""
    rhythm = float(np.mean(grid(a, sr, steps) * grid(b, sr, steps)))
    d = 10 * (spectrum_shape(a, sr) - spectrum_shape(b, sr))
    return max(0, rhythm), float(np.exp(-np.sqrt((d ** 2).mean()) / 12))


def alike_bass(lp, y):
    """0-1: nota (a la vez la misma, pesando lo fuerte) y timbre."""
    a, b = lp["track"], pitch_track(y, lp["sr"])
    n = min(len(a), len(b))
    a, b = a[:n], b[:n]
    on = (a[:, 1] < 0.25) & (a[:, 2] > 0.07 * a[:, 2].max())
    same = (np.abs(12 * np.log2(a[:, 0] / b[:, 0])) < 0.5) & (b[:, 2] > 0.05 * b[:, 2].max())
    # Donde el original calla, callar también cuenta.
    quiet = a[:, 2] < 0.05 * a[:, 2].max()
    hush = quiet & (b[:, 2] < 0.1 * b[:, 2].max())
    w = np.where(on, a[:, 2], 0) + quiet * a[:, 2].mean()
    d = 10 * (spectrum_shape(lp["mono"], lp["sr"]) - spectrum_shape(y, lp["sr"]))
    return float((w * ((on & same) | hush)).sum() / w.sum()), float(np.exp(-np.sqrt((d ** 2).mean()) / 12))


# Todo junto -------------------------------------------------------------------------------------------

def match_level(y, ref):
    """El mismo volumen que el original; si el pico se pasa, un limitador suave."""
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


G = {}      # lo medido, para los procesos que tocan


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
            # Lo que se busca en cada versión: lo mismo, a medias o apenas.
            score = -abs(r - {"casi igual": 1.0, "parecida": 0.68, "libre": 0.3}[version]) + 0.4 * t
            if best is None or score > best[0]:
                best = (score, y, r, t, ev)
        _, y, r, t, ev = best
        y = match_level(y, lp["audio"])
        name = re.sub(rf".*{kind} {num}", f"{kind} {num} {version}", lp["path"].name)
        save(G["out"] / name, y, lp["sr"])
        n = sum(map(len, ev.values())) if kind == "Batería" else len(ev)
        report.append({"file": name, "original": lp["path"].name, "version": version, "ritmo o notas": round(r, 2), "timbre": round(t, 2),
                       "cuántos": n, "pico": round(float(np.abs(y).max()), 3)})
    return report


def write_sessions(source, song, out, base, report):
    """Dos loops por sesión: escenas 1-4 (original, casi igual, parecida, libre) y 5-8 (lo mismo con otro loop)."""
    d = json.loads(source.read_text(encoding="utf-8"))
    groups = {k: list(dict.fromkeys(r["original"] for r in report if f" {k} " in r["original"])) for k in ("Batería", "Bajo")}
    for part in range(0, max(map(len, groups.values())), 2):
        slots = []
        for t, k in enumerate(groups):
            for i, original in enumerate(groups[k][part: part + 2]):
                files = [song / original] + [out / r["file"] for r in report if r["original"] == original]
                slots += [{"track": t, "scene": i * 4 + j, "path": str(f), "kind": "loop", "autoPitch": False} for j, f in enumerate(files)]
        # Acompañamiento de la canción, igual en todas las escenas: se oye cada versión en su sitio.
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
        print("sesión:", target)


def write_variants(source, song, out, report):
    """Copia de la sesión, con el loop real y sus imitaciones en la misma casilla (en LoopGrid se cambia con un clic)."""
    d = json.loads(source.read_text(encoding="utf-8"))
    n = 0
    for s in d["slots"]:
        files = {r["version"]: out / r["file"] for r in report if unicodedata.normalize("NFC", r["original"]) == unicodedata.normalize("NFC", Path(s["path"]).name)}
        if files:
            s["variants"] = [{"label": "Real", "path": s["path"]}] + [{"label": v.capitalize(), "path": str(files[v])} for v in VERSIONS if v in files]
            n += 1
    if not n:
        raise SystemExit("ningún loop de esa sesión tiene imitaciones en esa carpeta")
    base, v = re.sub(r" \(v\d+\)$", "", source.stem), 1
    while (target := source.parent / f"{base} (v{v}).json").exists():
        v += 1
    with open(target, "x", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=2)
    print(f"sesión: {target} · {n} casillas con versiones")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("song", type=Path)
    ap.add_argument("--out", type=Path, help="carpeta donde se crea <canción>-imitada_vN (por defecto, junto a la canción)")
    ap.add_argument("--baterias", default="1,2,3,5")
    ap.add_argument("--bajos", default="1,2,3,5")
    ap.add_argument("--sesion", type=Path, help="sesión de LoopGrid de la canción: hace otras con el original y sus versiones al lado")
    ap.add_argument("--versiones", type=Path, help="sesión de LoopGrid: hace otra igual, con las imitaciones dentro de cada casilla (real ↔ imitado con un clic)")
    ap.add_argument("--de", type=Path, help="con --versiones: usa las imitaciones ya hechas de esta carpeta, sin volver a tocarlas")
    ap.add_argument("--semilla", type=int, default=1)
    a = ap.parse_args()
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
    every = np.array([h["midi"] for lp in bass for h in lp["notes"]])
    long = np.array([h["len"] for lp in bass for h in lp["notes"]])
    tuning = float(np.angle((long * np.exp(2j * np.pi * every)).sum()) / 2 / np.pi)
    count = np.zeros(12)
    for m, l in zip(every, long):
        count[int(round(m - tuning)) % 12] += l
    scale = {i for i in range(12) if count[i] > 0.02 * count.sum()}
    key = re.search(r" ([A-G][#b]?)(m?) \d+c\.wav$", bass[0]["path"].name)
    if key:         # y las cinco notas de la pentatónica del tono
        tonic = ("C D EF G A B".index(key[1][0]) + {"#": 1, "b": -1}.get(key[1][1:], 0)) % 12
        scale |= {(tonic + i) % 12 for i in ((0, 3, 5, 7, 10) if key[2] else (0, 2, 4, 7, 9))}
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
    print("escala del bajo:", " ".join(info["notas del bajo"]), f"· afinación {tuning * 100:+.0f} cents")
    print(out)


if __name__ == "__main__":
    main()
