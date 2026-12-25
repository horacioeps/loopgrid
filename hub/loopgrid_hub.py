#!/usr/bin/env python3
"""HUB de LoopGrid: almacén central de canciones, sesiones e impros en el VPS.

El iPad (modo Autónomo) y el Mac bajan y suben ficheros por HTTPS con un token. Apache hace
de proxy con Let's Encrypt; este servicio solo escucha en 127.0.0.1. Solo biblioteca estándar.

    LOOPGRID_HUB_TOKENS="ipad:XXXX,mac:YYYY" python3 loopgrid_hub.py

Variables:
    LOOPGRID_HUB_ROOT     raíz del almacén (por defecto /home/loopgrid/hub)
    LOOPGRID_HUB_PORT     puerto en 127.0.0.1 (por defecto 8796)
    LOOPGRID_HUB_HOST     dirección de escucha (por defecto 127.0.0.1)
    LOOPGRID_HUB_TOKENS   «aparato:token» separados por comas; un token por aparato, así se
                          puede retirar uno sin tocar los demás y el log dice quién pide
    LOOPGRID_HUB_MAX_MB   tamaño máximo de una subida (por defecto 2000; Apache corta en 2 GB)

Endpoints (todos con «Authorization: Bearer <token>», menos los dos públicos de abajo):
    GET  /v1/health           estado, ficheros y bytes
    GET  /v1/manifest         lista: ruta relativa, tamaño, sha256, fecha
    GET  /v1/file/<ruta>      descarga, con Range (reanudable)
    GET  /v1/flac/<ruta>      la copia FLAC de un WAV/AIFF (sin pérdida, ~45 % menos), con Range;
                              el manifiesto la anuncia en «flac»: {size, sha256}
    HEAD /v1/file/<ruta>      lo mismo sin cuerpo
    PUT  /v1/file/<ruta>      subida atómica con X-Sha256; nunca sobrescribe (409 si existe
                              con otro contenido; las versiones van con _vN en el nombre)
    PUT  /v1/share/<nombre>   un trozo .mp4 o .m4a para compartir, con X-Sha256 y, si se quiere,
                              X-Title; devuelve {id, page, expires}. Caduca solo (SHARE_DAYS)
    DELETE /v1/share/<id>     retira ese enlace al momento
  Públicos, sin token (quien tenga el enlace, que no se puede adivinar ni sale en buscadores):
    GET  /v1/c/<id>           la página con el reproductor
    GET  /v1/c/<id>/media     el vídeo o el audio, con Range

Dentro de la raíz: canciones/<carpeta>/…, sesiones/*.json, impro/, otros/, externos/, ipad/, kits/,
mashups/*.json (los mashups del iPad, con su ficha «mashup»: {"kind": "columnas"…}) y
grabaciones/<aparato>/*.wav (el botón ● REC del iPad).
Nada que empiece por «.» se ve ni se puede pedir (ahí van .cache, .tmp y .flac).

Copias FLAC: un hilo convierte cada WAV/AIFF a .flac/<ruta>.flac con ffmpeg y solo la da por
buena si el audio decodificado es idéntico bit a bit (md5 de las muestras); si no (WAV en coma
flotante, por ejemplo) deja .flac/<ruta>.no y se sirve solo el original.
"""

import hashlib
import hmac
import html
import json
import os
import queue
import re
import secrets
import shutil
import stat
import subprocess
import sys
import threading
import time
import unicodedata
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TOP_DIRS = {"canciones", "sesiones", "impro", "otros", "externos", "ipad", "kits", "mashups", "grabaciones"}
EXTENSIONS = {"wav", "wave", "aif", "aiff", "aifc", "flac", "mp3", "m4a", "caf", "ogg", "json", "md", "txt"}
CHUNK = 1 << 20
SHARE_TYPES = {"mp4": "video/mp4", "m4a": "audio/mp4"}
SHARE_DAYS = 30
SHARE_MAX_BYTES = 100 << 20
SHARE_MAX_COUNT = 200
SHARE_ID = re.compile(r"[A-Za-z0-9_-]{22}")
LOSSLESS = {"wav", "wave", "aif", "aiff", "aifc"}


