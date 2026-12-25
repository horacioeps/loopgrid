#!/usr/bin/env python3
"""Sesión de LoopGrid → Live Set (.als) con la vista Session montada igual.

    python3 loopgrid_to_als.py export.json "~/Music/LoopGrid/Ableton/Mi sesión"

`export.json` lo escribe LoopGrid (botón "Exportar a Ableton Live" o
`LoopGrid export-als`): pistas, escenas y, por clip, el sample ORIGINAL con lo que
LoopGrid midió de él (tempo, longitud en tiempos, transposición).

Va el audio original, no el que LoopGrid ha estirado: el ajuste lo hace Live con sus
marcadores de warp y su Transpose, así que en Live se puede seguir cambiando todo y
con su motor de estirado. Solo usa la biblioteca estándar: corre con el python3 del
sistema, sin entornos.

Cada exportación es una versión nueva (`Nombre_v1.als`, `_v2`...) dentro de la misma
carpeta de proyecto; nunca se sobrescribe una anterior. Los samples se copian a
`Samples/Imported/` del proyecto, así el set no depende de dónde estaban.
"""

import json
import re
import shutil
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from als import AlsBuilder, _set, _num, db_to_fader  # noqa: E402

# Live: 0 Beats, 1 Tones, 2 Texture, 3 Re-Pitch, 4 Complex, 6 Complex Pro.
WARP_BEATS = 0
WARP_COMPLEX = 4
# Escala del set (Live 12): Root es la nota (Do = 0) y Name el índice de escala.
# Comprobado en sets reales: "C Minor Splice piao" guarda Root=0, Name=1.
SCALE_MAJOR, SCALE_MINOR = 0, 1

# Una columna de la paleta de Live por pista (ver als.PALETTE_COLS).
TRACK_COLUMNS = [0, 2, 4, 5, 7, 9, 11, 12]


class LoopGridAls(AlsBuilder):
    """AlsBuilder con samples en cualquier formato, warp de verdad y Transpose por clip."""

    def _fill_clip(self, clip, name, wav, start_beats, length_beats, warp, loop=False, loop_beats=None):
        spec = self._current
        sample = Path(spec["projectPath"])
        beats = float(spec["beats"])
        clip.set("Time", _num(start_beats))
        self._set_fades(clip)
        _set(clip, "CurrentStart", 0.0)
        _set(clip, "CurrentEnd", beats)
        _set(clip, "Name", name)

        is_loop = spec["kind"] == "loop"
        _set(clip, "Loop/LoopStart", 0)
        _set(clip, "Loop/LoopEnd", beats)
        _set(clip, "Loop/StartRelative", 0)
        _set(clip, "Loop/LoopOn", "true" if is_loop else "false")
        _set(clip, "Loop/OutMarker", beats)
        _set(clip, "Loop/HiddenLoopStart", 0)
        _set(clip, "Loop/HiddenLoopEnd", beats)

        rel = sample.resolve().relative_to(self.project_dir)
        _set(clip, "SampleRef/FileRef/RelativePathType", 1)
        _set(clip, "SampleRef/FileRef/RelativePath", str(rel))
        _set(clip, "SampleRef/FileRef/Path", str(sample.resolve()))
        _set(clip, "SampleRef/FileRef/Type", 2)
        _set(clip, "SampleRef/FileRef/LivePackName", "")
        _set(clip, "SampleRef/FileRef/LivePackId", "")
        _set(clip, "SampleRef/FileRef/OriginalFileSize", sample.stat().st_size)
        _set(clip, "SampleRef/FileRef/OriginalCrc", 0)
        _set(clip, "SampleRef/LastModDate", int(sample.stat().st_mtime))
        _set(clip, "SampleRef/DefaultDuration", int(spec["fileFrames"]))
        _set(clip, "SampleRef/DefaultSampleRate", int(spec["fileRate"]))

        # Siempre con warp: es lo que hace que el clip siga el tempo del set. A los golpes
        # sueltos se les pone su duración real en tiempos, así suenan a su velocidad.
        _set(clip, "IsWarped", "true")
        _set(clip, "WarpMode", WARP_BEATS if spec.get("percussive") else WARP_COMPLEX)
        _set(clip, "MarkersGenerated", "false")
        _set(clip, "IsSongTempoLeader", "false")
        cents = float(spec["cents"])
        coarse = int(round(cents / 100))
        _set(clip, "PitchCoarse", coarse)
        _set(clip, "PitchFine", float(round(cents - 100 * coarse, 3)))

        # Dos marcadores: el principio y el final del tramo que LoopGrid usa (un loop con
        # cola se recorta a tiempos enteros). Live interpola en medio: así el original
        # suena exactamente a su tempo medido, estirado al del set.
        markers = clip.find("WarpMarkers")
        for m in list(markers):
            markers.remove(m)
        ET.SubElement(markers, "WarpMarker", {"Id": "1", "SecTime": "0", "BeatTime": "0"})
        ET.SubElement(markers, "WarpMarker", {"Id": "2", "SecTime": f"{float(spec['sourceSeconds']):.9f}",
                                              "BeatTime": f"{beats:.9f}"})

    def add_session_track(self, name, clips_by_scene, column, volume_db, muted):
        """Una pista solo de Session: el Arrangement queda vacío."""
        session = {}
        for scene, spec in clips_by_scene.items():
            session[scene] = {"wav": spec["projectPath"], "length_beats": float(spec["beats"]),
                              "name": spec["clipName"], "color": clip_color_for(column, scene), "_spec": spec}
        track = self.add_audio_track(name, [], color=column, muted=muted, warp=True,
                                     volume=db_to_fader(volume_db), session=session)
        return track

    def _fill_slots(self, track, proto_clip, session, name, warp):
        """Como el de AlsBuilder, pero cada clip lleva su ficha de LoopGrid (`_spec`)."""
        from copy import deepcopy
        from als import SLOT_LISTS
        for path in SLOT_LISTS:
            slots = track.find(path)
            if slots is None:
                continue
            proto = slots.find("ClipSlot")
            if proto is None:
                proto = self.proto_slot
            main = path.endswith("MainSequencer/ClipSlotList")
            for s in list(slots):
                slots.remove(s)
            for i in range(self.n_scenes):
                slot = deepcopy(proto)
                slot.set("Id", str(i))
                spec = session.get(i) if main else None
                if spec:
                    clip = deepcopy(proto_clip)
                    clip.set("Id", str(i))
                    self._current = spec["_spec"]
                    self._fill_clip(clip, spec["name"], spec["wav"], 0, spec["length_beats"], warp, loop=True)
                    _set(clip, "Color", spec["color"])
                    slot.find("ClipSlot/Value").append(clip)
                slots.append(slot)


