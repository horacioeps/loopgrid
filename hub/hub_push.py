#!/usr/bin/env python3
"""Uploads the Mac's LoopGrid library to the HUB (through the API, with the Mac's token).

    LOOPGRID_HUB_TOKEN=... python3 hub_push.py                 # everything: Canciones, Sesiones, Impro
    python3 hub_push.py --dry-run                              # what it would upload, without doing it
    python3 hub_push.py --only "sunday (v1)" "naviamente (v1)" # only those sessions and their songs
    python3 hub_push.py --url http://127.0.0.1:8796 --library DIR   # tests

The token comes from LOOPGRID_HUB_TOKEN or, if not set, from that key in ~/.config/loopgrid/hub.env.

What goes where in the hub:
    ~/Music/LoopGrid/Canciones/<c>/<f>  → canciones/<c>/<f>
    ~/Music/LoopGrid/Impro/<f>          → impro/<f>
    ~/Music/LoopGrid/<Otra>/…           → otros/<Otra>/…        (only what the sessions use)
    any other path (Ableton…)           → externos/<nombre> [<huella>].<ext>   (same)
    ~/Music/LoopGrid/Sesiones/<s>.json  → sesiones/<s>.json, in a copy with the paths changed
                                          to the hub ones; the originals are not touched

The «externos» hash is the same one the iPad uses to name what it copies from the Mac
(sha256 of the Mac path, 12 bytes), and each session keeps in «hub.origen» the Mac path of
each file: that way the iPad stores hub files in the same place as those copied from the Mac
and duplicates nothing.

The hub never overwrites. If a session changed on the Mac, it goes up as «<nombre>_vN.json»
(the first free N); if an already uploaded sample changes, it warns and doesn't upload it
(rename it with _vN). At the end the manifest is downloaded and every hash is checked.
"""

import argparse
import hashlib
import http.client
import json
import os
import re
import sys
import time
import unicodedata
import urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed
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
    """The same hash as `LocalStore.localURL(forMacPath:)` on the iPad."""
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
            raise SystemExit(f"the hub does not return the manifest: {code} {body[:200]!r}")
        return {f["path"]: f for f in json.loads(body)["files"]}

    def put(self, rel, data=None, path=None, sha=None):
        """Repeats a proxy error or a cut connection: the hub answers 200 if the same file already arrived."""
        for wait in (1, 4, 15, None):
            try:
                code, body = self._put(rel, data, path, sha)
                if wait is None or code not in (502, 503, 504):
                    return code, body
            except (OSError, http.client.HTTPException):
                if wait is None:
                    raise
            time.sleep(wait)

    def _put(self, rel, data, path, sha):
        url = "/v1/file/" + urllib.parse.quote(rel)
        if path is not None:
            size = os.path.getsize(path)
            with open(path, "rb") as f:
                return self.request("PUT", url, body=f, headers={"X-Sha256": sha, "Content-Length": str(size)})
        return self.request("PUT", url, body=data, headers={"X-Sha256": sha, "Content-Length": str(len(data))})


class Plan:
    """What has to be uploaded: hub path → (Mac file | bytes, hash)."""

    def __init__(self, library):
        self.library = Path(library).expanduser()
        self.files = {}      # rel → Path
        self.sessions = {}   # rel → bytes
        self.missing = []    # Mac paths that the sessions use and are missing

    def hub_path(self, mac_path):
        """Hub path for a Mac file (with the same letters, in NFC)."""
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
                print(f"  ⚠ {s.name}: cannot be read ({e})")
                continue
            origin = {}
            # The slot's sound and its clones ("variants"), which are other files of the same slot.
            for owner in [x for slot in session.get("slots", []) for x in [slot, *(slot.get("variants") or [])]]:
                mac = owner.get("path", "")
                rel = self.hub_path(mac)
                src = Path(mac)
                if src.is_file():
                    st = src.stat()
                    origin[rel] = {"mac": mac, "size": st.st_size, "modified": st.st_mtime}
                    self.files.setdefault(rel, src)
                else:
                    self.missing.append(mac)
                owner["path"] = rel
            session["hub"] = {"version": 1, "origen": origin}
            data = json.dumps(session, ensure_ascii=False, sort_keys=True, indent=1).encode()
            self.sessions[nfc("sesiones/" + s.name)] = data

    def keep(self, names):
        """Keeps only these sessions, the samples they use and their song's whole folder («x (v1)» → canciones/x_v1)."""
        wanted = {nfc(f"sesiones/{n}.json"): n for n in names}
        lost = sorted(set(wanted) - set(self.sessions))
        if lost:
            raise SystemExit(f"no session for {lost}")
        self.sessions = {r: d for r, d in self.sessions.items() if r in wanted}
        used = {x["path"] for d in self.sessions.values() for slot in json.loads(d).get("slots", [])
                for x in [slot, *(slot.get("variants") or [])]}
        folders = tuple(nfc("canciones/" + re.sub(r" \((v\d+)\)$", r"_\1", n)) + "/" for n in names)
        self.files = {r: p for r, p in self.files.items() if r in used or r.startswith(folders)}
        absent = {self.hub_path(m): m for m in self.missing}
        self.missing = [m for r, m in absent.items() if r in used]