def log(msg, **kv):
    extra = " ".join(f"{k}={v}" for k, v in kv.items())
    print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg} {extra}".rstrip(), flush=True)


def parse_tokens(raw):
    """«ipad:abc,mac:def» → {token: aparato}. Un token suelto vale como «todos»."""
    tokens = {}
    for part in (raw or "").split(","):
        part = part.strip()
        if not part:
            continue
        name, sep, tok = part.partition(":")
        if not sep:
            name, tok = "todos", part
        tok = tok.strip()
        if len(tok) < 16:
            raise SystemExit(f"token de «{name}» demasiado corto (mínimo 16 caracteres)")
        tokens[tok] = name.strip() or "?"
    return tokens


class HubStore:
    """El almacén en disco: rutas seguras, huellas cacheadas y escrituras sin pisar."""

    def __init__(self, root):
        os.umask(0o077)
        self.root = os.path.realpath(root)
        os.makedirs(self.root, mode=0o700, exist_ok=True)
        os.chmod(self.root, 0o700)
        for d in (".cache", ".tmp", ".flac", ".share"):
            os.makedirs(os.path.join(self.root, d), mode=0o700, exist_ok=True)
        self.cache_path = os.path.join(self.root, ".cache", "sha256.json")
        self.lock = threading.Lock()
        self.write_lock = threading.Lock()
        try:
            with open(self.cache_path, encoding="utf-8") as f:
                self.cache = json.load(f)
        except (OSError, ValueError):
            self.cache = {}
        # Restos de subidas cortadas.
        tmp = os.path.join(self.root, ".tmp")
        for n in os.listdir(tmp):
            try:
                os.unlink(os.path.join(tmp, n))
            except OSError:
                pass

    # Rutas ---------------------------------------------------------------------------

    @staticmethod
    def clean(rel):
        """Ruta relativa válida (NFC, sin «..», sin ocultos, sin barras raras) o None."""
        if not rel or "\x00" in rel or "\\" in rel or len(rel) > 1024:
            return None
        rel = unicodedata.normalize("NFC", rel)
        if rel.startswith("/"):
            return None
        parts = rel.split("/")
        if any(p in ("", ".", "..") or p.startswith(".") or len(p.encode()) > 255 for p in parts):
            return None
        if any(ord(c) < 32 for c in rel):
            return None
        return "/".join(parts)

    def resolve(self, rel):
        """Ruta absoluta dentro de la raíz, sin enlaces por el camino, o None."""
        rel = self.clean(rel)
        if rel is None:
            return None
        path = self.root
        for p in rel.split("/"):
            path = os.path.join(path, p)
            if os.path.islink(path):
                return None
        real = os.path.realpath(path)
        if real != path or not real.startswith(self.root + os.sep):
            return None
        return path

    # Huellas -------------------------------------------------------------------------

    @staticmethod
    def sha256_file(path):
        h = hashlib.sha256()
        with open(path, "rb") as f:
            while True:
                b = f.read(CHUNK)
                if not b:
                    break
                h.update(b)
        return h.hexdigest()

    def sha_of(self, rel, st):
        key = f"{st.st_size}:{st.st_mtime_ns}"
        with self.lock:
            hit = self.cache.get(rel)
            if hit and hit[0] == key:
                return hit[1]
        digest = self.sha256_file(os.path.join(self.root, rel))
        with self.lock:
            self.cache[rel] = [key, digest]
        return digest

    def save_cache(self):
        with self.lock:
            data = json.dumps(self.cache)
        tmp = self.cache_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(data)
        os.replace(tmp, self.cache_path)

    def manifest(self):
        files = []
        seen = set()
        for dirpath, dirnames, filenames in os.walk(self.root):
            dirnames[:] = sorted(d for d in dirnames if not d.startswith(".")
                                 and not os.path.islink(os.path.join(dirpath, d)))
            for n in sorted(filenames):
                if n.startswith("."):
                    continue
                full = os.path.join(dirpath, n)
                st = os.lstat(full)
                if not stat.S_ISREG(st.st_mode):
                    continue
                rel = os.path.relpath(full, self.root).replace(os.sep, "/")
                seen.add(rel)
                entry = {"path": rel, "size": st.st_size, "sha256": self.sha_of(rel, st),
                         "modified": round(st.st_mtime, 3)}
                fl = self.flac_path(rel)
                try:
                    fst = os.stat(fl)
                    if stat.S_ISREG(fst.st_mode) and fst.st_mtime >= st.st_mtime:
                        key = ".flac/" + rel + ".flac"
                        seen.add(key)
                        entry["flac"] = {"size": fst.st_size, "sha256": self.sha_of(key, fst)}
                except OSError:
                    pass
                files.append(entry)
        with self.lock:
            for gone in set(self.cache) - seen:
                del self.cache[gone]
        self.save_cache()
        return files

    # Copias FLAC ---------------------------------------------------------------------

    def flac_path(self, rel):
        return os.path.join(self.root, ".flac", rel + ".flac")

    def needs_flac(self, rel):
        if rel.rsplit(".", 1)[-1].lower() not in LOSSLESS:
            return False
        src = os.path.join(self.root, rel)
        fl = self.flac_path(rel)
        for done in (fl, fl[:-5] + ".no"):
            try:
                if os.stat(done).st_mtime >= os.stat(src).st_mtime:
                    return False
            except OSError:
                pass
        return True

    @staticmethod
    def pcm_md5(path):
        out = subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-i", path, "-map", "0:a:0", "-f", "md5", "-"],
                             capture_output=True, text=True, timeout=600)
        return out.stdout.strip() if out.returncode == 0 else None

    def make_flac(self, rel):
        """Convierte un WAV/AIFF; True si la copia es idéntica al original."""
        src = os.path.join(self.root, rel)
        fl = self.flac_path(rel)
        os.makedirs(os.path.dirname(fl), mode=0o700, exist_ok=True)
        tmp = os.path.join(self.root, ".tmp", hashlib.sha1(rel.encode()).hexdigest() + ".flac")
        ok = False
        try:
            r = subprocess.run(["nice", "-n", "15", "ffmpeg", "-v", "error", "-nostdin", "-y", "-i", src,
                                "-map", "0:a:0", "-c:a", "flac", "-compression_level", "8", tmp],
                               capture_output=True, timeout=600)
            if r.returncode == 0:
                a, b = self.pcm_md5(src), self.pcm_md5(tmp)
                ok = a is not None and a == b
                if ok and os.path.getsize(tmp) < os.path.getsize(src):
                    os.replace(tmp, fl)
                else:
                    ok = False
        except (OSError, subprocess.SubprocessError):
            ok = False
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
        if not ok:
            with open(fl[:-5] + ".no", "w") as f:
                f.write("no es idéntico sin pérdida o no ocupa menos\n")
        return ok

    def flac_all(self, todo):
        """Hilo de fondo: convierte lo que llegue a la cola (rutas) o, con None, todo lo que falte."""
        if not shutil.which("ffmpeg"):
            log("sin ffmpeg: no hay copias FLAC")
            return
        while True:
            item = todo.get()
            rels = [item] if item else []
            if item is None:
                for dirpath, dirnames, filenames in os.walk(self.root):
                    dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
                    for n in sorted(filenames):
                        if not n.startswith("."):
                            rels.append(os.path.relpath(os.path.join(dirpath, n), self.root).replace(os.sep, "/"))
            done = bad = 0
            t = time.time()
            for rel in rels:
                if self.needs_flac(rel):
                    if self.make_flac(rel):
                        done += 1
                    else:
                        bad += 1
            if done or bad:
                log("copias FLAC", hechas=done, sin_copia=bad, segundos=round(time.time() - t, 1))

    # Trozos compartidos: .share/<id>/{media, info.json}; fuera del manifiesto ----------

    def share_dir(self, sid):
        return os.path.join(self.root, ".share", sid) if SHARE_ID.fullmatch(sid or "") else None

    def share_info(self, sid):
        """La ficha de un enlace vivo, o None si no existe o ya caducó."""
        d = self.share_dir(sid)
        if d is None:
            return None
        try:
            with open(os.path.join(d, "info.json"), encoding="utf-8") as f:
                info = json.load(f)
        except (OSError, ValueError):
            return None
        return info if info["expires"] > time.time() else None

    def unshare(self, sid):
        d = self.share_dir(sid)
        if d is None or not os.path.isdir(d):
            return False
        shutil.rmtree(d)
        return True

    def purge_shares(self):
        """Borra los caducados y los restos sin ficha de hace más de un día. Devuelve cuántos quedan."""
        base, left = os.path.join(self.root, ".share"), 0
        for sid in os.listdir(base):
            if self.share_info(sid):
                left += 1
                continue
            d = os.path.join(base, sid)
            try:
                if os.path.exists(os.path.join(d, "info.json")) or os.stat(d).st_mtime < time.time() - 86400:
                    self.unshare(sid)
            except OSError:
                pass
        return left

    def share(self, name, title, stream, length, want_sha):
        """Guarda un trozo con un id al azar. Devuelve (código, ficha o texto)."""
        ext = name.rsplit(".", 1)[-1].lower() if "." in name else ""
        if ext not in SHARE_TYPES:
            return 415, "solo .mp4 o .m4a"
        if not 0 < length <= SHARE_MAX_BYTES:
            return 413, f"demasiado grande (máximo {SHARE_MAX_BYTES >> 20} MB)"
        if self.purge_shares() >= SHARE_MAX_COUNT:
            return 507, f"ya hay {SHARE_MAX_COUNT} enlaces vivos: retira alguno"
        sid = secrets.token_urlsafe(16)
        d = self.share_dir(sid)
        os.mkdir(d, 0o700)
        ok = False
        try:
            h = hashlib.sha256()
            left = length
            with open(os.path.join(d, "media"), "xb") as f:
                while left > 0:
                    b = stream.read(min(CHUNK, left))
                    if not b:
                        return 400, "subida cortada"
                    h.update(b)
                    f.write(b)
                    left -= len(b)
            if h.hexdigest() != want_sha:
                return 422, "la huella no cuadra"
            title = "".join(c for c in title if ord(c) >= 32).strip()[:120]
            info = {"id": sid, "title": title, "type": SHARE_TYPES[ext], "expires": int(time.time()) + SHARE_DAYS * 86400}
            with open(os.path.join(d, "info.json"), "w", encoding="utf-8") as f:
                json.dump(info, f, ensure_ascii=False)
            ok = True
            return 201, info
        finally:
            if not ok:
                self.unshare(sid)

    # Subidas -------------------------------------------------------------------------

    def put(self, rel, stream, length, want_sha):
        """Escribe aparte, comprueba la huella y enlaza sin pisar. Devuelve (código, texto)."""
        rel = self.clean(rel)
        if rel is None or rel.split("/")[0] not in TOP_DIRS or "/" not in rel:
            return 400, "ruta no válida"
        ext = rel.rsplit(".", 1)[-1].lower() if "." in rel.rsplit("/", 1)[-1] else ""
        if ext not in EXTENSIONS:
            return 415, f"extensión no admitida: .{ext}"
        target = self.resolve(rel)
        if target is None:
            return 400, "ruta no válida"
        fd, tmp = None, None
        try:
            tmp = os.path.join(self.root, ".tmp", f"{os.getpid()}-{threading.get_ident()}-{time.time_ns()}")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            h = hashlib.sha256()
            left = length
            while left > 0:
                b = stream.read(min(CHUNK, left))
                if not b:
                    return 400, "subida cortada"
                h.update(b)
                os.write(fd, b)
                left -= len(b)
            os.fsync(fd)
            os.close(fd)
            fd = None
            got = h.hexdigest()
            if got != want_sha:
                return 422, f"la huella no cuadra: llegó {got}"
            with self.write_lock:
                if os.path.lexists(target):
                    if not os.path.isfile(target) or os.path.islink(target):
                        return 409, "ya existe y no es un fichero"
                    if self.sha_of(rel, os.stat(target)) == got:
                        return 200, "ya estaba igual"
                    return 409, "ya existe con otro contenido: súbelo como _vN"
                # Carpetas una a una, sin seguir enlaces.
                d = self.root
                for p in rel.split("/")[:-1]:
                    d = os.path.join(d, p)
                    if os.path.islink(d):
                        return 400, "ruta no válida"
                    try:
                        os.mkdir(d, 0o700)
                    except FileExistsError:
                        if not os.path.isdir(d):
                            return 409, "en el camino hay un fichero"
                # link() no pisa nunca: si alguien llegó antes, falla.
                try:
                    os.link(tmp, target)
                except FileExistsError:
                    return 409, "ya existe con otro contenido: súbelo como _vN"
                os.chmod(target, 0o600)
                st = os.stat(target)
                with self.lock:
                    self.cache[rel] = [f"{st.st_size}:{st.st_mtime_ns}", got]
            self.save_cache()
            return 201, "guardado"
        finally:
            if fd is not None:
                os.close(fd)
            if tmp and os.path.exists(tmp):
                os.unlink(tmp)


