#!/usr/bin/env python3
"""Stand-in for pipeline/reconstruct.py for demos and screenshots (NOT a real reconstruction).

    SCANNER_PIPELINE=tools/demo_pipeline.py SCANNER_TOKEN=demo python3 server/server.py

Takes the same arguments as reconstruct.py, waits a few seconds, and returns the synthetic sample room
(with pink gap patches and a coverage.json for quality=check).
"""
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import make_sample_glb as m  # noqa: E402

work = Path(sys.argv[2])
check = "check" in sys.argv
print("[00:00:00] $ colmap mapper --database_path demo", flush=True)
time.sleep(float(__import__("os").environ.get("DEMO_DELAY", "4")))
work.mkdir(parents=True, exist_ok=True)
(work / "mvs").mkdir(exist_ok=True)
(work / "model.glb").write_bytes(m.build(m.GAPS if check else ()))
(work / "preview.png").write_bytes(b"\x89PNG\r\n\x1a\n")
if not check:
    (work / "model_small.glb").write_bytes(m.build(()))
    (work / "model_obj.zip").write_bytes(b"PK\x05\x06" + b"\0" * 18)
    (work / "report.json").write_text(json.dumps(
        {"photos": 90, "blurry": 1, "used": 86, "unmatched": 0, "stray": 3, "models": 2, "model_sizes": [86, 3]}))
if check:
    (work / "coverage.json").write_text(json.dumps({
        "good_pct": 81.0, "weak_pct": 11.0, "gap_pct": 8.0,
        "gaps": [{"bearing": 74, "direction": "east", "height": "low", "surface": "floor", "share": 5.1},
                 {"bearing": 337, "direction": "north-west", "height": "high", "surface": "wall", "share": 2.2}]}))
print("DONE", flush=True)
