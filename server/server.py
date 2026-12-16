#!/usr/bin/env python3
"""Scan upload + reconstruction job server. Standard library only.

  POST /jobs?quality=check|low|medium|high   body: scan zip (from the app)  -> 202 {"id": ...}
  Resumable upload (what the app uses; survives dropped connections and restarts):
  POST /uploads?quality=..&size=N      -> 201 {"id", "offset": 0}
  GET  /uploads/<id>                   -> {"offset", "size"}   (bytes received so far)
  PUT  /uploads/<id>  Upload-Offset: K, body = bytes K.. -> {"offset"}; when offset == size the
                                          job is queued ({"complete": true}). Wrong K -> 409 {"offset"}.
  GET  /jobs                           -> list of jobs
  GET  /jobs/<id>                      -> {"status": queued|running|done|failed, "stage", "error", ...}
  GET  /jobs/<id>/model.glb            -> the textured mesh (once done)
  GET  /jobs/<id>/model_small.glb      -> phone-friendly copy (small textures), 404 if none
  GET  /jobs/<id>/model_obj.zip        -> OBJ + MTL + textures for desktop tools, 404 if none
  GET  /jobs/<id>/preview.png          -> preview render (if produced)
  GET  /jobs/<id>/log                  -> pipeline output (text)
  POST /jobs/<id>/retry[?restart=1]    -> re-queue a failed job: continues from the last finished
                                          stage, or starts from scratch with restart=1
  DELETE /jobs/<id>                    -> remove a job and its files (not while running)
  GET  /health

Auth: if SCANNER_TOKEN is set, every route except /health needs
`Authorization: Bearer <token>`.

Env: SCANNER_DATA (default ./data), SCANNER_MAX_UPLOAD_MB (default 2048),
SCANNER_RETENTION_DAYS (default 0 = keep forever: finished jobs older than this are deleted hourly),
SCANNER_PIPELINE (default ../pipeline/reconstruct.py), SCANNER_PORT (8080),
SCANNER_HOST (127.0.0.1; use 0.0.0.0 behind a TLS proxy).
Jobs run one at a time; state lives in <data>/<id>/job.json and survives restarts.
"""
import hmac, json, os, queue, re, secrets, shutil, signal, subprocess, sys, threading, time, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs

QUALITIES = ("check", "low", "medium", "high")
ID_RE = re.compile(r"^[0-9a-f]{16}$")
UPLOAD_TTL = 24 * 3600  # unfinished resumable uploads are dropped after this
MAX_CHUNK = 32 << 20
API_VERSION = 2  # bump when the app must be newer/older to talk to this server
FREE_MARGIN = 3  # refuse an upload unless the disk has this many times its size free (zip + extracted + work)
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
                stale = time.time() - j.get("created", 0) > UPLOAD_TTL
                if stale or not j.get("resumable"):  # single-shot uploads can't be continued
                    shutil.rmtree(self.dir(j["id"]), ignore_errors=True)
                continue
            if j["status"] == "running":
                # a pipeline from before the restart may still be alive: two on one work dir corrupt it
                self.stop_pipeline(j["id"], j)
                self.write(j["id"], status="queued", pid=None, pgid=None)  # interrupted: resume (finished stages are skipped)
                j["status"] = "queued"
            if j["status"] == "queued":
                self.q.put(j["id"])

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
            if not (self.dir(jid) / "scan.zip").exists():
                return "the uploaded scan is gone; upload it again"
        if restart:
            shutil.rmtree(self.dir(jid) / "work", ignore_errors=True)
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
        photos = count_images(d / "scan.zip")
        self.write(jid, status="running", started=time.time(), error=None, photos=photos, eta=None)
        cmd = [sys.executable, str(self.pipeline), str(d / "scan.zip"), str(d / "work"),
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


def count_images(path: Path):
    try:
        with zipfile.ZipFile(path) as z:
            return sum(1 for n in z.namelist() if n.lower().endswith((".jpg", ".jpeg", ".png")))
    except (zipfile.BadZipFile, OSError):
        return None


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


def check_zip(path: Path):
    """Return an error string if this isn't a usable scan zip, else None."""
    try:
        with zipfile.ZipFile(path) as z:
            names = z.namelist()
    except zipfile.BadZipFile:
        return "not a valid zip file"
    if not any(n.lower().endswith((".jpg", ".jpeg", ".png")) for n in names):
        return "zip contains no images"
    return None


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
        return {k: v for k, v in j.items() if k != "path"}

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
        if len(parts) == 2 and parts[0] == "uploads" and ID_RE.match(parts[1]):
            job, have = self._upload_state(parts[1])
            if job is None:
                return self._json(404, {"error": "no such upload"})
            return self._json(200, {"offset": have, "size": job["size"]})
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

    def _upload_state(self, jid):
        job = self.store.read(jid)
        if not job or job.get("status") != "uploading" or not job.get("resumable"):
            return None, None
        part = self.store.dir(jid) / "scan.zip.part"
        return job, (part.stat().st_size if part.exists() else 0)

    def do_PUT(self):
        parts = [p for p in urlparse(self.path).path.split("/") if p]
        if not self._authed():
            return self._json(401, {"error": "unauthorized"})
        if len(parts) != 2 or parts[0] != "uploads" or not ID_RE.match(parts[1]):
            return self._json(404, {"error": "not found"})
        jid = parts[1]
        try:
            length = int(self.headers.get("Content-Length", ""))
            start = int(self.headers.get("Upload-Offset", ""))
        except ValueError:
            return self._json(400, {"error": "Content-Length and Upload-Offset required"})
        if length < 0 or length > MAX_CHUNK:
            return self._json(413, {"error": f"chunk must be 0..{MAX_CHUNK} bytes"})
        body = bytearray()
        while len(body) < length:  # read it all first: a cut connection must not leave half a chunk
            chunk = self.rfile.read(min(1 << 20, length - len(body)))
            if not chunk:
                return  # client went away; nothing was written
            body += chunk
        with self.store.lock:
            job, have = self._upload_state(jid)
            if job is None:
                return self._json(404, {"error": "no such upload"})
            if start != have:
                return self._json(409, {"error": "offset mismatch", "offset": have})
            if have + length > job["size"]:
                return self._json(400, {"error": "chunk exceeds declared size"})
            part = self.store.dir(jid) / "scan.zip.part"
            with open(part, "ab") as f:
                f.write(body)
            have += length
            if have < job["size"]:
                return self._json(200, {"offset": have})
            final = self.store.dir(jid) / "scan.zip"
            part.replace(final)
        err = check_zip(final)
        if err:
            shutil.rmtree(self.store.dir(jid), ignore_errors=True)
            return self._json(400, {"error": err})
        self.store.enqueue(jid)
        self._json(200, {"offset": have, "complete": True, "id": jid})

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

    def _create_upload(self, url):
        q = parse_qs(url.query)
        quality = q.get("quality", ["medium"])[0]
        try:
            size = int(q.get("size", [""])[0])
        except ValueError:
            return self._json(400, {"error": "size (bytes) required"})
        if quality not in QUALITIES:
            return self._json(400, {"error": f"quality must be one of {QUALITIES}"})
        if size <= 0 or size > self.max_upload:
            return self._json(413, {"error": f"upload must be 1..{self.max_upload} bytes"})
        jid = self.store.new_job(quality)
        self.store.write(jid, size=size, resumable=True)
        self._json(201, {"id": jid, "offset": 0})

    def do_POST(self):
        url = urlparse(self.path)
        if url.path.rstrip("/") == "/uploads":
            if not self._authed():
                return self._json(401, {"error": "unauthorized"})
            return self._create_upload(url)
        m = re.match(r"^/jobs/([0-9a-f]{16})/retry/?$", url.path)
        if m:
            if not self._authed():
                return self._json(401, {"error": "unauthorized"})
            restart = parse_qs(url.query).get("restart", ["0"])[0] in ("1", "true")
            err = self.store.retry(m.group(1), restart)
            if err == "no such job":
                return self._json(404, {"error": err})
            if err:
                return self._json(409, {"error": err})
            return self._json(202, {"id": m.group(1)})
        if url.path.rstrip("/") != "/jobs":
            return self._json(404, {"error": "not found"})
        if not self._authed():
            return self._json(401, {"error": "unauthorized"})
        quality = parse_qs(url.query).get("quality", ["medium"])[0]
        if quality not in QUALITIES:
            return self._json(400, {"error": f"quality must be one of {QUALITIES}"})
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return self._json(411, {"error": "Content-Length required"})
        if length <= 0 or length > self.max_upload:
            return self._json(413, {"error": f"upload must be 1..{self.max_upload} bytes"})
        if self.store.free_bytes() < length * FREE_MARGIN:
            return self._json(507, {"error": "the server is low on disk space; free some space or ask the operator"})
        jid = self.store.new_job(quality)
        dest = self.store.dir(jid) / "scan.zip"
        try:
            left = length
            with open(dest, "wb") as f:
                while left:
                    chunk = self.rfile.read(min(1 << 20, left))
                    if not chunk:
                        raise ConnectionError("upload ended early")
                    f.write(chunk)
                    left -= len(chunk)
            err = check_zip(dest)
        except (ConnectionError, OSError) as e:
            err = f"upload failed: {e}"
        if err:
            shutil.rmtree(self.store.dir(jid), ignore_errors=True)
            return self._json(400, {"error": err})
        self.store.enqueue(jid)
        self._json(202, {"id": jid})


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
