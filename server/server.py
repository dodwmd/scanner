#!/usr/bin/env python3
"""Scan sync + reconstruction job server. Standard library only.

Photos are synced one file at a time (rsync-like, over plain HTTP; there is no zip upload):

  POST /scans?quality=check|low|medium|high   body: manifest (JSON, below)
       -> 201 {"id", "missing": [names], "partial": {name: bytes already held}, "have", "total", "bytes_missing"}
       creates the job
  POST /scans/<id>/manifest                   body: manifest -> 200 same shape. Replaces the wanted file
       set: files no longer listed are deleted, changed files are re-requested. Job must not be queued/running.
  GET  /scans/<id>/files?name=N               -> {"offset", "size"}  bytes of file N the server holds
  PUT  /scans/<id>/files?name=N  Upload-Offset: K, body = bytes K..end of the file
       -> 200 {"offset", "complete", "missing": n}. The bytes go to a temp file; when the size matches, the
       sha256 must match the manifest, then the file is renamed into place (atomic). A cut connection keeps
       the valid prefix: ask GET .../files for the offset and continue. Wrong K -> 409 {"offset"}; wrong
       checksum -> 422 (temp file dropped, resend from 0).
  POST /scans/<id>/build[?quality=Q]          -> 202 {"id"}; 409 {"missing": [...]} unless every file is here.
       Reconstruction is always a full run over the synced files (stages are only skipped when retrying
       an unchanged scan).

Manifest: {"files": [{"name": "images/IMG_0001.jpg" | "session.json", "size": bytes, "sha256": hex}, ...]}
Names are validated (no paths, no dots first); at most MAX_FILES files, MAX_FILE_BYTES per file, MAX_UPLOAD_MB
in total. Low disk answers 507.

  GET  /jobs                           -> list of jobs
  GET  /jobs/<id>                      -> {"status": uploading|queued|running|done|failed, "stage", "error", ...}
  GET  /jobs/<id>/model.glb            -> the textured mesh (once done)
  GET  /jobs/<id>/model_small.glb      -> phone-friendly copy (small textures), 404 if none
  GET  /jobs/<id>/model_obj.zip        -> OBJ + MTL + textures for desktop tools, 404 if none
  GET  /jobs/<id>/preview.png          -> preview render (if produced)
  GET  /jobs/<id>/log                  -> pipeline output (text)
  POST /jobs/<id>/retry[?restart=1]    -> re-queue a failed job: continues from the last finished
                                          stage, or starts from scratch with restart=1
  DELETE /jobs/<id>                    -> remove a job and its files (not while running)
  GET  /status, GET /health

Auth: if SCANNER_TOKEN is set, every route except /health needs
`Authorization: Bearer <token>`.

Env: SCANNER_DATA (default ./data), SCANNER_MAX_UPLOAD_MB (default 2048),
SCANNER_RETENTION_DAYS (default 0 = keep forever: finished jobs older than this are deleted hourly),
SCANNER_PIPELINE (default ../pipeline/reconstruct.py), SCANNER_PORT (8080),
SCANNER_HOST (127.0.0.1; use 0.0.0.0 behind a TLS proxy).
Jobs run one at a time; state lives in <data>/<id>/job.json and survives restarts.
"""
import hashlib, hmac, json, os, queue, re, secrets, shutil, signal, socket, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs

QUALITIES = ("check", "low", "medium", "high")
ID_RE = re.compile(r"^[0-9a-f]{16}$")
UPLOAD_TTL = 24 * 3600  # never-built scans with no activity for this long are dropped
MAX_FILES = 2000
MAX_FILE_BYTES = 64 << 20  # one photo
MAX_MANIFEST_BYTES = 2 << 20
API_VERSION = 3  # bump when the app must be newer/older to talk to this server
FREE_MARGIN = 3  # refuse a sync unless the disk has this many times the missing bytes free (photos + work)
NAME_RE = re.compile(r"^(?:session\.json|images/[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.(?i:jpe?g|png))$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")
STAGE_RE = re.compile(r"\] \$ (?:\S*/)?(\S+)(?: (\S+))?")