def clip_color_for(column, scene):
    rows = [0, 3, 1, 4, 2]
    return rows[scene % 5] * 14 + column


def next_version(project_dir, name):
    used = [int(m.group(1)) for p in project_dir.glob(f"{name}_v*.als")
            if (m := re.match(rf"{re.escape(name)}_v(\d+)\.als$", p.name))]
    return max(used, default=0) + 1


def main():
    spec_path, out_dir = Path(sys.argv[1]), Path(sys.argv[2]).expanduser()
    spec = json.loads(spec_path.read_text())
    name = spec["name"]
    project = out_dir if out_dir.name.endswith(" Project") else out_dir / f"{name} Project"
    samples = project / "Samples" / "Imported"
    samples.mkdir(parents=True, exist_ok=True)

    # Copia de cada sample original una sola vez (mismo fichero, misma copia).
    copied = {}
    for c in spec["clips"]:
        src = Path(c["path"])
        if src not in copied:
            dst = samples / src.name
            n = 2
            while dst.exists() and dst.stat().st_size != src.stat().st_size:
                dst = samples / f"{src.stem} ({n}){src.suffix}"
                n += 1
            if not dst.exists():
                shutil.copy2(src, dst)
            copied[src] = dst
        c["projectPath"] = str(copied[src])
        c["clipName"] = c.get("name") or src.stem

    builder = LoopGridAls(spec["bpm"], project)
    builder.set_scenes([s for s in spec["sceneNames"]])
    key = spec["key"]
    _set(builder.live_set, "ScaleInformation/Root", int(key["tonic"]))
    _set(builder.live_set, "ScaleInformation/Name", SCALE_MINOR if key["mode"] == "minor" else SCALE_MAJOR)
    _set(builder.live_set, "InKey", "true")

    for t, track in enumerate(spec["tracks"]):
        clips = {c["scene"]: c for c in spec["clips"] if c["track"] == t}
        builder.add_session_track(track["name"], clips, TRACK_COLUMNS[t % len(TRACK_COLUMNS)],
                                  track["volumeDb"], track["mute"])

    version = next_version(project, name)
    out = builder.save(project / f"{name}_v{version}.als")
    print(json.dumps({"als": str(out), "project": str(project), "clips": len(spec["clips"]),
                      "samples": len(copied), "version": version}))


if __name__ == "__main__":
    main()
