# Scan server

Receives scan zips from the app, runs `pipeline/reconstruct.py` on them one at a
time, and serves the resulting GLB. Standard library only (Python 3.10+), no pip.

```bash
export SCANNER_TOKEN=$(openssl rand -hex 16)   # clients must send this
SCANNER_HOST=0.0.0.0 python3 server/server.py  # needs docker + the scanner-pipeline image, or colmap/openmvs on PATH
```

| Route | |
|---|---|
| `POST /uploads?quality=…&size=N` | start a **resumable** upload → `201 {"id","offset":0}` |
| `PUT /uploads/<id>` + `Upload-Offset: K` | send bytes K… (≤ 32 MB) → `{"offset"}`; at `offset == size` the job is queued. Wrong K → `409 {"offset"}` |
| `GET /uploads/<id>` | `{"offset","size"}`: how much the server has, to resume after a drop |
| `POST /jobs?quality=low\|medium\|high` | single-shot upload, body = scan zip → `202 {"id"}` (no resume) |
| `POST /jobs/<id>/retry[?restart=1]` | re-queue a failed job: continues from the last finished stage, or from scratch with `restart=1` |
| `DELETE /jobs/<id>` | remove a job and its files (not while running) |
| `GET /jobs`, `GET /jobs/<id>` | status: `queued` `running` `done` `failed` (+ `stage`, `error`) |
| `GET /jobs/<id>/model.glb` · `preview.png` · `log` | results |
| `GET /health` | no auth |

Env: `SCANNER_DATA` (default `server/data`), `SCANNER_PORT` (8080), `SCANNER_HOST`
(127.0.0.1), `SCANNER_MAX_UPLOAD_MB` (2048), `SCANNER_PIPELINE`.

- Jobs are stored in `<data>/<id>/`; state survives restarts and interrupted jobs are
  re-queued (the pipeline skips finished stages). Large intermediates (`work/mvs`) are
  deleted when a job finishes.
- No TLS: put it behind a reverse proxy (Caddy/nginx) for anything beyond a trusted LAN.
  The app allows plain HTTP so a LAN server works, but then the token travels in clear.
- Partial resumable uploads are kept across restarts and dropped after 24 h. Finished jobs are
  never pruned automatically; delete them from the app's server screen or with `DELETE /jobs/<id>`.

```bash
python3 server/test_server.py   # uses a stub pipeline; ~10 s
```

Checked with the real pipeline: 3 South Building photos → `done` in ~45 s, GLB + preview
served. Not yet checked: a full-size scan through the server, or two uploads queueing.