class Store:
    """Job state on disk plus a single-worker queue."""

    retention_days = 0

    def __init__(self, data: Path, pipeline: Path):
        self.data, self.pipeline = data, pipeline
        self.data.mkdir(parents=True, exist_ok=True)
        self.q = queue.Queue()
        self.lock = threading.Lock()
        self.stopping = False
        self.file_locks = {}
        self.writers = {}  # jid+name -> connection of the request now receiving that file
        self._recover()
        threading.Thread(target=self._worker, daemon=True).start()

    def dir(self, jid): return self.data / jid

    def read(self, jid):
        try:
            return json.loads((self.dir(jid) / "job.json").read_text())
        except (OSError, ValueError):
            return None

    def write(self, jid, **changes):
        with self.lock:
            job = self.read(jid) or {"id": jid}
            job.update(changes)
            tmp = self.dir(jid) / "job.json.tmp"
            tmp.write_text(json.dumps(job))
            tmp.replace(self.dir(jid) / "job.json")
            return job

    def list(self):
        jobs = [j for d in self.data.iterdir() if ID_RE.match(d.name) and (j := self.read(d.name))]
        return sorted(jobs, key=lambda j: j.get("created", 0), reverse=True)

    def _recover(self):
        for j in sorted(self.list(), key=lambda j: j.get("created", 0)):
            if j["status"] == "uploading":
                idle = time.time() - j.get("touched", j.get("created", 0))
                if idle > UPLOAD_TTL:
                    shutil.rmtree(self.dir(j["id"]), ignore_errors=True)
                continue
            if j["status"] == "running":
                # a pipeline from before the restart may still be alive: two on one work dir corrupt it
                self.stop_pipeline(j["id"], j)
                self.write(j["id"], status="queued", pid=None, pgid=None)  # finished stages are skipped
                j["status"] = "queued"
            if j["status"] == "queued":
                self.q.put(j["id"])

    # ---- synced scan files -------------------------------------------------------------------------
    # <job>/manifest.json  what the app wants the server to hold: {name: {"size", "sha256"}}
    # <job>/done.json      files that arrived complete and verified: same shape
    # <job>/scan/          session.json and images/ (what the pipeline reads)
    # <job>/parts/         temp files of uploads in progress

    def scan_dir(self, jid): return self.dir(jid) / "scan"

    def _json_file(self, jid, name):
        try:
            return json.loads((self.dir(jid) / name).read_text())
        except (OSError, ValueError):
            return {}

    def _save_json(self, jid, name, obj):
        d = self.dir(jid)
        tmp = d / (name + ".tmp")
        tmp.write_text(json.dumps(obj))
        tmp.replace(d / name)

    def file_lock(self, jid):
        with self.lock:
            return self.file_locks.setdefault(jid, threading.Lock())

    def sync_state(self, jid):
        """What is still missing for this scan: {"missing": [names], "have", "total", "bytes_missing"}."""
        want, done = self._json_file(jid, "manifest.json"), self._json_file(jid, "done.json")
        missing = sorted(n for n, m in want.items() if done.get(n) != m or not (self.scan_dir(jid) / n).is_file())
        partial = {}  # bytes of a half-received file already here: the client continues from there
        for n in missing:
            p = self.part_path(jid, n)
            if p.exists() and 0 < p.stat().st_size < want[n]["size"]:
                partial[n] = p.stat().st_size
        return {"missing": missing, "have": len(want) - len(missing), "total": len(want), "partial": partial,
                "bytes_missing": sum(want[n]["size"] - partial.get(n, 0) for n in missing)}

    def set_manifest(self, jid, files):
        """Make [files] the wanted set: drop files that are no longer wanted or have changed. Returns sync_state."""
        with self.file_lock(jid):
            old, done = self._json_file(jid, "manifest.json"), self._json_file(jid, "done.json")
            scan = self.scan_dir(jid)
            for n in list(done):
                if files.get(n) != done[n]:  # removed from the scan, or edited: the stored copy is stale
                    try:
                        (scan / n).unlink()
                    except OSError:
                        pass
                    del done[n]
            for n in {p.name for p in (self.dir(jid) / "parts").glob("*.part")} if (self.dir(jid) / "parts").is_dir() else ():
                if n[:-5].replace("__", "/", 1) not in files:
                    try:
                        (self.dir(jid) / "parts" / n).unlink()
                    except OSError:
                        pass
            img = scan / "images"
            if img.is_dir():  # nothing the app did not list may linger for the next build
                for p in img.iterdir():
                    if f"images/{p.name}" not in files:
                        try:
                            p.unlink()
                        except OSError:
                            pass
            self._save_json(jid, "done.json", done)
            self._save_json(jid, "manifest.json", files)
        self.write(jid, touched=time.time(), photos=sum(1 for n in files if n.startswith("images/")))
        return self.sync_state(jid)

    def part_path(self, jid, name):
        return self.dir(jid) / "parts" / (name.replace("/", "__") + ".part")

    def manifest_hash(self, jid):
        return hashlib.sha256(json.dumps(self._json_file(jid, "manifest.json"), sort_keys=True).encode()).hexdigest()

    def prepare_build(self, jid, quality=None):
        """Queue a build of the synced files. Returns an error dict, or None when queued."""
        with self.lock:
            job = self.read(jid)
            if not job:
                return {"error": "no such job", "code": 404}
            if job["status"] not in ("uploading", "done", "failed"):
                return {"error": f"job is {job['status']}", "code": 409}
        st = self.sync_state(jid)
        if not st["total"] or not any(n.startswith("images/") for n in self._json_file(jid, "manifest.json")):
            return {"error": "the scan has no photos", "code": 400}
        if st["missing"]:
            return {"error": f"{len(st['missing'])} file(s) have not arrived yet", "missing": st["missing"], "code": 409}
        h = self.manifest_hash(jid)
        if job.get("built_hash") != h:
            shutil.rmtree(self.dir(jid) / "work", ignore_errors=True)  # different photos: a full run
        changes = {"built_hash": h, "finished": None, "error": None, "stage": None, "touched": time.time()}
        if quality:
            changes["quality"] = quality
        self.write(jid, **changes)
        self.enqueue(jid)
        return None

    def _is_our_pipeline(self, jid, pid):
        """True only if `pid` is alive and its command line names this job's directory (guards pid reuse)."""
        if not isinstance(pid, int) or pid <= 1:
            return False
        try:
            raw = Path(f"/proc/{pid}/cmdline").read_bytes()
        except OSError:
            try:
                raw = subprocess.run(["ps", "-o", "args=", "-p", str(pid)], capture_output=True).stdout
            except OSError:
                return False
        return str(self.dir(jid)).encode() in raw

    def stop_pipeline(self, jid, job=None, grace=10.0):
        """Terminate the pipeline recorded for this job (whole process group), then its containers."""
        job = job or self.read(jid) or {}
        pid, pgid = job.get("pid"), job.get("pgid") or job.get("pid")
        if self._is_our_pipeline(jid, pid):
            for sig in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(pgid, sig)
                except (ProcessLookupError, PermissionError):
                    break
                end = time.time() + (grace if sig == signal.SIGTERM else 3)
                while time.time() < end and self._is_our_pipeline(jid, pid):
                    time.sleep(0.1)
                if not self._is_our_pipeline(jid, pid):
                    break
        self._stop_containers(jid)

    @staticmethod
    def _stop_containers(jid):
        """Stop containers the pipeline started for this job (labelled scanner-job=<id>)."""
        docker = shutil.which("docker")
        if not docker:
            return
        try:
            ids = subprocess.run([docker, "ps", "-q", "--filter", f"label=scanner-job={jid}"],
                                 capture_output=True, text=True, timeout=20).stdout.split()
            if ids:
                subprocess.run([docker, "stop", "-t", "5", *ids], capture_output=True, timeout=60)
        except (OSError, subprocess.SubprocessError):
            pass

    def shutdown(self):
        """Stop the running pipeline so a restart does not orphan it; the job resumes on the next start."""
        self.stopping = True
        for j in self.list():
            if j["status"] == "running":
                self.stop_pipeline(j["id"], j)
                self.write(j["id"], status="queued", pid=None, pgid=None)

    def history(self):
        try:
            return json.loads((self.data / "timings.json").read_text())
        except (OSError, ValueError):
            return []

    def record_history(self, entry):
        with self.lock:
            h = (self.history() + [entry])[-50:]
            tmp = self.data / "timings.json.tmp"
            tmp.write_text(json.dumps(h))
            tmp.replace(self.data / "timings.json")

    def prune(self, days, now=None):
        """Delete finished (done/failed) jobs older than [days] days. Returns how many were removed.
        Running, queued and unfinished uploads are never touched."""
        if not days or days <= 0:
            return 0
        cutoff = (now or time.time()) - days * 86400
        n = 0
        for j in self.list():
            if j["status"] in ("done", "failed") and (j.get("finished") or j.get("created", 0)) < cutoff:
                shutil.rmtree(self.dir(j["id"]), ignore_errors=True)
                n += 1
        return n

    def counts(self):
        c = {"queued": 0, "running": 0, "done": 0, "failed": 0, "uploading": 0}
        for j in self.list():
            c[j["status"]] = c.get(j["status"], 0) + 1
        return c

    def free_bytes(self):
        return shutil.disk_usage(self.data).free

    def retry(self, jid, restart=False):
        """Re-queue a failed job. Returns an error string, or None on success."""
        with self.lock:
            job = self.read(jid)
            if not job:
                return "no such job"
            if job["status"] != "failed":
                return f"job is {job['status']}, only failed jobs can be retried"
        if self.sync_state(jid)["missing"] or not self.sync_state(jid)["total"]:
            return "the uploaded scan is gone; upload it again"
        if restart or self.read(jid).get("built_hash") != self.manifest_hash(jid):
            shutil.rmtree(self.dir(jid) / "work", ignore_errors=True)
            self.write(jid, built_hash=self.manifest_hash(jid))
        with open(self.dir(jid) / "log.txt", "ab") as f:
            f.write(f"\n=== retry ({'from scratch' if restart else 'continuing'}) ===\n".encode())
        self.write(jid, status="queued", error=None, stage=None, finished=None)
        self.q.put(jid)
        return None

    def new_job(self, quality):
        jid = secrets.token_hex(8)
        self.dir(jid).mkdir(parents=True)
        self.write(jid, status="uploading", quality=quality, created=time.time(), stage=None, error=None)
        return jid

    def enqueue(self, jid):
        self.write(jid, status="queued")
        self.q.put(jid)

    def _worker(self):
        while True:
            jid = self.q.get()
            if self.stopping:
                continue
            try:
                self._run(jid)
            except Exception as e:  # never let the worker die
                self.write(jid, status="failed", error=f"internal error: {e}")

    def _run(self, jid):
        job = self.read(jid)
        if not job:
            return
        d = self.dir(jid)
        state = self.sync_state(jid)
        if state["missing"] or not state["total"]:  # never build from a partial scan
            self.write(jid, status="failed", finished=time.time(), eta=None, error="the scan is incomplete: upload it again")
            return
        photos = self.read(jid).get("photos")
        self.write(jid, status="running", started=time.time(), error=None, photos=photos, eta=None)
        cmd = [sys.executable, str(self.pipeline), str(self.scan_dir(jid) / "images"), str(d / "work"),
               "--quality", job["quality"], "--preview"]
        with open(d / "log.txt", "ab") as log:
            env = {**os.environ, "SCANNER_JOB": jid}  # the pipeline labels its containers with this
            p = subprocess.Popen(cmd, stdout=log, stderr=subprocess.STDOUT, env=env, start_new_session=True)
            self.write(jid, pid=p.pid, pgid=p.pid)
            stages, cur, cur_start = [], None, time.time()
            while p.poll() is None:
                st = self._stage(d / "log.txt")
                if st != cur:
                    if cur:
                        stages.append([cur, round(time.time() - cur_start, 1)])
                    cur, cur_start = st, time.time()
                eta = estimate_remaining(self.history(), job["quality"], photos, cur, time.time() - cur_start)
                self.write(jid, stage=st, eta=eta)
                time.sleep(2)
            if cur:
                stages.append([cur, round(time.time() - cur_start, 1)])
        if self.stopping:  # server is shutting down: shutdown() already re-queued the job
            return
        model = d / "work" / "model.glb"
        if p.returncode == 0 and model.exists():
            try:  # written by the "check" quality: how much of the mesh the photos cover
                coverage = json.loads((d / "work" / "coverage.json").read_text())
            except (OSError, ValueError):
                coverage = None
            try:  # what happened to the photos: used / blurry / stray fragments
                report = json.loads((d / "work" / "report.json").read_text())
            except (OSError, ValueError):
                report = None
            small = d / "work" / "model_small.glb"
            obj = d / "work" / "model_obj.zip"
            if photos and stages and "=== retry" not in (d / "log.txt").read_text(errors="replace"):
                self.record_history({"quality": job["quality"], "photos": photos, "stages": stages})
            self.write(jid, status="done", eta=None, pid=None, pgid=None, finished=time.time(), stage="done", coverage=coverage,
                       report=report, size=model.stat().st_size,
                       small_size=small.stat().st_size if small.exists() else None,
                       obj_size=obj.stat().st_size if obj.exists() else None,
                       has_preview=(d / "work" / "preview.png").exists())
            shutil.rmtree(d / "work" / "mvs", ignore_errors=True)  # big intermediates
        else:
            self.write(jid, status="failed", finished=time.time(), eta=None, pid=None, pgid=None,
                       error=self._error(d / "log.txt", p.returncode))

    @staticmethod
    def _tail(path, n=4096):
        try:
            with open(path, "rb") as f:
                f.seek(0, 2)
                f.seek(max(0, f.tell() - n))
                return f.read().decode("utf-8", "replace")
        except OSError:
            return ""

    def _stage(self, log):
        last = None
        for m in STAGE_RE.finditer(self._tail(log)):
            last = " ".join(x for x in m.groups() if x and not x.startswith("-"))
        return last

    def _error(self, log, code):
        for line in reversed(self._tail(log).splitlines()):
            if line.strip():
                return f"exit {code}: {line.strip()[:500]}"
        return f"exit {code}"


