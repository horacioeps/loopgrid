#!/usr/bin/env python3
"""Bancos de batería para la página PADS de LoopGrid, sacados de los Drum Racks de Ableton Live.

Lee los .adg (XML con gzip) de la Core Library, los Factory Packs y la User Library, toma los
16 pads visibles del Drum Rack (notas 36-51, C1-D#2, de abajo a la izquierda hacia arriba) y,
de cada pad, el primer sample que suena con su recorte (inicio y fin del Simpler) y su grupo de
choke. Copia los samples a ~/Music/LoopGrid/Kits/<banco>/ y escribe kit.json:

    {"name": "808 Core Kit", "source": "Core Library/…/808 Core Kit.adg",
     "pads": [{"name": "Bass Drum", "file": "00 Kick 808 Tone1.wav", "choke": 0}, null, …]}

16 pads, el 0 es la nota 36. Opcionales por pad: start/end (fotogramas del fichero, Simpler),
startFrac/lenFrac (fracción del fichero, Drum Sampler), semis (transposición) y gain (lineal).

Los pads sin sample (sintes, Max for Live) quedan vacíos; un rack con menos de 8 pads con
sample no se importa. Solo biblioteca estándar.

    python3 kits_from_ableton.py                 # la selección de serie (cabe en el iPad)
    python3 kits_from_ableton.py --all           # todos los Drum Racks que encuentre
    python3 kits_from_ableton.py --list          # solo enseñar lo que hay
    python3 kits_from_ableton.py --match 909 --match "Boom Bap"
"""
from __future__ import annotations

import argparse
import gzip
import json
import os
import re
import shutil
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

HOME = Path.home()
CORE = Path("/Applications/Ableton Live 12 Suite.app/Contents/App-Resources/Core Library")
PACKS = HOME / "Music/Ableton/Factory Packs"
USER = HOME / "Music/Ableton/User Library"
OUT = HOME / "Music/LoopGrid/Kits"
AUDIO = (".wav", ".aif", ".aiff", ".flac", ".mp3")

# La selección de serie: cajas de ritmos clásicas y kits variados que suenan bien tocados a mano.
# Un nombre aquí es el del .adg sin extensión. Unos 30 bancos, ~150 MB: se copian al iPad.
DEFAULT = [
    # Cajas de ritmos (Core Library › Drum Machines)
    "808 Core Kit", "909 Core Kit", "707 Core Kit", "606 Core Kit", "505 Core Kit",
    "DMX Core Kit", "C78 Core Kit", "LD Core Kit", "ER Core Kit",
    # Electrónica
    "Chicago Kit", "Garage Kit", "Late Nite Kit", "AG Techno Kit", "Dancehall 80s Kit",
    "Planet Kit", "Kinky Kit",
    # Sampleados, hip hop y breaks (Sliced Break: un break troceado en 16 pads)
    "Boom Bap Kit", "Strutter Kit", "That Feel Kit", "Crystal Clear Kit", "Sliced Break", "DECAP DTK 1 Kit",
    "Taka Vibe Kit", "Golden Kit", "Heritage Kit", "Four AM Kit",
    # Acústicos y percusión
    "Dry Session Kit", "Gen Purpose Kit", "Plymouth Kit", "Percussion Core Kit", "Perc Kitchen Kit",
]


def find_racks() -> list[tuple[Path, Path, str]]:
    """(adg, raíz de la librería para las rutas relativas, etiqueta del origen)."""
    found = []
    core_racks = CORE / "Racks/Drum Racks"
    if core_racks.exists():
        for p in sorted(core_racks.rglob("*.adg")):
            found.append((p, CORE, "Core Library"))
    if PACKS.exists():
        for pack in sorted(PACKS.iterdir()):
            if not pack.is_dir():
                continue
            for p in sorted(pack.rglob("*.adg")):
                if "Drum Rack" in str(p) or p.stem.endswith("Kit"):
                    found.append((p, pack, pack.name))
    if USER.exists():
        for p in sorted(USER.rglob("*.adg")):
            if "Drum Rack" in str(p):
                found.append((p, USER, "User Library"))
    return found


