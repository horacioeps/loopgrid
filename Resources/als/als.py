#!/usr/bin/env python3
"""Generator of Live Sets (.als) with audio tracks.

An .als is XML compressed with gzip. The schema isn't documented and changes between
versions, so we don't write it by hand: we clone the template track and the template
clip from `template/mashup-template.xml` (distilled from a real set by
build_template.py) and only rewrite what matters to us.

Delicate points, in case this breaks with a future version of Live:

  - Samples are referenced with RelativePathType=1 (relative to the project
    folder) + absolute Path. Live tries the relative one and falls back to the absolute.
  - The "pointee" ids (AutomationTarget, ModulationTarget, Pointee) live in a
    global space. Cloning a track would duplicate them, so they are all renumbered
    at the end and NextPointeeId is updated.
  - The stems are already rendered at the target tempo, so the warp is the identity:
    two markers, (0s, 0 beats) and (dur_s, dur_beats). Live stretches them at 1:1.
"""

import gzip
import math
import xml.etree.ElementTree as ET
from copy import deepcopy
from pathlib import Path

TEMPLATE = Path(__file__).parent / "template" / "mashup-template.xml"
ARR_EVENTS = "DeviceChain/MainSequencer/Sample/ArrangerAutomation/Events"

# CAREFUL: each track has TWO slot lists, not one. The MainSequencer's is the one you
# see in Session; the FreezeSequencer's is the shadow Live uses when freezing tracks.
# Both must have EXACTLY as many slots as there are scenes in the set.
# Checked on 60 real Live 12 sets: not a single one breaks it. It's the same
# trap as the orphan sends —parallel lists that must be kept in step— and it is
# invisible as long as the number of scenes isn't touched: the template has 8 and 8.
SLOT_LISTS = ("DeviceChain/MainSequencer/ClipSlotList",
              "DeviceChain/FreezeSequencer/ClipSlotList")

# Ids that share the global "pointee" space and must be renumbered when cloning.
POINTEE_TAGS = ("AutomationTarget", "Pointee")
POINTEE_SUFFIX = "ModulationTarget"

# Live's palette is 70 colors in a grid of 14 columns x 5 rows, and the .als
# stores the INDEX, not the RGB. So:
#   - the COLUMN is the hue (red, orange, green, blue...)
#   - the ROW is the lightness of that same hue
#
# That allows what is needed here: one column per track (each instrument its color)
# and, within the track, changing row on each clip (same color, very different
# lightness) to tell one sample from another at a glance.
PALETTE_COLS = 14
PALETTE_ROWS = 5

# Columns spread around the color wheel, so the 8 tracks don't look alike.
TRACK_HUES = {
    ("A", "vocals"): 0,    ("B", "vocals"): 7,
    ("A", "drums"): 2,     ("B", "drums"): 9,
    ("A", "bass"): 4,      ("B", "bass"): 11,
    ("A", "other"): 5,     ("B", "other"): 12,
}

# The rows are NOT walked in order: 0,3,1,4,2 jumps from light to dark and back, so
# that two consecutive clips contrast as much as possible. In order 0,1,2,3,4 neighbors
# look alike and you can't tell where one ends and the other begins.
ROW_ORDER = [0, 3, 1, 4, 2]


def track_color(song, stem):
    """Track color: the most vivid row of its column."""
    return TRACK_HUES.get((song, stem), 0)


def clip_color(song, stem, i):
    """Color of clip i: the same column, another row."""
    col = TRACK_HUES.get((song, stem), 0)
    row = ROW_ORDER[i % PALETTE_ROWS]
    return row * PALETTE_COLS + col


# Compatibility with the old mode (chunks/full): one color per song.
COLOR_A = 14
COLOR_B = 21

# "Beginning of time" for the first event of an envelope. It's the
# constant Live uses: -63072000 is the seconds in two years, negative.
INITIAL_EVENT_TIME = -63072000

DEVICES = Path(__file__).parent / "template" / "devices"

# Live's fader stores LINEAR AMPLITUDE, not dB: 1.0 = 0 dB. And goes no higher than +6 dB.
FADER_MAX = 1.99            # +6 dB, the fader's maximum
FADER_MIN_DB = -40.0        # below this it makes no difference: it's silence