def estimate_remaining(history, quality, photos, stage, stage_elapsed):
    """Seconds left in a running job, from earlier finished jobs of the same quality, or None.

    history: [{"quality", "photos", "stages": [[name, seconds], ...]}] oldest first. Stage time is taken as
    proportional to the number of photos (median seconds per photo over the history). Needs at least
    one earlier job that went through the current stage."""
    rows = [h for h in history if h.get("quality") == quality and h.get("photos")][-15:]
    if not rows or not photos or not stage:
        return None
    per = {}  # stage -> [seconds per photo]
    for h in rows:
        for name, secs in h["stages"]:
            per.setdefault(name, []).append(secs / h["photos"])
    if stage not in per:
        return None
    rate = {k: sorted(v)[len(v) // 2] * photos for k, v in per.items()}
    order = [name for name, _ in rows[-1]["stages"]]
    left = max(0.0, rate[stage] - stage_elapsed)
    if stage in order:
        left += sum(rate.get(n, 0.0) for n in order[order.index(stage) + 1:])
    return int(left)


class Handler(BaseHTTPRequestHandler):
    store: Store = None
    token = None
    max_upload = 2 << 30
    server_version = "scanner/1"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authed(self):
        if not self.token:
            return True
        got = self.headers.get("Authorization", "")
        return hmac.compare_digest(got.encode(), f"Bearer {self.token}".encode())

    def _file(self, path: Path, ctype):
        if not path.is_file():
            return self._json(404, {"error": "not found"})
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(path.stat().st_size))
        self.end_headers()
        with open(path, "rb") as f:
            shutil.copyfileobj(f, self.wfile)

    def _public(self, j):
        out = {k: v for k, v in j.items() if k not in ("path", "built_hash", "touched")}
        if j.get("status") == "uploading":  # how far the photo sync got, so a reopened app can show it
            want = self.store._json_file(j["id"], "manifest.json")
            missing = set(self.store.sync_state(j["id"])["missing"])
            out["photos_total"] = sum(1 for n in want if n.startswith("images/"))
            out["photos_have"] = sum(1 for n in want if n.startswith("images/") and n not in missing)
        return out

    def do_GET(self):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]
        if parts == ["health"]:
            return self._json(200, {"ok": True, "api": API_VERSION})
        if not self._authed():
            return self._json(401, {"error": "unauthorized"})
        if parts == ["status"]:
            c = self.store.counts()
            return self._json(200, {
                "api": API_VERSION, "queued": c["queued"], "running": c["running"], "jobs": sum(c.values()),
                "free_bytes": self.store.free_bytes(), "max_upload": self.max_upload,
                "retention_days": self.store.retention_days})
        if len(parts) == 3 and parts[0] == "scans" and ID_RE.match(parts[1]) and parts[2] == "files":
            name = parse_qs(urlparse(self.path).query).get("name", [""])[0]
            want = self.store._json_file(parts[1], "manifest.json")
            if not self.store.read(parts[1]) or name not in want:
                return self._json(404, {"error": "no such file in this scan"})
            if self.store._json_file(parts[1], "done.json").get(name) == want[name]:
                return self._json(200, {"offset": want[name]["size"], "size": want[name]["size"]})
            part = self.store.part_path(parts[1], name)
            return self._json(200, {"offset": part.stat().st_size if part.exists() else 0, "size": want[name]["size"]})
        if parts == ["jobs"]:
            return self._json(200, [self._public(j) for j in self.store.list()])
        if len(parts) >= 2 and parts[0] == "jobs" and ID_RE.match(parts[1]):
            job = self.store.read(parts[1])
            if not job:
                return self._json(404, {"error": "no such job"})
            d = self.store.dir(parts[1])
            if len(parts) == 2:
                return self._json(200, self._public(job))
            if len(parts) == 3:
                if parts[2] == "model.glb":
                    if job["status"] != "done":
                        return self._json(409, {"error": f"job is {job['status']}"})
                    return self._file(d / "work" / "model.glb", "model/gltf-binary")
                if parts[2] == "model_small.glb":
                    if job["status"] != "done" or not (d / "work" / "model_small.glb").exists():
                        return self._json(404, {"error": "no small model"})
                    return self._file(d / "work" / "model_small.glb", "model/gltf-binary")
                if parts[2] == "model_obj.zip":
                    if job["status"] != "done" or not (d / "work" / "model_obj.zip").exists():
                        return self._json(404, {"error": "no OBJ export"})
                    return self._file(d / "work" / "model_obj.zip", "application/zip")
                if parts[2] == "preview.png":
                    return self._file(d / "work" / "preview.png", "image/png")
                if parts[2] == "log":
                    return self._file(d / "log.txt", "text/plain; charset=utf-8")
        self._json(404, {"error": "not found"})

    timeout = 120  # a stalled client must not hold a worker thread (or a file lock) forever

    def do_PUT(self):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]
        if not self._authed():
            return self._json(401, {"error": "unauthorized"})
        if len(parts) != 3 or parts[0] != "scans" or not ID_RE.match(parts[1]) or parts[2] != "files":
            return self._json(404, {"error": "not found"})
        jid, name = parts[1], parse_qs(url.query).get("name", [""])[0]
        try:
            length = int(self.headers.get("Content-Length", ""))
            start = int(self.headers.get("Upload-Offset", ""))
        except ValueError:
            return self._json(400, {"error": "Content-Length and Upload-Offset required"})
        job = self.store.read(jid)
        want = self.store._json_file(jid, "manifest.json").get(name) if job else None
        if want is None:
            return self._json(404, {"error": "no such file in this scan"})
        if job["status"] in ("queued", "running"):
            return self._json(409, {"error": f"job is {job['status']}"})
        size = want["size"]
        if length < 0 or start < 0 or start + length > size:
            return self._json(400, {"error": "bytes exceed the size in the manifest"})
        key = jid + name
        lock = self.store.file_lock(key)
        if not lock.acquire(blocking=False):
            # The same client coming back after its connection died (a phone that lost signal, an app
            # that was killed) while the server still waits on the dead socket: the newest request wins.
            # Whatever the old one stored is a valid prefix, and it never gets to write again.
            old = self.store.writers.get(key)
            if old is not None:
                try:
                    old.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
            if not lock.acquire(timeout=5):
                return self._json(409, {"error": "this file is being received by another request"})
        self.store.writers[key] = self.connection
        try:
            if self.store._json_file(jid, "done.json").get(name) == want:  # already complete: idempotent
                return self._json(200, {"offset": size, "complete": True, "missing": len(self.store.sync_state(jid)["missing"])})
            part = self.store.part_path(jid, name)
            have = part.stat().st_size if part.exists() else 0
            if start != have:
                return self._json(409, {"error": "offset mismatch", "offset": have})
            if self.store.free_bytes() < length + (1 << 20):
                return self._json(507, {"error": "the server is low on disk space; free some space or ask the operator"})
            part.parent.mkdir(exist_ok=True)
            left = length
            try:
                with open(part, "ab") as f:
                    while left:
                        chunk = self.rfile.read1(min(1 << 20, left))  # whatever has arrived, so a cut keeps every byte received
                        if not chunk:
                            return  # client went away: the bytes so far are a valid prefix
                        f.write(chunk)
                        f.flush()  # visible to a resume check even while the upload is still going
                        left -= len(chunk)
            except OSError:
                return
            have += length
            if have < size:
                self.store.write(jid, touched=time.time())
                return self._json(200, {"offset": have, "complete": False})
            h = hashlib.sha256()
            with open(part, "rb") as f:
                for block in iter(lambda: f.read(1 << 20), b""):
                    h.update(block)
            if h.hexdigest() != want["sha256"]:
                part.unlink(missing_ok=True)
                return self._json(422, {"error": "checksum mismatch: send the file again", "offset": 0})
            dest = self.store.scan_dir(jid) / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            part.replace(dest)  # atomic: the pipeline never sees half a photo
            with self.store.file_lock(jid):
                done = self.store._json_file(jid, "done.json")
                done[name] = want
                self.store._save_json(jid, "done.json", done)
            self.store.write(jid, touched=time.time())
            return self._json(200, {"offset": size, "complete": True, "missing": len(self.store.sync_state(jid)["missing"])})
        finally:
            if self.store.writers.get(key) is self.connection:
                del self.store.writers[key]
            lock.release()

    def do_DELETE(self):
        parts = [p for p in urlparse(self.path).path.split("/") if p]
        if not self._authed():
            return self._json(401, {"error": "unauthorized"})
        if len(parts) != 2 or parts[0] != "jobs" or not ID_RE.match(parts[1]):
            return self._json(404, {"error": "not found"})
        job = self.store.read(parts[1])
        if not job:
            return self._json(404, {"error": "no such job"})
        if job["status"] == "running":
            return self._json(409, {"error": f"job is {job['status']}"})
        shutil.rmtree(self.store.dir(parts[1]), ignore_errors=True)
        self._json(200, {"deleted": parts[1]})

    def _read_manifest(self):
        """Parse and validate the JSON manifest in the request body. Returns (files, error_response)."""
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return None, (411, {"error": "Content-Length required"})
        if length <= 0 or length > MAX_MANIFEST_BYTES:
            return None, (413, {"error": f"manifest must be 1..{MAX_MANIFEST_BYTES} bytes"})
        try:
            doc = json.loads(self.rfile.read(length))
            entries = doc["files"]
            assert isinstance(entries, list)
        except (ValueError, KeyError, TypeError, AssertionError):
            return None, (400, {"error": 'manifest must be {"files": [{"name", "size", "sha256"}, ...]}'})
        if len(entries) > MAX_FILES:
            return None, (413, {"error": f"at most {MAX_FILES} files per scan"})
        files = {}
        for e in entries:
            try:
                name, size, sha = e["name"], e["size"], e["sha256"]
            except (KeyError, TypeError):
                return None, (400, {"error": "each file needs name, size and sha256"})
            if not isinstance(name, str) or not NAME_RE.match(name):
                return None, (400, {"error": f"file name not allowed: {str(name)[:60]!r}"})
            if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
                return None, (400, {"error": f"bad size for {name}"})
            if size > MAX_FILE_BYTES:
                return None, (413, {"error": f"{name} is larger than {MAX_FILE_BYTES} bytes"})
            if not isinstance(sha, str) or not SHA_RE.match(sha):
                return None, (400, {"error": f"sha256 must be 64 lowercase hex characters ({name})"})
            if name in files:
                return None, (400, {"error": f"{name} is listed twice"})
            files[name] = {"size": size, "sha256": sha}
        if not any(n.startswith("images/") for n in files):
            return None, (400, {"error": "the scan has no photos"})
        if sum(m["size"] for m in files.values()) > self.max_upload:
            return None, (413, {"error": f"a scan can be at most {self.max_upload} bytes"})
        return files, None

    def _sync_reply(self, jid, code, st):
        self._json(code, {"id": jid, **st})

    def do_POST(self):
        url = urlparse(self.path)
        if not self._authed():
            return self._json(401, {"error": "unauthorized"})
        q = parse_qs(url.query)
        if url.path.rstrip("/") == "/scans":
            quality = q.get("quality", ["medium"])[0]
            if quality not in QUALITIES:
                return self._json(400, {"error": f"quality must be one of {QUALITIES}"})
            files, err = self._read_manifest()
            if err:
                return self._json(*err)
            if self.store.free_bytes() < sum(m["size"] for m in files.values()) * FREE_MARGIN:
                return self._json(507, {"error": "the server is low on disk space; free some space or ask the operator"})
            jid = self.store.new_job(quality)
            return self._sync_reply(jid, 201, self.store.set_manifest(jid, files))
        m = re.match(r"^/scans/([0-9a-f]{16})/(manifest|build)/?$", url.path)
        if m:
            jid, what = m.groups()
            job = self.store.read(jid)
            if not job:
                return self._json(404, {"error": "no such job"})
            if what == "build":
                quality = q.get("quality", [None])[0]
                if quality is not None and quality not in QUALITIES:
                    return self._json(400, {"error": f"quality must be one of {QUALITIES}"})
                err = self.store.prepare_build(jid, quality)
                if err:
                    return self._json(err.pop("code"), err)
                return self._json(202, {"id": jid})
            if job["status"] in ("queued", "running"):
                return self._json(409, {"error": f"job is {job['status']}"})
            files, err = self._read_manifest()
            if err:
                return self._json(*err)
            have = self.store._json_file(jid, "done.json")
            new_bytes = sum(m2["size"] for n, m2 in files.items() if have.get(n) != m2)
            if self.store.free_bytes() < new_bytes * FREE_MARGIN:
                return self._json(507, {"error": "the server is low on disk space; free some space or ask the operator"})
            return self._sync_reply(jid, 200, self.store.set_manifest(jid, files))
        m = re.match(r"^/jobs/([0-9a-f]{16})/retry/?$", url.path)
        if m:
            restart = q.get("restart", ["0"])[0] in ("1", "true")
            err = self.store.retry(m.group(1), restart)
            if err == "no such job":
                return self._json(404, {"error": err})
            if err:
                return self._json(409, {"error": err})
            return self._json(202, {"id": m.group(1)})
        self._json(404, {"error": "not found"})