SHARE_PAGE = """<!DOCTYPE html>
<html lang="es"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow, noarchive">
<title>{title}</title>
<meta property="og:title" content="{title}"><meta property="og:site_name" content="LoopGrid">
<style>
:root {{ color-scheme: dark }}
body {{ margin: 0; min-height: 100vh; display: flex; flex-direction: column; align-items: center;
  justify-content: center; gap: 18px; background: #16171a; color: #ececee; font: 16px -apple-system, system-ui, sans-serif }}
h1 {{ font-size: 20px; font-weight: 600; margin: 0; padding: 0 16px; text-align: center; overflow-wrap: anywhere }}
video {{ max-width: min(92vw, 720px); max-height: 74vh; border-radius: 10px }}
audio {{ width: min(92vw, 520px) }}
p {{ margin: 0; font-size: 13px; color: #9a9ba1 }}
</style></head><body>
<h1>{title}</h1>
{player}
<p>Hecho con LoopGrid · disponible hasta el {until}</p>
</body></html>
"""


def share_page(info):
    src = f"/v1/c/{info['id']}/media"
    player = (f'<video src="{src}" controls playsinline preload="metadata"></video>' if info["type"].startswith("video")
              else f'<audio src="{src}" controls preload="metadata"></audio>')
    return SHARE_PAGE.format(title=html.escape(info["title"] or "LoopGrid"), player=player,
                             until=time.strftime("%d-%m-%Y", time.localtime(info["expires"]))).encode()