def db_to_fader(db):
    """dB -> value of Live's fader (linear amplitude, 1.0 = 0 dB, max +6 dB)."""
    db = max(float(db), FADER_MIN_DB)
    return min(10 ** (db / 20.0), FADER_MAX)


def fader_to_db(v):
    return 20.0 * math.log10(max(float(v), 1e-6))


def _num(x):
    """Float to text the way Live writes it: never in scientific notation.

    `str(1e-5)` in Python gives `'1e-05'`. 1051 real Live sets checked: there isn't a
    SINGLE scientific notation in any `Value=`. Live's parser is hand-made (it writes
    things like 0.00599998959373959379, more digits than a double), and there's no reason
    to bet it can read '1e-05'. With normal beats it never shows up; with a tiny beat or
    gain coming out of a calculation, it does.
    """
    x = float(x)
    if x.is_integer() and abs(x) < 1e15:
        return str(int(x))
    s = repr(x)
    return f"{x:.10f}".rstrip("0") if "e" in s or "E" in s else s


def _set(parent, path, value):
    """Writes Value="..." in element `path`, creating it if it doesn't exist."""
    el = parent.find(path)
    if el is None:
        el = parent
        for tag in path.split("/"):
            nxt = el.find(tag)
            if nxt is None:
                nxt = ET.SubElement(el, tag)
            el = nxt
    el.set("Value", _num(value) if isinstance(value, float) else str(value))
    return el


