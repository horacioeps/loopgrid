# LoopGrid hub (optional)

A small server, Python standard library only, that keeps your songs and sessions so the iPad can download them, and serves the links made with “Compartir › Enlace”.

- `loopgrid_hub.py`: the service. It listens on `127.0.0.1:8796`; put an HTTPS proxy in front (`hub.example.com.conf` is an Apache example, `loopgrid-hub.service` a systemd unit).
- `hub_push.py`: uploads `~/Music/LoopGrid` from the Mac.
- `test_hub.py`: the tests.

```bash
export LOOPGRID_HUB_TOKENS="ipad:$(openssl rand -hex 24),mac:$(openssl rand -hex 24)"
LOOPGRID_HUB_ROOT=~/loopgrid-hub python3 loopgrid_hub.py
```

One token per device. On the Mac, put yours in `~/.config/loopgrid/hub.env`:

```
LOOPGRID_HUB_URL=https://hub.example.com
LOOPGRID_HUB_TOKEN=…
```

Everything needs a token except shared links (`/v1/c/<id>`): whoever has the link can see that clip. Links can't be guessed, ask search engines not to index them, expire after 30 days and can be removed earlier from the app.
