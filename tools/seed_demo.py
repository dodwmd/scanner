#!/usr/bin/env python3
"""Builds demo scans for store screenshots: python3 tools/seed_demo.py PHOTO.jpg OUT_DIR [SERVER_URL TOKEN]

Creates OUT_DIR/app_flutter/{sessions/*,settings.json}. The same photo is repeated, so the scans are only for
screenshots of the UI, not reconstruction input. With a server URL, two scans are uploaded as jobs (use
tools/demo_pipeline.py as the pipeline) so the list shows a ready model and one in progress.
Push with: adb push seed.tar /data/local/tmp; adb shell run-as <id> tar xf /data/local/tmp/seed.tar -C .
"""
import hashlib
import json
import shutil
import sys
import time
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

photo, out = Path(sys.argv[1]), Path(sys.argv[2])
server = sys.argv[3] if len(sys.argv) > 3 else None
token = sys.argv[4] if len(sys.argv) > 4 else "demo"
root = out / "app_flutter"
shutil.rmtree(root, ignore_errors=True)

SCANS = [  # name, photos, heading step (deg), minutes ago, upload?
    ("Living room", 48, 7.5, 40, "done"),
    ("Kitchen", 31, 8.0, 300, "running"),
    ("Garage", 12, 25.0, 1500, None),
]


def req(path, data=None, method="GET", headers=None):
    r = urllib.request.Request(server + path, data=data, method=method,
                               headers={"Authorization": f"Bearer {token}", **(headers or {})})
    return json.load(urllib.request.urlopen(r))


for name, n, step, ago, upload in SCANS:
    t0 = datetime.now(timezone.utc) - timedelta(minutes=ago)
    d = root / "sessions" / t0.strftime("%Y-%m-%dT%H-%M-%S-000000")
    (d / "images").mkdir(parents=True)
    photos = []
    for i in range(n):
        f = f"IMG_{i + 1:04d}.jpg"
        shutil.copy(photo, d / "images" / f)
        photos.append({"file": f"images/{f}", "time": (t0 + timedelta(seconds=3 * i)).isoformat(),
                       "lat": None, "lon": None, "alt": None, "gps_accuracy": None,
                       "heading": (i * step) % 360, "blur_score": 140.0 + (i % 7), "width": 4000, "height": 3000})
    meta = {"version": 1, "name": name, "created": t0.isoformat(), "photos": photos}
    (d / "session.json").write_text(json.dumps(meta, indent=1))
    if upload and server:
        files = {"session.json": (d / "session.json").read_bytes()}
        files.update({p["file"]: (d / p["file"]).read_bytes() for p in photos})
        manifest = {"files": [{"name": n, "size": len(b), "sha256": hashlib.sha256(b).hexdigest()}
                              for n, b in sorted(files.items())]}
        jid = req("/scans?quality=medium", json.dumps(manifest).encode(), "POST")["id"]
        for n, b in files.items():
            req(f"/scans/{jid}/files?name={n}", b, "PUT", {"Upload-Offset": "0"})
        req(f"/scans/{jid}/build", b"", "POST")
        meta["job_id"] = jid
        (d / "session.json").write_text(json.dumps(meta, indent=1))
        print(name, jid, upload, flush=True)
        if upload == "done":
            while req(f"/jobs/{jid}")["status"] != "done":
                time.sleep(1)

if server:
    # the phone reaches the host's server via the emulator alias
    (root / "settings.json").write_text(json.dumps({"url": server.replace("localhost", "10.0.2.2"),
                                                    "token": token, "quality": "medium"}))
