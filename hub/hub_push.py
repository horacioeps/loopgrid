#!/usr/bin/env python3
"""Sube la librería de LoopGrid del Mac al HUB (por la API, con el token del Mac).

    LOOPGRID_HUB_TOKEN=... python3 hub_push.py                 # todo: Canciones, Sesiones, Impro
    python3 hub_push.py --dry-run                              # qué subiría, sin subir
    python3 hub_push.py --url http://127.0.0.1:8796 --library DIR   # pruebas

El token sale de LOOPGRID_HUB_TOKEN o, si no está, de esa clave en ~/.config/loopgrid/hub.env.

Qué va a dónde en el hub:
    ~/Music/LoopGrid/Canciones/<c>/<f>  → canciones/<c>/<f>
    ~/Music/LoopGrid/Impro/<f>          → impro/<f>
    ~/Music/LoopGrid/<Otra>/…           → otros/<Otra>/…        (solo lo que usan las sesiones)
    cualquier otra ruta (Ableton…)      → externos/<nombre> [<huella>].<ext>   (ídem)
    ~/Music/LoopGrid/Sesiones/<s>.json  → sesiones/<s>.json, en una copia con las rutas cambiadas
                                          a las del hub; los originales no se tocan

La huella de «externos» es la misma que usa el iPad para nombrar lo que copia del Mac
(sha256 de la ruta del Mac, 12 bytes), y cada sesión lleva en «hub.origen» la ruta del Mac de
cada fichero: así el iPad guarda lo del hub en el mismo sitio que lo copiado del Mac y no
duplica nada.

El hub nunca sobrescribe. Si una sesión cambió en el Mac, se sube como «<nombre>_vN.json»
(la primera N libre); si cambia un sample ya subido, se avisa y no se sube (hay que
renombrarlo con _vN). Al final se baja el manifiesto y se comprueba la huella de todo.
"""

import argparse
import hashlib
import http.client
import json
import os
import re
import sys
import unicodedata
import urllib.parse
from pathlib import Path

DEFAULT_URL = "https://hub.example.com"
SECRETS = Path.home() / ".config" / "loopgrid" / "hub.env"


def nfc(s):
    return unicodedata.normalize("NFC", s)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def path_digest(mac_path):
    """La misma huella que `LocalStore.localURL(forMacPath:)` en el iPad."""
    return hashlib.sha256(mac_path.encode()).hexdigest()[:24]


def load_token():
    tok = os.environ.get("LOOPGRID_HUB_TOKEN", "").strip()
    if tok:
        return tok
    try:
        for line in SECRETS.read_text(encoding="utf-8").splitlines():
            m = re.match(r"\s*(?:export\s+)?LOOPGRID_HUB_TOKEN\s*=\s*['\"]?([^'\"\s]+)", line)
            if m:
                return m.group(1)
    except OSError:
        pass
    return ""


class Hub:
    def __init__(self, url, token):
        u = urllib.parse.urlsplit(url)
        self.https = u.scheme == "https"
        self.host = u.hostname
        self.port = u.port or (443 if self.https else 80)
        self.token = token

    def conn(self):
        cls = http.client.HTTPSConnection if self.https else http.client.HTTPConnection
        return cls(self.host, self.port, timeout=600, blocksize=1 << 20)

    def request(self, method, path, body=None, headers=None):
        c = self.conn()
        h = {"Authorization": f"Bearer {self.token}"}
        h.update(headers or {})
        try:
            c.request(method, path, body=body, headers=h)
            r = c.getresponse()
            return r.status, r.read()
        finally:
            c.close()

    def manifest(self):
        code, body = self.request("GET", "/v1/manifest")
        if code != 200:
            raise SystemExit(f"el hub no da el manifiesto: {code} {body[:200]!r}")
        return {f["path"]: f for f in json.loads(body)["files"]}

    def put(self, rel, data=None, path=None, sha=None):
        url = "/v1/file/" + urllib.parse.quote(rel)
        if path is not None:
            size = os.path.getsize(path)
            with open(path, "rb") as f:
                return self.request("PUT", url, body=f, headers={"X-Sha256": sha, "Content-Length": str(size)})
        return self.request("PUT", url, body=data, headers={"X-Sha256": sha, "Content-Length": str(len(data))})


class Plan:
    """Lo que hay que subir: ruta del hub → (fichero del Mac | bytes, huella)."""

    def __init__(self, library):
        self.library = Path(library).expanduser()
        self.files = {}      # rel → Path
        self.sessions = {}   # rel → bytes
        self.missing = []    # rutas del Mac que usan las sesiones y no están

    def hub_path(self, mac_path):
        """Ruta del hub para un fichero del Mac (con las mismas letras, en NFC)."""
        p = Path(mac_path)
        lib = str(self.library)
        s = nfc(str(p))
        lib_n = nfc(lib)
        if s.startswith(lib_n + "/"):
            rest = s[len(lib_n) + 1:]
            top, _, tail = rest.partition("/")
            if top == "Canciones" and tail:
                return "canciones/" + tail
            if top == "Impro" and tail:
                return "impro/" + tail
            return "otros/" + rest
        stem, ext = p.stem, p.suffix
        return nfc(f"externos/{stem} [{path_digest(mac_path)}]{ext}")

    def add_tree(self, folder, prefix):
        base = self.library / folder
        if not base.is_dir():
            return
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
            for n in sorted(filenames):
                if n.startswith("."):
                    continue
                full = Path(dirpath) / n
                if full.is_symlink() or not full.is_file():
                    continue
                rel = nfc(prefix + "/" + full.relative_to(base).as_posix())
                self.files[rel] = full

    def add_sessions(self):
        base = self.library / "Sesiones"
        if not base.is_dir():
            return
        for s in sorted(base.glob("*.json")):
            if s.name.startswith("."):
                continue
            try:
                session = json.loads(s.read_text(encoding="utf-8"))
            except (OSError, ValueError) as e:
                print(f"  ⚠ {s.name}: no se puede leer ({e})")
                continue
            origin = {}
            for slot in session.get("slots", []):
                mac = slot.get("path", "")
                rel = self.hub_path(mac)
                src = Path(mac)
                if src.is_file():
                    st = src.stat()
                    origin[rel] = {"mac": mac, "size": st.st_size, "modified": st.st_mtime}
                    self.files.setdefault(rel, src)
                else:
                    self.missing.append(mac)
                slot["path"] = rel
            session["hub"] = {"version": 1, "origen": origin}
            data = json.dumps(session, ensure_ascii=False, sort_keys=True, indent=1).encode()
            self.sessions[nfc("sesiones/" + s.name)] = data