def file_ref(ref: ET.Element) -> tuple[str, str]:
    """Ruta relativa y absoluta de un FileRef, en el formato de Live 10-12 o en el antiguo
    (RelativePathElement por carpeta y el nombre aparte)."""
    rp = ref.find("RelativePath")
    rel = ""
    if rp is not None:
        rel = rp.get("Value", "")
        if not rel:
            dirs = [e.get("Dir", "") for e in rp.findall("RelativePathElement")]
            name = ref.find("Name").get("Value", "") if ref.find("Name") is not None else ""
            rel = "/".join(dirs + [name]) if name else ""
    absp = ref.find("Path").get("Value", "") if ref.find("Path") is not None else ""
    return rel, absp


def manual(e: ET.Element | None, tag: str, default: float = 0.0) -> float:
    """Valor de un parámetro de dispositivo: <Tag><Manual Value=…/></Tag> o <Tag Value=…/>."""
    if e is None:
        return default
    t = e.find(tag)
    if t is None:
        return default
    m = t.find("Manual")
    v = (m if m is not None else t).get("Value")
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def first_sample(branch: ET.Element) -> dict | None:
    """El primer sample del pad: rutas, recorte y, si el dispositivo lo dice, transposición y ganancia."""
    # Simpler / Sampler: cada zona lleva su recorte en fotogramas.
    for part in branch.iter("MultiSamplePart"):
        ref = part.find("SampleRef/FileRef")
        if ref is None:
            continue
        rel, absp = file_ref(ref)
        if rel.lower().endswith(AUDIO) or absp.lower().endswith(AUDIO):
            return {"rel": rel, "abs": absp, "start": int(manual(part, "SampleStart")),
                    "end": int(manual(part, "SampleEnd")), "semis": 0, "gain": 1.0, "startFrac": 0.0, "lenFrac": 1.0}
    # Drum Sampler (Live 12): un sample por pad, recorte en fracción del fichero.
    for cell in branch.iter("DrumCell"):
        ref = cell.find("UserSample/Value/SampleRef/FileRef")
        if ref is None:
            continue
        rel, absp = file_ref(ref)
        if rel.lower().endswith(AUDIO) or absp.lower().endswith(AUDIO):
            return {"rel": rel, "abs": absp, "start": 0, "end": 0,
                    "semis": int(round(manual(cell, "Voice_Transpose"))),
                    "gain": manual(cell, "Voice_Gain", 1.0),
                    "startFrac": manual(cell, "Voice_PlaybackStart", 0.0),
                    "lenFrac": manual(cell, "Voice_PlaybackLength", 1.0)}
    return None


def resolve(rel: str, absp: str, root: Path, rack: Path) -> Path | None:
    for cand in (root / rel if rel else None, Path(absp) if absp else None):
        if cand and cand.exists():
            return cand
    # Último recurso: el mismo nombre dentro de la librería del rack.
    name = Path(rel or absp).name
    if name:
        for base in (root / "Samples", root):
            if base.exists():
                hit = next(base.rglob(name), None)
                if hit:
                    return hit
    return None


def decodable(path: Path) -> bool:
    """Los samples de algunos packs van en AIFC con el códec propio de Ableton ('able'):
    solo Live los abre. Esos pads se saltan."""
    try:
        head = path.open("rb").read(4096)
    except OSError:
        return False
    return not (head[8:12] == b"AIFC" and b"able" in head)


def pad_name(branch: ET.Element, sample: Path) -> str:
    for tag in ("UserName", "Name"):
        for e in branch.iter(tag):
            v = (e.get("Value") or "").strip()
            if v and not v.lower().endswith(AUDIO):
                return v
    return sample.stem