RANGE_RE = re.compile(r"^bytes=(\d*)-(\d*)$")


def make_handler(store, tokens, max_bytes, flac_queue=None):
    class Handler(BaseHTTPRequestHandler):
        server_version = "LoopGridHub/1"
        sys_version = ""
        protocol_version = "HTTP/1.1"
        who = "-"

        def log_message(self, fmt, *args):
            pass

        def log_request(self, code="-", size="-"):
            fwd = self.headers.get("X-Forwarded-For", "") if self.headers else ""
            log(f"{self.command} {urllib.parse.unquote(self.path)[:200]}", code=code, quien=self.who,
                ip=fwd.split(",")[0].strip() or self.client_address[0])

        def reply(self, code, body, ctype="application/json; charset=utf-8", headers=None):
            data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(data)

        def error(self, code, msg):
            self.reply(code, {"error": msg})

        def authorized(self):
            auth = self.headers.get("Authorization", "")
            if not auth.startswith("Bearer "):
                return False
            given = auth[7:].strip().encode()
            ok = None
            # Comparación en tiempo constante contra todos (no se corta al primero).
            for tok, name in tokens.items():
                if hmac.compare_digest(given, tok.encode()):
                    ok = name
            if ok:
                self.who = ok
            return ok is not None

        def route(self):
            path = urllib.parse.urlsplit(self.path).path
            if path.startswith("/v1/file/"):
                return "file", urllib.parse.unquote(path[len("/v1/file/"):], errors="strict")
            if path.startswith("/v1/share/"):
                return "share", urllib.parse.unquote(path[len("/v1/share/"):], errors="strict")
            if path.startswith("/v1/c/"):
                return "c", path[len("/v1/c/"):]
            if path.startswith("/v1/flac/"):
                return "flac", urllib.parse.unquote(path[len("/v1/flac/"):], errors="strict")
            return path, None

        def guard(self):
            if not self.authorized():
                # El cuerpo de un PUT sin permiso no se lee: se cierra la conexión.
                self.close_connection = True
                self.error(401, "falta el token o no vale")
                return False
            return True

        def do_GET(self):
            self.handle_get(head=False)

        def do_HEAD(self):
            self.handle_get(head=True)

        def handle_get(self, head):
            try:
                kind, rel = self.route()
            except UnicodeDecodeError:
                return self.error(400, "ruta no válida")
            if kind == "c":
                return self.handle_shared(rel, head)
            if not self.guard():
                return
            if kind == "/v1/health":
                files = store.manifest()
                return self.reply(200, {"ok": True, "files": len(files), "bytes": sum(f["size"] for f in files),
                                        "device": self.who})
            if kind == "/v1/manifest":
                files = store.manifest()
                return self.reply(200, {"version": 1, "generated": time.time(), "files": files})
            if kind not in ("file", "flac"):
                return self.error(404, "no existe")
            full = store.resolve(rel)
            if full is None:
                return self.error(400, "ruta no válida")
            key = store.clean(rel)
            if kind == "flac":
                full = store.flac_path(key)
                key = ".flac/" + key + ".flac"
                if not os.path.realpath(full).startswith(os.path.join(store.root, ".flac") + os.sep) or os.path.islink(full):
                    return self.error(400, "ruta no válida")
            try:
                st = os.stat(full)
            except OSError:
                return self.error(404, "no existe")
            if not stat.S_ISREG(st.st_mode):
                return self.error(404, "no existe")
            sha = store.sha_of(key, st)
            self.send_file(full, st, head, "application/octet-stream", {"ETag": f'"{sha}"', "X-Sha256": sha})

        def handle_shared(self, rest, head):
            """Lo público: la página de un trozo compartido y su vídeo o audio."""
            sid, _, what = rest.partition("/")
            info = store.share_info(sid)
            private = {"X-Robots-Tag": "noindex, nofollow, noarchive", "Referrer-Policy": "no-referrer",
                       "X-Content-Type-Options": "nosniff"}
            if info is None or what not in ("", "media"):
                return self.reply(404, "Este enlace no existe o ya ha caducado.\n".encode(), "text/plain; charset=utf-8", private)
            if what == "":
                private["Content-Security-Policy"] = "default-src 'none'; media-src 'self'; style-src 'unsafe-inline'"
                return self.reply(200, share_page(info), "text/html; charset=utf-8", private)
            full = os.path.join(store.share_dir(sid), "media")
            try:
                st = os.stat(full)
            except OSError:
                return self.error(404, "no existe")
            self.send_file(full, st, head, info["type"], dict(private, **{"Cache-Control": "private, max-age=3600"}))

        def send_file(self, full, st, head, ctype, headers):
            size = st.st_size
            start, end = 0, size - 1
            code = 200
            rng = self.headers.get("Range")
            if rng:
                m = RANGE_RE.match(rng.strip())
                if not m or (not m.group(1) and not m.group(2)):
                    return self.reply(416, {"error": "rango no válido"}, headers={"Content-Range": f"bytes */{size}"})
                if m.group(1):
                    start = int(m.group(1))
                    end = min(int(m.group(2)), size - 1) if m.group(2) else size - 1
                else:
                    n = int(m.group(2))
                    start = max(size - n, 0)
                if start >= size or start > end:
                    return self.reply(416, {"error": "rango fuera del fichero"}, headers={"Content-Range": f"bytes */{size}"})
                code = 206
            length = end - start + 1 if size else 0
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(length))
            self.send_header("Accept-Ranges", "bytes")
            for k, v in headers.items():
                self.send_header(k, v)
            self.send_header("Last-Modified", self.date_time_string(st.st_mtime))
            if code == 206:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()
            if head or length == 0:
                return
            with open(full, "rb") as f:
                f.seek(start)
                left = length
                while left > 0:
                    b = f.read(min(CHUNK, left))
                    if not b:
                        break
                    self.wfile.write(b)
                    left -= len(b)

        def do_PUT(self):
            try:
                kind, rel = self.route()
            except UnicodeDecodeError:
                self.close_connection = True
                return self.error(400, "ruta no válida")
            if not self.guard():
                return
            if kind not in ("file", "share"):
                self.close_connection = True
                return self.error(404, "no existe")
            want = (self.headers.get("X-Sha256") or "").strip().lower()
            if not re.fullmatch(r"[0-9a-f]{64}", want):
                self.close_connection = True
                return self.error(400, "falta X-Sha256")
            if self.headers.get("Transfer-Encoding"):
                self.close_connection = True
                return self.error(411, "hace falta Content-Length")
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                self.close_connection = True
                return self.error(411, "hace falta Content-Length")
            if length < 0 or length > max_bytes:
                self.close_connection = True
                return self.error(413, f"demasiado grande (máximo {max_bytes // (1 << 20)} MB)")
            if kind == "share":
                title = urllib.parse.unquote(self.headers.get("X-Title") or "")
                code, info = store.share(rel, title, self.rfile, length, want)
                if code != 201:
                    self.close_connection = True
                    return self.error(code, info)
                return self.reply(201, dict(info, page=f"/v1/c/{info['id']}"))
            code, msg = store.put(rel, self.rfile, length, want)
            if code in (200, 201) and flac_queue is not None:
                flac_queue.put(store.clean(rel))
            if code >= 400:
                self.close_connection = True
            self.reply(code, {"path": store.clean(rel), "result": msg} if code < 400 else {"error": msg})

        def do_POST(self):
            self.close_connection = True
            self.error(405, "método no admitido")

        def do_DELETE(self):
            self.close_connection = True
            try:
                kind, rel = self.route()
            except UnicodeDecodeError:
                return self.error(400, "ruta no válida")
            if not self.guard():
                return
            # Solo se borran trozos compartidos: lo demás del almacén, nunca.
            if kind != "share":
                return self.error(405, "método no admitido")
            if not store.unshare(rel):
                return self.error(404, "no existe")
            self.reply(200, {"result": "retirado"})

    return Handler


