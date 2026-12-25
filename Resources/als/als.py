#!/usr/bin/env python3
"""Generador de Live Sets (.als) con pistas de audio.

Un .als es XML comprimido con gzip. El schema no esta documentado y cambia entre
versiones, asi que no lo escribimos a mano: clonamos la pista molde y el clip
molde de `template/mashup-template.xml` (destilado de un set real por
build_template.py) y solo reescribimos lo que nos importa.

Puntos delicados, por si esto se rompe con una version futura de Live:

  - Los samples se referencian con RelativePathType=1 (relativo a la carpeta del
    proyecto) + Path absoluto. Live intenta el relativo y cae al absoluto.
  - Los ids de "pointee" (AutomationTarget, ModulationTarget, Pointee) viven en un
    espacio global. Al clonar una pista se duplicarian, asi que se renumeran todos
    al final y se actualiza NextPointeeId.
  - Los stems se renderizan ya al tempo destino, asi que el warp es la identidad:
    dos markers, (0s, 0 beats) y (dur_s, dur_beats). Live los estira a 1:1.
"""

import gzip
import math
import xml.etree.ElementTree as ET
from copy import deepcopy
from pathlib import Path

TEMPLATE = Path(__file__).parent / "template" / "mashup-template.xml"
ARR_EVENTS = "DeviceChain/MainSequencer/Sample/ArrangerAutomation/Events"

# OJO: cada pista tiene DOS listas de huecos, no una. La del MainSequencer es la que se
# ve en la Session; la del FreezeSequencer es la sombra que Live usa al congelar pistas.
# Las dos tienen que tener EXACTAMENTE tantos huecos como escenas haya en el set.
# Comprobado sobre 60 sets reales de Live 12: no hay ni uno que lo incumpla. Es la misma
# trampa que los sends huerfanos —listas paralelas que hay que mantener a la vez— y es
# invisible mientras no se toque el numero de escenas, porque la plantilla trae 8 y 8.
SLOT_LISTS = ("DeviceChain/MainSequencer/ClipSlotList",
              "DeviceChain/FreezeSequencer/ClipSlotList")

# Ids que comparten el espacio global de "pointees" y hay que renumerar al clonar.
POINTEE_TAGS = ("AutomationTarget", "Pointee")
POINTEE_SUFFIX = "ModulationTarget"

# La paleta de Live son 70 colores en una rejilla de 14 columnas x 5 filas, y el .als
# guarda el INDICE, no el RGB. Asi que:
#   - la COLUMNA es el tono (rojo, naranja, verde, azul...)
#   - la FILA es la luminosidad de ese mismo tono
#
# Eso permite lo que hace falta aqui: una columna por pista (cada instrumento su color)
# y, dentro de la pista, ir cambiando de fila en cada clip (mismo color, luminosidad
# muy distinta) para distinguir un sample de otro de un vistazo.
PALETTE_COLS = 14
PALETTE_ROWS = 5

# Columnas repartidas por la rueda de color, para que las 8 pistas no se parezcan.
TRACK_HUES = {
    ("A", "vocals"): 0,    ("B", "vocals"): 7,
    ("A", "drums"): 2,     ("B", "drums"): 9,
    ("A", "bass"): 4,      ("B", "bass"): 11,
    ("A", "other"): 5,     ("B", "other"): 12,
}

# Las filas NO se recorren en orden: 0,3,1,4,2 salta de clara a oscura y vuelta, para
# que dos clips seguidos contrasten al maximo. En orden 0,1,2,3,4 los vecinos se
# parecen y no se distingue donde acaba uno y empieza el otro.
ROW_ORDER = [0, 3, 1, 4, 2]


def track_color(song, stem):
    """Color de la pista: la fila mas viva de su columna."""
    return TRACK_HUES.get((song, stem), 0)


def clip_color(song, stem, i):
    """Color del clip i: la misma columna, otra fila."""
    col = TRACK_HUES.get((song, stem), 0)
    row = ROW_ORDER[i % PALETTE_ROWS]
    return row * PALETTE_COLS + col