def parse(adg: Path, root: Path) -> list[dict | None]:
    tree = ET.parse(gzip.open(adg))
    pads: list[dict | None] = [None] * 16
    for branch in tree.getroot().iter("DrumBranchPreset"):
        zs = branch.find("ZoneSettings")
        if zs is None or zs.find("ReceivingNote") is None:
            continue
        # Ableton guarda la nota al revés: 128 - nota MIDI (92 = C1 = 36).
        note = 128 - int(zs.find("ReceivingNote").get("Value"))
        if not 36 <= note <= 51 or pads[note - 36] is not None:
            continue
        s = first_sample(branch)
        if not s:
            continue
        path = resolve(s["rel"], s["abs"], root, adg)
        if not path or not decodable(path):
            continue
        choke = int(zs.find("ChokeGroup").get("Value", "0")) if zs.find("ChokeGroup") is not None else 0
        pads[note - 36] = {"name": pad_name(branch, path), "src": str(path), "choke": choke,
                           "start": s["start"], "end": s["end"], "semis": s["semis"], "gain": round(s["gain"], 4),
                           "startFrac": round(s["startFrac"], 5), "lenFrac": round(s["lenFrac"], 5)}
    return pads


def safe(name: str) -> str:
    return re.sub(r'[/:\\]', "-", name).strip()


def write_kit(adg: Path, root: Path, label: str, pads: list[dict | None]) -> int:
    name = adg.stem
    folder = OUT / safe(name)
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    out_pads = []
    size = 0
    copied: dict[str, str] = {}  # un break troceado en 16 pads es un solo fichero: se copia una vez
    for i, p in enumerate(pads):
        if p is None:
            out_pads.append(None)
            continue
        src = Path(p["src"])
        dest = copied.get(str(src))
        if dest is None:
            dest = f"{i:02d} {safe(src.name)}"
            shutil.copy2(src, folder / dest)
            size += (folder / dest).stat().st_size
            copied[str(src)] = dest
        pad = {"name": p["name"], "file": dest, "choke": p["choke"]}
        # Solo lo que no es lo de serie: el JSON se lee mejor.
        for k, default in (("start", 0), ("end", 0), ("semis", 0), ("gain", 1.0), ("startFrac", 0.0), ("lenFrac", 1.0)):
            if p[k] != default:
                pad[k] = p[k]
        out_pads.append(pad)
    rel = os.path.relpath(adg, root.parent)
    kit = {"name": name, "source": rel, "pads": out_pads}
    (folder / "kit.json").write_text(json.dumps(kit, ensure_ascii=False, indent=1))
    return size


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--all", action="store_true", help="todos los Drum Racks, no solo la selección")
    ap.add_argument("--match", action="append", default=[], help="solo los que contengan este texto")
    ap.add_argument("--list", action="store_true", help="no copiar nada: enseñar lo que hay")
    args = ap.parse_args()

    racks = find_racks()
    if args.match:
        racks = [r for r in racks if any(m.lower() in r[0].stem.lower() for m in args.match)]
    elif not args.all:
        wanted = {n.lower() for n in DEFAULT}
        racks = [r for r in racks if r[0].stem.lower() in wanted]
    seen: set[str] = set()
    total = kits = 0
    for adg, root, label in racks:
        if adg.stem in seen:
            continue
        try:
            pads = parse(adg, root)
        except Exception as e:  # rack raro o roto: se salta
            print(f"  ✗ {adg.stem}: {e}", file=sys.stderr)
            continue
        n = sum(p is not None for p in pads)
        if n < 8:
            print(f"  · {adg.stem} ({label}): {n} pads con sample, se salta")
            continue
        seen.add(adg.stem)
        if args.list:
            print(f"  {adg.stem} ({label}): {n} pads")
            continue
        size = write_kit(adg, root, label, pads)
        total += size
        kits += 1
        print(f"  ✓ {adg.stem} ({label}): {n} pads, {size / 1e6:.1f} MB")
    if not args.list:
        print(f"{kits} bancos, {total / 1e6:.0f} MB → {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