def next_version(rel, taken):
    """sesiones/X.json → sesiones/X_vN.json con la primera N libre (X_v3 → X_v4…)."""
    folder, _, name = rel.rpartition("/")
    stem, ext = os.path.splitext(name)
    m = re.match(r"^(.*)_v(\d+)$", stem)
    base, n = (m.group(1), int(m.group(2))) if m else (stem, 1)
    while True:
        n += 1
        cand = f"{folder}/{base}_v{n}{ext}"
        if cand not in taken:
            return cand


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=os.environ.get("LOOPGRID_HUB_URL", DEFAULT_URL))
    ap.add_argument("--library", default=str(Path.home() / "Music/LoopGrid"))
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    token = load_token()
    if not token:
        raise SystemExit("falta el token: LOOPGRID_HUB_TOKEN o esa clave en ~/.config/loopgrid/hub.env")
    hub = Hub(args.url, token)

    plan = Plan(args.library)
    plan.add_tree("Canciones", "canciones")
    plan.add_tree("Impro", "impro")
    plan.add_sessions()
    total = sum(p.stat().st_size for p in plan.files.values())
    print(f"Librería: {len(plan.files)} ficheros ({total / 1e9:.2f} GB) y {len(plan.sessions)} sesiones")
    if plan.missing:
        print(f"  ⚠ {len(set(plan.missing))} samples de las sesiones no están en el Mac (p. ej. {plan.missing[0]})")

    remote = hub.manifest()
    expected = {}        # rel en el hub → sha
    conflicts = []
    sent, skipped, sent_bytes = 0, 0, 0

    for i, (rel, src) in enumerate(sorted(plan.files.items()), 1):
        sha = sha256_file(src)
        expected[rel] = sha
        have = remote.get(rel)
        if have and have["sha256"] == sha:
            skipped += 1
            continue
        if have:
            conflicts.append(rel)
            print(f"  ✗ {rel}: en el hub hay otro contenido (no se pisa; renómbralo con _vN)")
            continue
        if args.dry_run:
            print(f"  · subiría {rel}")
            continue
        code, body = hub.put(rel, path=src, sha=sha)
        if code == 409:
            conflicts.append(rel)
            print(f"  ✗ {rel}: 409 {body[:120]!r}")
            continue
        if code not in (200, 201):
            raise SystemExit(f"{rel}: {code} {body[:200]!r}")
        sent += 1
        sent_bytes += src.stat().st_size
        if sent % 50 == 0:
            print(f"  … {i}/{len(plan.files)} ({sent_bytes / 1e6:.0f} MB subidos)")

    versions = []
    for rel, data in sorted(plan.sessions.items()):
        sha = hashlib.sha256(data).hexdigest()
        # ¿Ya está esta misma sesión, con su nombre o con algún _vN?
        stem = rel[:-len(".json")]
        same = [r for r, f in remote.items() if f["sha256"] == sha
                and (r == rel or re.fullmatch(re.escape(stem) + r"(_v\d+)?\.json", r))]
        if same:
            expected[same[0]] = sha
            skipped += 1
            continue
        target = rel if rel not in remote else next_version(rel, set(remote) | set(expected))
        if args.dry_run:
            print(f"  · subiría {target}")
            continue
        code, body = hub.put(target, data=data, sha=sha)
        if code == 409:
            target = next_version(target, set(remote) | set(expected) | {target})
            code, body = hub.put(target, data=data, sha=sha)
        if code not in (200, 201):
            raise SystemExit(f"{target}: {code} {body[:200]!r}")
        if target != rel:
            versions.append(target)
        expected[target] = sha
        sent += 1

    if args.dry_run:
        print("Prueba en seco: no se ha subido nada.")
        return 0

    # Comprobación: todo lo esperado está en el hub con la misma huella.
    after = hub.manifest()
    bad = [r for r, s in expected.items() if r not in conflicts and after.get(r, {}).get("sha256") != s]
    print(f"Subidos {sent} ({sent_bytes / 1e6:.0f} MB), ya estaban {skipped}, conflictos {len(conflicts)}")
    for v in versions:
        print(f"  sesión cambiada, subida como {v}")
    if bad:
        print(f"✗ {len(bad)} ficheros no cuadran en el hub: {bad[:3]}")
        return 1
    print(f"HUB ✓ {len(expected) - len(conflicts)} ficheros comprobados por sha256")
    return 1 if conflicts else 0


if __name__ == "__main__":
    sys.exit(main())