class AlsBuilder:
    def __init__(self, tempo, project_dir, template=TEMPLATE):
        self.project_dir = Path(project_dir).resolve()
        self.tree = ET.parse(template)
        self.root = self.tree.getroot()
        self.live_set = self.root.find("LiveSet")
        self.tracks = self.live_set.find("Tracks")

        # The template track leaves the tree; it stays as a prototype in memory.
        self.proto_track = self.tracks.find("AudioTrack")
        self.tracks.remove(self.proto_track)

        self.tempo = tempo
        _set(self.live_set.find("MainTrack"), "DeviceChain/Mixer/Tempo/Manual", tempo)
        self._next_track_id = 1

        # The template scene and the template clip slot, out of the tree.
        self.scenes = self.live_set.find("Scenes")
        self.proto_scene = self.scenes.find("Scene")
        self.proto_slot = self.proto_track.find(SLOT_LISTS[0]).find("ClipSlot")
        self.n_scenes = len(self.scenes)

    def set_scenes(self, names):
        """Resizes the list of scenes of the Session view.

        CAREFUL, and it's the same kind of bug that took down two sets: **each
        track must have EXACTLY as many <ClipSlot> as there are <Scene>**. One
        mismatch and Live aborts on opening, with no message. That is handled by
        `add_audio_track`, which builds the slot list from `n_scenes`; so
        this has to be called BEFORE adding tracks.
        """
        for s in list(self.scenes):
            self.scenes.remove(s)
        for i, name in enumerate(names):
            sc = deepcopy(self.proto_scene)
            sc.set("Id", str(i))
            _set(sc, "Name", name)
            self.scenes.append(sc)
        self.n_scenes = len(names)

    def add_audio_track(self, name, clips, color=COLOR_A, muted=False, warp=True,
                        volume=1.0, automation=None, session=None):
        """Adds an audio track with its clips in the Arrangement and in Session.

        clips      : list of dicts {wav, start_beats, length_beats, [name], [color]}
                     - wav          : path to the sample, ALREADY copied inside the project
                     - start_beats  : where the clip starts, in beats
                     - length_beats : how long it lasts, in beats (at the set's tempo)
        session    : {scene_index: {wav, length_beats, [name], [color]}}
                     Session clips are LOOPED: they are for launching and jamming, not
                     for playing once. Scenes that don't appear stay
                     empty, and that is information: it means this track doesn't play in
                     that section of the arrangement.
        volume     : track fader, linear (1.0 = 0 dB)
        automation : [(beat, linear_gain), ...] to automate the fader
        """
        track = deepcopy(self.proto_track)
        track.set("Id", str(self._next_track_id))
        self._next_track_id += 1

        _set(track, "Name/EffectiveName", name)
        _set(track, "Name/UserName", name)
        _set(track, "Name/MemorizedFirstClipName", name)
        _set(track, "Color", color)
        # The track "activator": false = track muted.
        _set(track, "DeviceChain/Mixer/Speaker/Manual", "false" if muted else "true")
        _set(track, "DeviceChain/Mixer/Volume/Manual", f"{volume:.9f}")

        events = track.find(ARR_EVENTS)
        proto_clip = events.find("AudioClip")
        events.remove(proto_clip)

        for i, spec in enumerate(clips):
            clip = deepcopy(proto_clip)
            clip.set("Id", str(i))
            self._fill_clip(clip, spec.get("name", name), spec["wav"],
                            spec["start_beats"], spec["length_beats"], warp,
                            loop_beats=spec.get("loop_beats"))
            if spec.get("color") is not None:
                _set(clip, "Color", spec["color"])
            self._set_fades(clip, spec.get("fade_in", 0.0), spec.get("fade_out", 0.0))
            events.append(clip)

        self._fill_slots(track, proto_clip, session or {}, name, warp)

        if automation:
            self._add_volume_automation(track, automation)

        self.tracks.append(track)
        return track

    def _fill_slots(self, track, proto_clip, session, name, warp):
        """The track's column in the Session view: one slot per scene.

        BOTH slot lists are filled (see SLOT_LISTS). The FreezeSequencer's is
        always empty —it's the freeze shadow, it holds no clips— but it must have
        the same number of slots, or the set ends up mismatched.
        """
        for path in SLOT_LISTS:
            slots = track.find(path)
            if slots is None:
                continue
            # `or` won't do here: an ElementTree element without children is falsy, so
            # `slots.find(...) or self.proto_slot` would pick the wrong template.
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
                    self._fill_clip(clip, spec.get("name", name), spec["wav"],
                                    0, spec["length_beats"], warp, loop=True)
                    if spec.get("color") is not None:
                        _set(clip, "Color", spec["color"])
                    slot.find("ClipSlot/Value").append(clip)
                slots.append(slot)

    def _add_volume_automation(self, track, points):
        """Writes a volume envelope on the track.

        The envelope doesn't carry the value: it carries a pointer (<PointeeId>) to the
        fader's AutomationTarget. That id is renumbered later, in _renumber_pointees,
        which takes care of carrying this reference along too.
        """
        target = track.find("DeviceChain/Mixer/Volume/AutomationTarget")
        envelopes = track.find("AutomationEnvelopes/Envelopes")
        if target is None or envelopes is None:
            return

        env = ET.SubElement(envelopes, "AutomationEnvelope", {"Id": "0"})
        ET.SubElement(ET.SubElement(env, "EnvelopeTarget"), "PointeeId",
                      {"Value": target.get("Id")})
        automation = ET.SubElement(env, "Automation")
        events = ET.SubElement(automation, "Events")

        # Sentinel event: sets the value of the envelope "since the beginning of
        # time". Without it, when Live asks what the fader is worth BEFORE the
        # first point it finds no earlier event, dereferences a null pointer and
        # crashes with SIGSEGV on opening the set. All real Live envelopes
        # start with one.
        ET.SubElement(events, "FloatEvent", {
            "Id": "1",
            "Time": str(INITIAL_EVENT_TIME),
            "Value": f"{points[0][1]:.9f}",
        })
        for i, (beat, gain) in enumerate(points, start=2):
            ET.SubElement(events, "FloatEvent", {
                "Id": str(i),
                "Time": f"{max(beat, 0):.6f}",
                "Value": f"{gain:.9f}",
            })
        view = ET.SubElement(automation, "AutomationTransformViewState")
        ET.SubElement(view, "IsTransformPending", {"Value": "false"})
        ET.SubElement(view, "TimeAndValueTransforms")

    def add_device(self, name, params=None, track=None):
        """Puts a Live device (Limiter, GlueCompressor...) on a track.

        The device XML is NOT written by hand: it is extracted from a real Live 12
        set (`template/devices/`). An Eq8 is 53 KB of parameters — nobody writes that by
        hand, nor needs to.

        And it brings 20-30 pointee ids that come from the source set. If inserted
        as they are, **they collide with the new set's ids** and Live aborts on opening. So
        they are renumbered right here, against the global counter.

        track=None → the Main (the output bus).
        params     → {"Ceiling": -0.3, "Threshold": -12} to change values.
        """
        path = DEVICES / f"{name}.xml"
        device = ET.parse(path).getroot()
        for key, value in (params or {}).items():
            el = device.find(key)
            if el is None:
                raise KeyError(f"{name} no tiene parametro {key}")
            _set(el, "Manual", value)

        if track is None:
            track = self.live_set.find("MainTrack")
        chain = track.find("DeviceChain/DeviceChain/Devices")

        # The device brings its own Id="4" from the set it came from, and WITHIN A LIVE
        # LIST THE ID IS UNIQUE EVEN IF THE TAGS DIFFER: a <GlueCompressor
        # Id="4"> and a <Limiter Id="4"> in the same <Devices> are a clash, and Live
        # rejects the set with "Non-unique list ids". (That is the most useful error message
        # it has ever given; the three previous crashes were bare aborts.)
        device.set("Id", str(len(chain)))

        self._renumber_subtree(device)
        chain.append(device)
        return device

    def _renumber_subtree(self, el):
        """Fresh pointee ids for a newly inserted subtree.

        It can be done without remapping references because the device has just arrived: no
        envelope in the set points to its parameters yet. The <PointeeId> references
        it carries INSIDE (from one parameter to another) are carried along.
        """
        next_id = int(self.live_set.find("NextPointeeId").get("Value"))
        remap = {}
        for e in el.iter():
            if (e.tag in POINTEE_TAGS or e.tag.endswith(POINTEE_SUFFIX)) \
                    and "Id" in e.attrib:
                remap[e.get("Id")] = str(next_id)
                e.set("Id", str(next_id))
                next_id += 1
        for ref in el.iter("PointeeId"):
            if ref.get("Value") in remap:
                ref.set("Value", remap[ref.get("Value")])
        _set(self.live_set, "NextPointeeId", next_id)

    def set_locators(self, marks):
        """Markers on the time ruler. marks: [(beat, name), ...]

        `Time` is in BEATS. `Id` is a local counter from 0 — it isn't part of the
        global pointee space, so _renumber_pointees doesn't touch it.
        """
        loc = self.live_set.find("Locators/Locators")
        for x in list(loc):
            loc.remove(x)
        for i, (beat, name) in enumerate(marks):
            el = ET.SubElement(loc, "Locator", {"Id": str(i)})
            _set(el, "LomId", 0)
            _set(el, "Time", float(beat))
            _set(el, "Name", name)
            _set(el, "Annotation", "")
            _set(el, "IsSongStart", "false")

    def _set_fades(self, clip, fade_in=0.0, fade_out=0.0):
        """Clip fades, in BEATS.

        This exists for a reason that isn't aesthetic. With `IsDefaultFade*` at `true`
        —which is how the template comes— **Live gives the clip its own automatic fade
        of 4 ms**, on top of the one we already bake into the wav. In other words,
        what `render_als.py` measures isn't what plays in Live: there are 4 ms of extra
        fade that nobody asked for, at each end of each clip.

        Setting it to `false` with length 0, Live plays the wav EXACTLY as it was
        generated, and what was measured is the real thing again.

        Both things come from data, not from the documentation (which doesn't exist):

          - **The length is in beats.** Live's automatic fade is 4 ms, and in
            1051 real sets it is written 0.00547 at 82 BPM, 0.00800 at 120 and 0.01027 at 154.
            All three give exactly 4.00 ms if read as beats. As seconds there is no
            pattern at all.
          - **`IsDefaultFade*` has to be `false` or the length is ignored.** Of
            161.038 real clips, those with `true` and length > 0 number ZERO.
        """
        _set(clip, "Fades/FadeInLength", float(fade_in))
        _set(clip, "Fades/FadeOutLength", float(fade_out))
        _set(clip, "Fades/ClipFadesAreInitialized", "true")
        _set(clip, "Fades/IsDefaultFadeIn", "false")
        _set(clip, "Fades/IsDefaultFadeOut", "false")

    def _fill_clip(self, clip, name, wav, start_beats, length_beats, warp, loop=False,
                   loop_beats=None):
        """loop_beats: if given, the clip LOOPS that section of the sample to fill
        `length_beats`. A 64-beat clip with loop_beats=16 repeats the loop 4 times —
        ONE clip in the Arrangement, not four copies stuck together. Pattern verified on 42
        looped clips from real Live 12 sets: LoopStart=0, LoopEnd=OutMarker=loop
        length, StartRelative=0, and the warp markers cover THE SAMPLE, not the span.
        """
        wav = Path(wav)
        clip.set("Time", _num(start_beats))
        self._set_fades(clip)
        _set(clip, "CurrentStart", start_beats)
        _set(clip, "CurrentEnd", start_beats + length_beats)
        _set(clip, "Name", name)

        # In the Arrangement the clip plays once and stops — unless it is a
        # LOOP (loop_beats). In Session it always goes round: it's a clip for launching.
        cycle = loop_beats if loop_beats else length_beats
        _set(clip, "Loop/LoopStart", 0)
        _set(clip, "Loop/LoopEnd", cycle)
        _set(clip, "Loop/StartRelative", 0)
        _set(clip, "Loop/LoopOn", "true" if (loop or loop_beats) else "false")
        _set(clip, "Loop/OutMarker", cycle)
        _set(clip, "Loop/HiddenLoopStart", 0)
        _set(clip, "Loop/HiddenLoopEnd", cycle)

        info = _wav_info(wav)
        rel = wav.resolve().relative_to(self.project_dir)
        _set(clip, "SampleRef/FileRef/RelativePathType", 1)  # relative to the project
        _set(clip, "SampleRef/FileRef/RelativePath", str(rel))
        _set(clip, "SampleRef/FileRef/Path", str(wav.resolve()))
        _set(clip, "SampleRef/FileRef/Type", 2)
        _set(clip, "SampleRef/FileRef/LivePackName", "")
        _set(clip, "SampleRef/FileRef/LivePackId", "")
        _set(clip, "SampleRef/FileRef/OriginalFileSize", wav.stat().st_size)
        _set(clip, "SampleRef/FileRef/OriginalCrc", 0)
        _set(clip, "SampleRef/LastModDate", int(wav.stat().st_mtime))
        _set(clip, "SampleRef/DefaultDuration", info["frames"])
        _set(clip, "SampleRef/DefaultSampleRate", info["rate"])

        _set(clip, "IsWarped", "true" if warp else "false")
        _set(clip, "WarpMode", 4)  # Complex Pro: the safest for full material
        _set(clip, "MarkersGenerated", "true")
        _set(clip, "IsSongTempoLeader", "false")
        _set(clip, "PitchCoarse", 0)
        _set(clip, "PitchFine", 0)

        # Identity warp: the sample already comes rendered at the set's tempo, so
        # anchoring start and end is enough. Live interpolates linearly between markers.
        markers = clip.find("WarpMarkers")
        for m in list(markers):
            markers.remove(m)
        dur_s = info["frames"] / info["rate"]
        ET.SubElement(markers, "WarpMarker",
                      {"Id": "1", "SecTime": "0", "BeatTime": "0"})
        ET.SubElement(markers, "WarpMarker",
                      {"Id": "2", "SecTime": f"{dur_s:.9f}",
                       "BeatTime": f"{cycle:.9f}"})

    def _renumber_pointees(self):
        """Pointee ids are global; cloning tracks duplicates them.

        Only the tracks we have cloned are touched. Outside <Tracks> (MainTrack,
        PreHearTrack) the ids are referenced by <PointeeId> from the
        automation envelopes: renumbering them there would leave the references
        dangling and Live would abort on opening the set.
        """
        next_id = int(self.live_set.find("NextPointeeId").get("Value"))
        for track in self.tracks:
            # First the ids are reassigned, keeping which id each one came from...
            remap = {}
            for el in track.iter():
                if el.tag in POINTEE_TAGS or el.tag.endswith(POINTEE_SUFFIX):
                    if "Id" in el.attrib:
                        remap[el.get("Id")] = str(next_id)
                        el.set("Id", str(next_id))
                        next_id += 1
            # ...and then the references that pointed to them are carried along. Without
            # this, the volume automation points into the void and Live aborts.
            for ref in track.iter("PointeeId"):
                if ref.get("Value") in remap:
                    ref.set("Value", remap[ref.get("Value")])
        _set(self.live_set, "NextPointeeId", next_id)

    def save(self, path):
        self._renumber_pointees()
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        with gzip.open(path, "wb") as f:
            f.write(b'<?xml version="1.0" encoding="UTF-8"?>\n')
            self.tree.write(f, encoding="utf-8", xml_declaration=False)
        return path


def _wav_info(path):
    """Frames and sample rate, reading only the wav header."""
    import wave
    with wave.open(str(path), "rb") as w:
        return {"frames": w.getnframes(), "rate": w.getframerate()}


def seconds_to_beats(seconds, tempo):
    return seconds * tempo / 60.0