# Compatibilidad con el modo antiguo (chunks/full): un color por cancion.
COLOR_A = 14
COLOR_B = 21

# "Principio de los tiempos" para el primer evento de una envolvente. Es la
# constante que usa Live: -63072000 son los segundos de dos anos, en negativo.
INITIAL_EVENT_TIME = -63072000

DEVICES = Path(__file__).parent / "template" / "devices"

# El fader de Live guarda AMPLITUD LINEAL, no dB: 1.0 = 0 dB. Y no sube de +6 dB.
FADER_MAX = 1.99            # +6 dB, el tope del fader
FADER_MIN_DB = -40.0        # por debajo de esto da igual: es silencio


def db_to_fader(db):
    """dB -> valor del fader de Live (amplitud lineal, 1.0 = 0 dB, tope +6 dB)."""
    db = max(float(db), FADER_MIN_DB)
    return min(10 ** (db / 20.0), FADER_MAX)


def fader_to_db(v):
    return 20.0 * math.log10(max(float(v), 1e-6))


def _num(x):
    """Float a texto como lo escribe Live: nunca en notacion cientifica.

    `str(1e-5)` en Python da `'1e-05'`. Revisados 1051 sets reales de Live: no hay UNA
    sola notacion cientifica en ningun `Value=`. El parser de Live es artesanal (escribe
    cosas como 0.00599998959373959379, mas cifras que un double), y no hay motivo para
    apostar a que sepa leer '1e-05'. Con beats normales nunca sale; con un beat o una
    ganancia diminuta salida de un calculo, si.
    """
    x = float(x)
    if x.is_integer() and abs(x) < 1e15:
        return str(int(x))
    s = repr(x)
    return f"{x:.10f}".rstrip("0") if "e" in s or "E" in s else s


