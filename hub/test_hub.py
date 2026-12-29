#!/usr/bin/env python3
"""HUB tests: starts loopgrid_hub.py in a temp dir with random tokens and tests
permissions, uploads without overwriting, ranges, hashes, bad paths and first upload (hub_push.py).

    python3 hub/test_hub.py
"""

import hashlib
import http.client
import json
import os
import secrets
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.parse
from pathlib import Path

HERE = Path(__file__).resolve().parent
SERVER = HERE / "loopgrid_hub.py"
PUSH = HERE / "hub_push.py"


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def sha(b):
    return hashlib.sha256(b).hexdigest()


class HubTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix="lghub-"))
        cls.root = cls.tmp / "hub"
        cls.port = free_port()
        cls.ipad = secrets.token_urlsafe(32)
        cls.mac = secrets.token_urlsafe(32)
        env = dict(os.environ, LOOPGRID_HUB_ROOT=str(cls.root), LOOPGRID_HUB_PORT=str(cls.port),
                   LOOPGRID_HUB_TOKENS=f"ipad:{cls.ipad},mac:{cls.mac}", LOOPGRID_HUB_MAX_MB="4")
        cls.log = open(cls.tmp / "hub.log", "w")
        cls.proc = subprocess.Popen([sys.executable, str(SERVER)], env=env, stdout=cls.log, stderr=subprocess.STDOUT)
        for _ in range(100):
            try:
                socket.create_connection(("127.0.0.1", cls.port), timeout=0.2).close()
                break
            except OSError:
                time.sleep(0.05)
        else:
            raise RuntimeError("el hub no arranca")

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(5)
        cls.log.close()
        if os.environ.get("KEEP"):
            print("log:", cls.tmp / "hub.log")
        else:
            shutil.rmtree(cls.tmp, ignore_errors=True)

    # Ayudas --------------------------------------------------------------------------

    def req(self, method, path, body=None, headers=None, token="ipad"):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        h = dict(headers or {})
        if token:
            h["Authorization"] = "Bearer " + {"ipad": self.ipad, "mac": self.mac}.get(token, token)
        c.request(method, path, body=body, headers=h)
        r = c.getresponse()
        data = r.read()
        hdrs = dict(r.getheaders())
        c.close()
        return r.status, data, hdrs

    def put(self, rel, data, digest=None, **kw):
        return self.req("PUT", "/v1/file/" + urllib.parse.quote(rel), body=data,
                        headers={"X-Sha256": digest or sha(data)}, **kw)

    def manifest(self):
        code, body, _ = self.req("GET", "/v1/manifest")
        self.assertEqual(code, 200)
        return {f["path"]: f for f in json.loads(body)["files"]}

    # Pruebas -------------------------------------------------------------------------

    def test_01_auth(self):
        self.assertEqual(self.req("GET", "/v1/health", token=None)[0], 401)
        self.assertEqual(self.req("GET", "/v1/health", token="x" * 43)[0], 401)
        self.assertEqual(self.req("GET", "/v1/manifest", headers={"Authorization": "Basic abc"}, token=None)[0], 401)
        self.assertEqual(self.req("GET", "/v1/file/sesiones/a.json", token=None)[0], 401)
        self.assertEqual(self.put("sesiones/a.json", b"{}", token=None)[0], 401)
        code, body, _ = self.req("GET", "/v1/health")
        self.assertEqual(code, 200)
        self.assertEqual(json.loads(body)["device"], "ipad")
        self.assertEqual(json.loads(self.req("GET", "/v1/health", token="mac")[1])["device"], "mac")

    def test_02_put_and_no_overwrite(self):
        data = os.urandom(300_000)
        code, body, _ = self.put("canciones/prueba_v1/Batería 1 120 bpm.wav", data)
        self.assertEqual(code, 201, body)
        self.assertEqual(self.put("canciones/prueba_v1/Batería 1 120 bpm.wav", data)[0], 200)  # igual: vale
        self.assertEqual(self.put("canciones/prueba_v1/Batería 1 120 bpm.wav", b"otra cosa")[0], 409)
        code, got, h = self.req("GET", "/v1/file/" + urllib.parse.quote("canciones/prueba_v1/Batería 1 120 bpm.wav"))
        self.assertEqual((code, got, h["X-Sha256"]), (200, data, sha(data)))
        # Hash that doesn't match, no hash, nothing in the hub.
        self.assertEqual(self.put("sesiones/mala.json", b"{}", digest="0" * 64)[0], 422)
        self.assertEqual(self.req("PUT", "/v1/file/sesiones/sin.json", body=b"{}")[0], 400)
        self.assertNotIn("sesiones/mala.json", self.manifest())
        self.assertEqual(os.listdir(self.root / ".tmp"), [])

    def test_02b_grabaciones(self):
        # What the iPad's ● REC button records: grabaciones/<aparato>/<sesión> AAAA-MM-DD HHMM.wav.
        rel = "grabaciones/iPad/tema 2026-11-27 1830.wav"
        data = os.urandom(20_000)
        self.assertEqual(self.put(rel, data)[0], 201)
        self.assertEqual(self.put(rel, data)[0], 200)            # the same one again: not duplicated
        self.assertEqual(self.put(rel, b"otra toma")[0], 409)    # another with that name: _vN
        self.assertEqual(self.put("grabaciones/iPad/tema 2026-11-27 1830_v2.wav", b"otra toma")[0], 201)
        self.assertEqual(self.manifest()[rel]["sha256"], sha(data))
        self.assertEqual(self.put("grabaciones/x.exe", b"abc")[0], 415)

    def test_03_manifest(self):
        data = b'{"bpm": 120}'
        self.assertEqual(self.put("sesiones/Una sesión_v1.json", data)[0], 201)
        m = self.manifest()
        f = m["sesiones/Una sesión_v1.json"]
        self.assertEqual((f["size"], f["sha256"]), (len(data), sha(data)))
        self.assertGreater(f["modified"], time.time() - 60)
        self.assertFalse(any(p.startswith(".") for p in m))
        # Change from outside (with another date): the cached hash is renewed.
        p = self.root / "sesiones" / "Una sesión_v1.json"
        p.write_bytes(b'{"bpm": 121}')
        os.utime(p, (time.time() + 5, time.time() + 5))
        self.assertEqual(self.manifest()["sesiones/Una sesión_v1.json"]["sha256"], sha(b'{"bpm": 121}'))

    def test_04_range(self):
        data = bytes(range(256)) * 400
        rel = "impro/rango.m4a"
        self.assertEqual(self.put(rel, data)[0], 201)
        url = "/v1/file/" + rel
        code, got, h = self.req("GET", url, headers={"Range": "bytes=100-199"})
        self.assertEqual((code, got, h["Content-Range"]), (206, data[100:200], f"bytes 100-199/{len(data)}"))
        code, got, _ = self.req("GET", url, headers={"Range": "bytes=50000-"})
        self.assertEqual((code, got), (206, data[50000:]))
        code, got, _ = self.req("GET", url, headers={"Range": "bytes=-10"})
        self.assertEqual((code, got), (206, data[-10:]))
        code, got, _ = self.req("GET", url, headers={"Range": f"bytes=100-{len(data) * 2}"})
        self.assertEqual((code, got), (206, data[100:]))
        self.assertEqual(self.req("GET", url, headers={"Range": f"bytes={len(data)}-"})[0], 416)
        self.assertEqual(self.req("GET", url, headers={"Range": "bytes=abc"})[0], 416)
        # Resume: in chunks it comes out the same.
        parts = b"".join(self.req("GET", url, headers={"Range": f"bytes={a}-{a + 9999}"})[1] for a in range(0, len(data), 10000))
        self.assertEqual(sha(parts), sha(data))
        code, got, h = self.req("HEAD", url)
        self.assertEqual((code, got, int(h["Content-Length"])), (200, b"", len(data)))

    def test_05_bad_paths(self):
        outside = self.tmp / "secreto.wav"
        outside.write_bytes(b"secreto")
        (self.root / "canciones").mkdir(exist_ok=True)
        os.symlink(outside, self.root / "canciones" / "enlace.wav")
        os.symlink(self.tmp, self.root / "otros")
        for bad in ["../secreto.wav", "canciones/../../secreto.wav", "%2e%2e/secreto.wav", "canciones/%2e%2e/%2e%2e/secreto.wav",
                    ".cache/sha256.json", "canciones/enlace.wav", "otros/secreto.wav", "%2Fetc%2Fpasswd", "canciones//x.wav",
                    "canciones/a%00b.wav", "canciones\\x.wav"]:
            code = self.req("GET", "/v1/file/" + bad)[0]
            self.assertIn(code, (400, 404), bad)
        for bad in ["../x.wav", "canciones/../../x.wav", ".tmp/x.wav", "otros/x.wav", "canciones/enlace.wav",
                    "raro/x.wav", "x.wav", "canciones/x.exe", "canciones/.oculto.wav", "/abs/x.wav"]:
            code = self.put(bad, b"abc")[0]
            self.assertIn(code, (400, 409, 415), bad)
        self.assertFalse((self.tmp / "x.wav").exists())
        m = self.manifest()
        self.assertFalse(any("enlace" in p or p.startswith("otros/") for p in m), list(m))
        os.unlink(self.root / "canciones" / "enlace.wav")
        os.unlink(self.root / "otros")

    def test_06_size_limit(self):
        # Cut off at the header, without reading the body.
        s = socket.create_connection(("127.0.0.1", self.port))
        s.sendall((f"PUT /v1/file/canciones/g/grande.wav HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {self.ipad}\r\n"
                   f"X-Sha256: {'a' * 64}\r\nContent-Length: {5 << 20}\r\n\r\n").encode())
        self.assertIn(b" 413 ", s.recv(200))
        s.close()

    def test_07_permissions(self):
        self.assertEqual(stat.S_IMODE(os.stat(self.root).st_mode), 0o700)
        for dirpath, dirnames, filenames in os.walk(self.root):
            for d in dirnames:
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(dirpath, d)).st_mode), 0o700, d)
            for f in filenames:
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(dirpath, f)).st_mode) & 0o077, 0, f)

    def test_08_concurrent_same_name(self):
        # Ten uploads at once with different contents: one wins and the rest get 409.
        import threading
        codes = []
        def one(i):
            codes.append(self.put("ipad/sesiones/carrera_v1.json", f'{{"i": {i}}}'.encode())[0])
        ts = [threading.Thread(target=one, args=(i,)) for i in range(10)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        self.assertEqual(sorted(codes), [201] + [409] * 9)

    def test_09_push(self):
        lib = self.tmp / "Music" / "LoopGrid"
        song = lib / "Canciones" / "tema_v1"
        song.mkdir(parents=True)
        wavs = {}
        for n in ["tema Bajo 1 100 bpm Cm 4c.wav", "tema Batería 1 100 bpm 4c.wav"]:
            wavs[n] = os.urandom(50_000)
            (song / n).write_bytes(wavs[n])
        (song / "informe.md").write_text("# informe")
        (lib / "Impro").mkdir()
        (lib / "Impro" / "tema · semilla 1_v1.m4a").write_bytes(os.urandom(2000))
        (lib / "Otra").mkdir()
        (lib / "Otra" / "Guitarra.wav").write_bytes(os.urandom(3000))
        ext = self.tmp / "Ableton" / "User Library"
        ext.mkdir(parents=True)
        (ext / "Kick 808.wav").write_bytes(os.urandom(1000))
        (lib / "Sesiones").mkdir()
        session = {"bpm": 100, "key": "Cm", "masterDb": 0, "quantum": 4, "tracks": [], "slots": [
            {"track": 0, "scene": 0, "path": str(song / "tema Bajo 1 100 bpm Cm 4c.wav"), "kind": "loop"},
            {"track": 1, "scene": 0, "path": str(song / "tema Batería 1 100 bpm 4c.wav"), "kind": "loop"},
            {"track": 2, "scene": 0, "path": str(lib / "Otra" / "Guitarra.wav"), "kind": "loop"},
            {"track": 3, "scene": 0, "path": str(ext / "Kick 808.wav"), "kind": "oneShot"},
            {"track": 4, "scene": 0, "path": "/no/existe.wav", "kind": "loop"}]}
        src = lib / "Sesiones" / "tema (v1).json"
        src.write_text(json.dumps(session))
        before = src.read_bytes()

        env = dict(os.environ, LOOPGRID_HUB_TOKEN=self.mac)
        run = lambda: subprocess.run([sys.executable, str(PUSH), "--url", f"http://127.0.0.1:{self.port}", "--library", str(lib)],
                                     env=env, capture_output=True, text=True, timeout=60)
        r = run()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(src.read_bytes(), before)  # the original is not touched
        m = self.manifest()
        for n, b in wavs.items():
            self.assertEqual(m[f"canciones/tema_v1/{n}"]["sha256"], sha(b))
        self.assertIn("canciones/tema_v1/informe.md", m)
        self.assertIn("impro/tema · semilla 1_v1.m4a", m)
        self.assertIn("otros/Otra/Guitarra.wav", m)
        digest = hashlib.sha256(str(ext / "Kick 808.wav").encode()).hexdigest()[:24]
        self.assertIn(f"externos/Kick 808 [{digest}].wav", m)
        hs = json.loads(self.req("GET", "/v1/file/" + urllib.parse.quote("sesiones/tema (v1).json"))[1])
        paths = [s["path"] for s in hs["slots"]]
        self.assertEqual(paths[:4], ["canciones/tema_v1/tema Bajo 1 100 bpm Cm 4c.wav", "canciones/tema_v1/tema Batería 1 100 bpm 4c.wav",
                                     "otros/Otra/Guitarra.wav", f"externos/Kick 808 [{digest}].wav"])
        self.assertEqual(hs["hub"]["origen"]["otros/Otra/Guitarra.wav"]["mac"], str(lib / "Otra" / "Guitarra.wav"))
        self.assertIn("are not on the Mac", r.stdout)

        # Again: nothing new.
        r = run()
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("Uploaded 0", r.stdout)

        # Session changed on the Mac: goes as _v2, without overwriting the hub one.
        session["bpm"] = 101
        src.write_text(json.dumps(session))
        r = run()
        self.assertEqual(r.returncode, 0, r.stdout)
        m = self.manifest()
        self.assertIn("sesiones/tema (v1)_v2.json", m)
        self.assertEqual(json.loads(self.req("GET", "/v1/file/" + urllib.parse.quote("sesiones/tema (v1).json"))[1])["bpm"], 100)

        # A sample changed under the same name: conflict, not overwritten, exits with error.
        (song / "tema Bajo 1 100 bpm Cm 4c.wav").write_bytes(os.urandom(50_000))
        r = run()
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn("conflicts 1", r.stdout)
        self.assertEqual(self.manifest()["canciones/tema_v1/tema Bajo 1 100 bpm Cm 4c.wav"]["sha256"], sha(wavs["tema Bajo 1 100 bpm Cm 4c.wav"]))

        # Invalid token.
        bad = subprocess.run([sys.executable, str(PUSH), "--url", f"http://127.0.0.1:{self.port}", "--library", str(lib)],
                             env=dict(os.environ, LOOPGRID_HUB_TOKEN="z" * 40), capture_output=True, text=True, timeout=60)
        self.assertNotEqual(bad.returncode, 0)

    def test_11_mashups(self):
        data = json.dumps({"bpm": 136, "mashup": {"kind": "columnas"}}).encode()
        self.assertEqual(self.put("mashups/A x B.json", data)[0], 201)
        self.assertEqual(self.put("mashups/A x B.json", data)[0], 200)
        self.assertEqual(self.put("mashups/A x B.json", b'{"otra": 1}')[0], 409)  # never overwritten: _vN
        self.assertEqual(self.put("mashups/A x B_v2.json", b'{"otra": 1}')[0], 201)
        m = self.manifest()
        self.assertEqual(m["mashups/A x B.json"]["sha256"], sha(data))
        self.assertIn("mashups/A x B_v2.json", m)

    def test_10_log(self):
        self.log.flush()
        text = (self.tmp / "hub.log").read_text()
        self.assertIn("hub running", text)
        self.assertIn("who=ipad", text)
        self.assertNotIn(self.ipad, text)  # the token doesn't show in the log


    def test_90_share(self):
        data = os.urandom(200_000)
        def up(name="trozo.mp4", body=data, digest=None, title="Título <b>&", **kw):
            return self.req("PUT", "/v1/share/" + name, body=body, headers={
                "X-Sha256": digest or sha(body), "X-Title": urllib.parse.quote(title)}, **kw)
        self.assertEqual(up(token=None)[0], 401)
        self.assertEqual(up(name="trozo.html")[0], 415)
        self.assertEqual(up(digest="0" * 64)[0], 422)
        self.assertEqual(list((self.root / ".share").iterdir()), [])          # nothing half done
        code, body, _ = up()
        self.assertEqual(code, 201, body)
        info = json.loads(body)
        page = info["page"]
        # Public with the link; no search engines and with the title escaped.
        code, body, h = self.req("GET", page, token=None)
        self.assertEqual(code, 200)
        self.assertIn("Título &lt;b&gt;&amp;".encode(), body)
        self.assertNotIn(b"<b>", body)
        self.assertIn("noindex", h["X-Robots-Tag"])
        code, body, h = self.req("GET", page + "/media", token=None)
        self.assertEqual((code, body, h["Content-Type"]), (200, data, "video/mp4"))
        code, body, _ = self.req("GET", page + "/media", token=None, headers={"Range": "bytes=100-199"})
        self.assertEqual((code, body), (206, data[100:200]))
        # Nothing else opens without a token, nor can the id be used to get out of its folder.
        for bad in ("/v1/c/", "/v1/c/../manifest", "/v1/c/" + "a" * 22, page + "/info.json", page + "/../../.cache/sha256.json",
                    "/v1/c/%2e%2e/media", "/v1/c"):
            self.assertIn(self.req("GET", bad, token=None)[0], (401, 404), bad)
        self.assertEqual(self.req("DELETE", "/v1/share/" + info["id"], token=None)[0], 401)
        self.assertEqual(self.req("DELETE", "/v1/file/sesiones/a.json")[0], 405)
        self.assertFalse(any(".share" in p for p in self.manifest()))
        # Expired: no longer visible, and deleted on its own on the next upload.
        f = self.root / ".share" / info["id"] / "info.json"
        f.write_text(json.dumps(dict(info, expires=1)))
        self.assertEqual(self.req("GET", page, token=None)[0], 404)
        self.assertEqual(self.req("GET", page + "/media", token=None)[0], 404)
        other = json.loads(up(name="a.m4a")[1])
        self.assertFalse(f.exists())
        self.assertIn(b"<audio", self.req("GET", other["page"], token=None)[1])
        # Retirado a mano.
        self.assertEqual(self.req("DELETE", "/v1/share/" + other["id"])[0], 200)
        self.assertEqual(self.req("GET", other["page"], token=None)[0], 404)


if __name__ == "__main__":
    unittest.main(verbosity=2)