def next_version(rel, taken):
    """sesiones/X.json → sesiones/X_vN.json with the first free N (X_v3 → X_v4…)."""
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
    ap.add_argument("--jobs", type=int, default=4, help="files uploaded at once (4)")
    ap.add_argument("--only", nargs="+", metavar="SESION", help="only these sessions (without .json), their samples and their song's folder")
    args = ap.parse_args()

    token = load_token()
    if not token:
        raise SystemExit("the token is missing: LOOPGRID_HUB_TOKEN or that key in ~/.config/loopgrid/hub.env")
    hub = Hub(args.url, token)

    plan = Plan(args.library)
    plan.add_tree("Canciones", "canciones")
    plan.add_tree("Impro", "impro")
    plan.add_sessions()
    if args.only:
        plan.keep(args.only)
    total = sum(p.stat().st_size for p in plan.files.values())
    print(f"Library: {len(plan.files)} files ({total / 1e9:.2f} GB) and {len(plan.sessions)} sessions")
    if plan.missing:
        print(f"  ⚠ {len(set(plan.missing))} session samples are not on the Mac (e.g. {plan.missing[0]})")

    remote = hub.manifest()
    expected = {}        # rel in the hub → sha
    conflicts = []
    sent, skipped, sent_bytes = 0, 0, 0

    todo = []
    for rel, src in sorted(plan.files.items()):
        sha = sha256_file(src)
        expected[rel] = sha
        have = remote.get(rel)
        if have and have["sha256"] == sha:
            skipped += 1
        elif have:
            conflicts.append(rel)
            print(f"  ✗ {rel}: the hub has other content (never overwritten; rename it with _vN)")
        elif args.dry_run:
            print(f"  · would upload {rel}")
        else:
            todo.append((rel, src, sha))

    # Files are independent of each other: several uploads at once. Sessions go after them.
    with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        running = {pool.submit(hub.put, rel, path=src, sha=sha): (rel, src) for rel, src, sha in todo}
        try:
            for f in as_completed(running):
                rel, src = running[f]
                code, body = f.result()
                if code == 409:
                    conflicts.append(rel)
                    print(f"  ✗ {rel}: 409 {body[:120]!r}")
                    continue
                if code not in (200, 201):
                    raise SystemExit(f"{rel}: {code} {body[:200]!r}")
                sent += 1
                sent_bytes += src.stat().st_size
                if sent % 50 == 0:
                    print(f"  … {sent}/{len(todo)} ({sent_bytes / 1e6:.0f} MB uploaded)", flush=True)
        except BaseException:
            pool.shutdown(wait=False, cancel_futures=True)
            raise

    versions = []
    for rel, data in sorted(plan.sessions.items()):
        sha = hashlib.sha256(data).hexdigest()
        # Is this same session already there, under its name or some _vN?
        stem = rel[:-len(".json")]
        same = [r for r, f in remote.items() if f["sha256"] == sha
                and (r == rel or re.fullmatch(re.escape(stem) + r"(_v\d+)?\.json", r))]
        if same:
            expected[same[0]] = sha
            skipped += 1
            continue
        target = rel if rel not in remote else next_version(rel, set(remote) | set(expected))
        if args.dry_run:
            print(f"  · would upload {target}")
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
        print("Dry run: nothing was uploaded.")
        return 0

    # Check: everything expected is in the hub with the same hash.
    after = hub.manifest()
    bad = [r for r, s in expected.items() if r not in conflicts and after.get(r, {}).get("sha256") != s]
    print(f"Uploaded {sent} ({sent_bytes / 1e6:.0f} MB), already there {skipped}, conflicts {len(conflicts)}")
    for v in versions:
        print(f"  changed session, uploaded as {v}")
    if bad:
        print(f"✗ {len(bad)} files do not match on the hub: {bad[:3]}")
        return 1
    print(f"HUB ✓ {len(expected) - len(conflicts)} files checked by sha256")
    return 1 if conflicts else 0


if __name__ == "__main__":
    sys.exit(main())