def make_server(host, port, data, pipeline, token=None, max_upload=2 << 30, retention_days=0):
    store = Store(Path(data), Path(pipeline))
    store.retention_days = retention_days
    if retention_days:
        def sweep():
            while True:
                n = store.prune(retention_days)
                if n:
                    print(f"retention: removed {n} finished job(s) older than {retention_days} days", file=sys.stderr)
                time.sleep(3600)
        threading.Thread(target=sweep, daemon=True).start()
    handler = type("H", (Handler,), {"store": store, "token": token, "max_upload": max_upload})
    return ThreadingHTTPServer((host, port), handler)


def main():
    here = Path(__file__).resolve().parent
    srv = make_server(
        os.environ.get("SCANNER_HOST", "127.0.0.1"), int(os.environ.get("SCANNER_PORT", "8080")),
        os.environ.get("SCANNER_DATA", here / "data"),
        os.environ.get("SCANNER_PIPELINE", here.parent / "pipeline" / "reconstruct.py"),
        os.environ.get("SCANNER_TOKEN") or None,
        int(float(os.environ.get("SCANNER_MAX_UPLOAD_MB", "2048")) * (1 << 20)),
        float(os.environ.get("SCANNER_RETENTION_DAYS", "0")))
    if not os.environ.get("SCANNER_TOKEN"):
        print("WARNING: SCANNER_TOKEN not set; the API is unauthenticated", file=sys.stderr)
    def stop(signum, _frame):
        print(f"signal {signum}: stopping the running build and shutting down", file=sys.stderr)
        threading.Thread(target=srv.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print(f"listening on {srv.server_address[0]}:{srv.server_address[1]}", file=sys.stderr)
    try:
        srv.serve_forever()
    finally:
        srv.RequestHandlerClass.store.shutdown()


if __name__ == "__main__":
    main()