def main():
    root = os.environ.get("LOOPGRID_HUB_ROOT", "/home/loopgrid/hub")
    host = os.environ.get("LOOPGRID_HUB_HOST", "127.0.0.1")
    port = int(os.environ.get("LOOPGRID_HUB_PORT", "8796"))
    max_mb = int(os.environ.get("LOOPGRID_HUB_MAX_MB", "2000"))
    tokens = parse_tokens(os.environ.get("LOOPGRID_HUB_TOKENS", ""))
    if not tokens:
        raise SystemExit("falta LOOPGRID_HUB_TOKENS («ipad:token,mac:token»)")
    store = HubStore(root)
    flac_queue = queue.Queue()
    server = ThreadingHTTPServer((host, port), make_handler(store, tokens, max_mb << 20, flac_queue))
    server.daemon_threads = True
    log("hub en marcha", root=store.root, escucha=f"{host}:{port}", aparatos=",".join(sorted(set(tokens.values()))))

    # Las huellas de lo que haya, calculadas ya: el primer manifiesto no espera a leer GB.
    def warm():
        t = time.time()
        files = store.manifest()
        log("huellas al día", ficheros=len(files), segundos=round(time.time() - t, 1))
    threading.Thread(target=warm, daemon=True).start()

    # Los trozos compartidos caducados se borran aunque nadie los pida.
    def expire():
        while True:
            store.purge_shares()
            time.sleep(6 * 3600)
    threading.Thread(target=expire, daemon=True).start()
    if os.environ.get("LOOPGRID_HUB_FLAC", "1") != "0":
        flac_queue.put(None)   # al arrancar, lo que falte
        threading.Thread(target=store.flac_all, args=(flac_queue,), daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    sys.exit(main())