def _set(parent, path, value):
    """Escribe Value="..." en el elemento `path`, creandolo si no existe."""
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

        # La pista molde sale del arbol; se queda como prototipo en memoria.
        self.proto_track = self.tracks.find("AudioTrack")
        self.tracks.remove(self.proto_track)

        self.tempo = tempo
        _set(self.live_set.find("MainTrack"), "DeviceChain/Mixer/Tempo/Manual", tempo)
        self._next_track_id = 1

        # La escena molde y el hueco de clip molde, fuera del arbol.
        self.scenes = self.live_set.find("Scenes")
        self.proto_scene = self.scenes.find("Scene")
        self.proto_slot = self.proto_track.find(SLOT_LISTS[0]).find("ClipSlot")
        self.n_scenes = len(self.scenes)

    def set_scenes(self, names):
        """Redimensiona la lista de escenas de la vista Session.

        OJO, y es el mismo tipo de fallo que se llevo por delante dos sets: **cada
        pista tiene que tener EXACTAMENTE tantos <ClipSlot> como <Scene> haya**. Un
        descuadre y Live aborta al abrir, sin mensaje. De eso se encarga
        `add_audio_track`, que construye la lista de slots a partir de `n_scenes`; por
        eso esto tiene que llamarse ANTES de anadir pistas.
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
        """Anade una pista de audio con sus clips en el Arrangement y en la Session.

        clips      : lista de dicts {wav, start_beats, length_beats, [name], [color]}
                     - wav          : ruta al sample, YA copiado dentro del proyecto
                     - start_beats  : donde empieza el clip, en beats
                     - length_beats : cuanto dura, en beats (al tempo del set)
        session    : {indice_de_escena: {wav, length_beats, [name], [color]}}
                     Los clips de Session van en LOOP: son para lanzar y jamear, no
                     para reproducirse una vez. Las escenas que no aparezcan quedan
                     vacias, y eso es informacion: significa que esa pista no suena en
                     ese tramo del arreglo.
        volume     : fader de pista, lineal (1.0 = 0 dB)
        automation : [(beat, ganancia_lineal), ...] para automatizar el fader
        """
        track = deepcopy(self.proto_track)
        track.set("Id", str(self._next_track_id))
        self._next_track_id += 1

        _set(track, "Name/EffectiveName", name)
        _set(track, "Name/UserName", name)
        _set(track, "Name/MemorizedFirstClipName", name)
        _set(track, "Color", color)
        # El "activador" de pista: false = pista muteada.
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
        """La columna de la pista en la vista Session: un hueco por escena.

        Se rellenan las DOS listas de huecos (ver SLOT_LISTS). La del FreezeSequencer va
        siempre vacia —es la sombra de congelacion, no lleva clips— pero tiene que tener
        el mismo numero de huecos, o el set queda descuadrado.
        """
        for path in SLOT_LISTS:
            slots = track.find(path)
            if slots is None:
                continue
            # `or` no vale aqui: un elemento de ElementTree sin hijos es falsy, asi que
            # `slots.find(...) or self.proto_slot` cogeria el molde equivocado.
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
        """Escribe una envolvente de volumen en la pista.

        La envolvente no lleva el valor: lleva un puntero (<PointeeId>) al
        AutomationTarget del fader. Ese id se renumera despues, en _renumber_pointees,
        que se encarga de arrastrar tambien esta referencia.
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

        # Evento centinela: fija el valor de la envolvente "desde el principio de
        # los tiempos". Sin el, cuando Live pregunta cuanto vale el fader ANTES del
        # primer punto no encuentra evento anterior, desreferencia un puntero nulo y
        # se cae con SIGSEGV al abrir el set. Todas las envolventes reales de Live
        # empiezan con uno.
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
        """Mete un device de Live (Limiter, GlueCompressor...) en una pista.

        El XML del device NO esta escrito a mano: esta extraido de un set real de Live
        12 (`template/devices/`). Un Eq8 son 53 KB de parametros — nadie escribe eso a
        mano, ni falta.

        Y trae dentro 20-30 ids de pointee que vienen del set de origen. Si se insertan
        tal cual, **colisionan con los ids del set nuevo** y Live aborta al abrir. Por
        eso se renumeran aqui mismo, contra el contador global.

        track=None → el Main (el bus de salida).
        params     → {"Ceiling": -0.3, "Threshold": -12} para tocar valores.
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

        # El device trae su propio Id="4" del set de donde salio, y DENTRO DE UNA LISTA
        # DE LIVE EL ID ES UNICO AUNQUE LOS TAGS SEAN DISTINTOS: un <GlueCompressor
        # Id="4"> y un <Limiter Id="4"> en el mismo <Devices> son un choque, y Live
        # rechaza el set con "Non-unique list ids". (Ese es el mensaje de error mas util
        # que ha dado nunca; los tres crashes anteriores fueron abort a secas.)
        device.set("Id", str(len(chain)))

        self._renumber_subtree(device)
        chain.append(device)
        return device

    def _renumber_subtree(self, el):
        """Ids de pointee frescos para un subarbol recien insertado.

        Se puede hacer sin remapear referencias porque el device acaba de entrar: no hay
        ninguna envolvente del set apuntando a sus parametros todavia. Las referencias
        <PointeeId> que trae DENTRO (de un parametro a otro) si se arrastran.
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
        """Marcadores en la regla de tiempo. marks: [(beat, nombre), ...]

        El `Time` va en BEATS. El `Id` es un contador local desde 0 — no entra en el
        espacio global de pointees, asi que _renumber_pointees no lo toca.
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
        """Fundidos de clip, en BEATS.

        Esto existe por un motivo que no es estetico. Con `IsDefaultFade*` en `true`
        —que es como viene la plantilla— **Live le mete al clip su propio fundido
        automatico de 4 ms**, encima del que nosotros ya horneamos en el wav. O sea que
        lo que mide `render_als.py` no es lo que suena en Live: hay 4 ms de fundido de
        propina que nadie ha pedido, en cada extremo de cada clip.

        Poniendolo a `false` con longitud 0, Live reproduce el wav EXACTAMENTE como se
        genero, y lo medido vuelve a ser lo real.

        Las dos cosas estan sacadas de datos, no de la documentacion (que no existe):

          - **La longitud va en beats.** El fundido automatico de Live son 4 ms, y en
            1051 sets reales se escribe 0.00547 a 82 BPM, 0.00800 a 120 y 0.01027 a 154.
            Los tres dan 4,00 ms clavados si se leen como beats. Como segundos no hay
            patron ninguno.
          - **`IsDefaultFade*` tiene que ser `false` o la longitud se ignora.** De
            161.038 clips reales, los que tienen `true` con longitud > 0 son CERO.
        """
        _set(clip, "Fades/FadeInLength", float(fade_in))
        _set(clip, "Fades/FadeOutLength", float(fade_out))
        _set(clip, "Fades/ClipFadesAreInitialized", "true")
        _set(clip, "Fades/IsDefaultFadeIn", "false")
        _set(clip, "Fades/IsDefaultFadeOut", "false")

    def _fill_clip(self, clip, name, wav, start_beats, length_beats, warp, loop=False,
                   loop_beats=None):
        """loop_beats: si se da, el clip LOOPEA ese tramo del sample para llenar
        `length_beats`. Un clip de 64 beats con loop_beats=16 repite el loop 4 veces —
        UN clip en el Arrangement, no cuatro copias pegadas. Patron verificado sobre 42
        clips en loop de sets reales de Live 12: LoopStart=0, LoopEnd=OutMarker=largo
        del loop, StartRelative=0, y los warp markers cubren EL SAMPLE, no el span.
        """
        wav = Path(wav)
        clip.set("Time", _num(start_beats))
        self._set_fades(clip)
        _set(clip, "CurrentStart", start_beats)
        _set(clip, "CurrentEnd", start_beats + length_beats)
        _set(clip, "Name", name)

        # En el Arrangement el clip se reproduce una vez y para — salvo que sea un
        # LOOP (loop_beats). En la Session siempre da vueltas: es un clip para lanzar.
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
        _set(clip, "SampleRef/FileRef/RelativePathType", 1)  # relativo al proyecto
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
        _set(clip, "WarpMode", 4)  # Complex Pro: lo mas seguro para material completo
        _set(clip, "MarkersGenerated", "true")
        _set(clip, "IsSongTempoLeader", "false")
        _set(clip, "PitchCoarse", 0)
        _set(clip, "PitchFine", 0)

        # Warp identidad: el sample ya viene renderizado al tempo del set, asi que
        # basta anclar principio y final. Live interpola linealmente entre markers.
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
        """Los ids de pointee son globales; al clonar pistas se duplican.

        Solo se tocan las pistas que hemos clonado. Fuera de <Tracks> (MainTrack,
        PreHearTrack) los ids estan referenciados por <PointeeId> desde las
        envolventes de automatizacion: renumerarlos alli dejaria las referencias
        colgando y Live abortaria al abrir el set.
        """
        next_id = int(self.live_set.find("NextPointeeId").get("Value"))
        for track in self.tracks:
            # Primero se reasignan los ids, guardando de que id venia cada uno...
            remap = {}
            for el in track.iter():
                if el.tag in POINTEE_TAGS or el.tag.endswith(POINTEE_SUFFIX):
                    if "Id" in el.attrib:
                        remap[el.get("Id")] = str(next_id)
                        el.set("Id", str(next_id))
                        next_id += 1
            # ...y despues se arrastran las referencias que apuntaban a ellos. Sin
            # esto, la automatizacion de volumen apunta al vacio y Live aborta.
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
    """Frames y sample rate, leyendo solo la cabecera del wav."""
    import wave
    with wave.open(str(path), "rb") as w:
        return {"frames": w.getnframes(), "rate": w.getframerate()}


def seconds_to_beats(seconds, tempo):
    return seconds * tempo / 60.0
