#!/usr/bin/env python3
"""Offline photo-folder -> textured mesh pipeline (COLMAP SfM + OpenMVS).

Usage:
  reconstruct.py PHOTOS_DIR_OR_SCAN_ZIP WORK_DIR [--quality check|low|medium|high] [--matcher auto|exhaustive|sequential]
                 [--gpu/--no-gpu] [--skip-blur-filter] [--from-stage STAGE]

Stages (resumable; each skipped if its output exists unless --from-stage forces it):
  filter -> features -> match -> sparse -> undistort -> mvs_convert -> dense -> mesh -> clean -> texture

Each tool runs natively if on PATH, otherwise in Docker (image set by SCANNER_IMAGE,
default 'scanner-pipeline', built from pipeline/Dockerfile).
"""
import argparse, os, shutil, struct, subprocess, sys, json, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from glb_util import merge_buffers, read_glb, write_glb  # noqa: E402

STAGES = ["filter", "features", "match", "sparse", "undistort",
          "mvs_convert", "dense", "mesh", "clean", "texture"]
IMG_EXT = {".jpg", ".jpeg", ".png", ".tif", ".tiff"}
IMAGE = os.environ.get("SCANNER_IMAGE", "scanner-pipeline")

# quality -> SIFT max image size, OpenMVS resolution-level, target mesh faces, texture size
QUALITY = {
    # holes: ReconstructMesh --close-holes (max edges of a hole to fill). 150 closes about a third of the
    # open border on a real 128-photo scan for +6% surface; 500 fabricated +37% surface, too much.
    "low":    dict(max_size=1600, res_level=2, faces=100_000, tex=4096, holes=150),
    "medium": dict(max_size=2400, res_level=1, faces=200_000, tex=4096, holes=150),
    "high":   dict(max_size=3200, res_level=0, faces=500_000, tex=8192, holes=150),
    # "check": a minutes-not-hours coarse mesh, coloured pink where the photos don't cover it
    # (the check keeps the default 30 so holes stay visible as gaps)
    "check":  dict(max_size=640, res_level=0, faces=40_000, tex=1024, coverage=True, holes=30),
}


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


_ROOTLESS = None


def rootless_podman():
    """True if `docker` is rootless podman (needs --userns=keep-id for bind-mount writes)."""
    global _ROOTLESS
    if _ROOTLESS is None:
        r = subprocess.run(["docker", "info", "--format", "{{.Host.Security.Rootless}}"],
                           capture_output=True, text=True)
        _ROOTLESS = r.returncode == 0 and r.stdout.strip() == "true"
    return _ROOTLESS


def run(tool, args, mounts, gpu, force_docker=False):
    """Run `tool args` natively, or in Docker with `mounts` (host paths bound at same path)."""
    args = [str(a) for a in args]
    if shutil.which(tool) and not force_docker:
        cmd = [tool, *args]
    else:
        if not shutil.which("docker"):
            sys.exit(f"'{tool}' not found and docker unavailable. Install it or build the image.")
        cmd = ["docker", "run", "--rm", "-u", f"{os.getuid()}:{os.getgid()}"]
        if rootless_podman():
            cmd.append("--userns=keep-id")  # else mounted dirs are unwritable
        if os.environ.get("SCANNER_JOB"):  # set by the job server: lets it find and stop this container
            cmd += ["--label", f"scanner-job={os.environ['SCANNER_JOB']}"]
        if gpu:
            cmd += ["--gpus", "all"]
        for m in sorted({str(Path(m).resolve()) for m in mounts}):
            cmd += ["-v", f"{m}:{m}"]
        cmd += [IMAGE, tool, *args]
    log("$ " + " ".join(cmd))
    r = subprocess.run(cmd)
    if r.returncode != 0:
        sys.exit(f"\nFAILED: {tool} exited with code {r.returncode}. Fix the cause (see tool output above; "
                 f"OpenMVS logs are in <work>/mvs/*.log) and re-run: finished stages are skipped.")


# OpenMVS/COLMAP frames are y-down, z-forward; glTF is y-up. Roll 180 deg about X.
_Y_DOWN_TO_Y_UP = [1, 0, 0, 0, 0, -1, 0, 0, 0, 0, -1, 0, 0, 0, 0, 1]


def finalize_glb(path):
    """Make the GLB self-contained and upright (idempotent, stdlib only).

    OpenMVS writes the texture as a sidecar JPG referenced by URI; a lone .glb
    (what the app downloads) then has no texture and viewers render it black.
    Embed the sidecar images and replace the node transform with a y-down -> y-up roll."""
    path = Path(path)
    try:
        doc, binary = read_glb(path)
    except ValueError as e:
        sys.exit(str(e))
    # OpenMVS puts every atlas after the first in a base64 data: URI buffer; fold them into the BIN chunk
    doc, binary = merge_buffers(doc, binary, path.parent)
    binary = bytearray(binary)

    for img in doc.get("images", []):
        uri = img.get("uri")
        if not uri or uri.startswith("data:"):
            continue
        f = path.parent / uri
        if not f.exists():
            sys.exit(f"texture {f} referenced by {path.name} is missing")
        while len(binary) % 4:
            binary.append(0)
        view = {"buffer": 0, "byteOffset": len(binary), "byteLength": f.stat().st_size}
        binary += f.read_bytes()
        doc["bufferViews"].append(view)
        img["bufferView"] = len(doc["bufferViews"]) - 1
        img["mimeType"] = "image/png" if uri.lower().endswith(".png") else "image/jpeg"
        del img["uri"]

    for node in doc.get("nodes", []):
        if "mesh" in node:
            node["matrix"] = _Y_DOWN_TO_Y_UP
    while len(binary) % 4:
        binary.append(0)
    doc["buffers"][0]["byteLength"] = len(binary)

    write_glb(path, doc, binary)


def pick_model(sparse):
    """The COLMAP sparse model with the most registered images.

    COLMAP numbers models in the order it found them, not by size: a stray 3-image
    fragment is often model 0 while the real reconstruction is model 1. images.bin
    grows with the number of registered images, so its size ranks them."""
    models = [d for d in Path(sparse).iterdir() if d.is_dir() and (d / "images.bin").exists()]
    if not models:
        return None
    return max(models, key=lambda d: ((d / "images.bin").stat().st_size, d.name))


def registered_count(model_dir):
    """Number of images COLMAP registered in a sparse model (first uint64 of images.bin)."""
    with open(Path(model_dir) / "images.bin", "rb") as f:
        return struct.unpack("<Q", f.read(8))[0]


def build_report(work, sparse, chosen):
    """What happened to the user's photos, for the app's scan report (work/report.json).

    photos: sent; blurry: dropped before reconstruction; used: registered in the model we built;
    stray: registered only in disconnected fragments; models: how many separate models COLMAP made."""
    work = Path(work)
    try:
        f = json.loads((work / "filter_report.json").read_text())
    except (OSError, ValueError):
        f = {}
    kept = f.get("kept")
    blurry = f.get("rejected_blurry", 0)
    models = [d for d in Path(sparse).iterdir() if d.is_dir() and (d / "images.bin").exists()]
    sizes = sorted((registered_count(d) for d in models), reverse=True)
    used = registered_count(chosen) if chosen else 0
    if kept is None:
        kept = len([p for p in (work / "images").iterdir()]) if (work / "images").is_dir() else used
    report = {"photos": kept + blurry, "blurry": blurry, "used": used,
              "unmatched": max(0, kept - sum(sizes)), "stray": sum(sizes) - used,
              "models": len(sizes), "model_sizes": sizes}
    (work / "report.json").write_text(json.dumps(report))
    return report


def blur_score(path):
    import cv2
    img = cv2.imread(str(path), cv2.IMREAD_GRAYSCALE)
    if img is None:
        return 0.0
    # downscale so score is comparable across resolutions
    h, w = img.shape
    s = 1024 / max(h, w)
    if s < 1:
        img = cv2.resize(img, None, fx=s, fy=s, interpolation=cv2.INTER_AREA)
    return cv2.Laplacian(img, cv2.CV_64F).var()


def extract_scan_zip(zip_path, dest):
    """Extract an app-exported scan zip into dest. Rejects path traversal (zip-slip)."""
    import zipfile
    dest = Path(dest).resolve()
    with zipfile.ZipFile(zip_path) as z:
        for info in z.infolist():
            target = (dest / info.filename).resolve()
            if dest != target and dest not in target.parents:
                sys.exit(f"unsafe path in zip: {info.filename}")
        z.extractall(dest)
    return dest


def find_session(photos):
    """Path of the app's session.json, next to or one level above the images dir (or None)."""
    for cand in (photos / "session.json", photos.parent / "session.json"):
        if cand.exists():
            return cand
    return None


def load_session(photos):
    cand = find_session(photos)
    if cand:
        try:
            return json.loads(cand.read_text())
        except (OSError, ValueError) as e:
            log(f"ignoring unreadable {cand}: {e}")
    return None


def stage_filter(photos, work, skip):
    out = work / "images"
    out.mkdir(parents=True, exist_ok=True)
    files = sorted(p for p in photos.iterdir() if p.suffix.lower() in IMG_EXT)
    if not files:
        sys.exit(f"No images found in {photos}")
    try:
        import cv2  # noqa: F401
        have_cv = not skip
    except ImportError:
        have_cv = False
        if not skip:
            log("opencv not installed; skipping blur filter (pip install opencv-python-headless)")
    scores = {}
    source = None
    session = None if skip else load_session(photos)
    if session:
        by_name = {Path(ph["file"]).name: ph.get("blur_score") for ph in session.get("photos", [])}
        if all(by_name.get(p.name) is not None for p in files):
            scores = {p.name: by_name[p.name] for p in files}
            source = "app session.json"
    if not scores and have_cv:
        scores = {p.name: blur_score(p) for p in files}
        source = "opencv"
    thresh = None
    if scores:
        vals = sorted(scores.values())
        # reject images far blurrier than the set's median (relative threshold)
        thresh = vals[len(vals) // 2] * 0.25
        log(f"blur filter using {source}: median={vals[len(vals) // 2]:.1f}, reject < {thresh:.1f}")
    kept = rejected = 0
    for p in files:
        if thresh is not None and scores[p.name] < thresh:
            rejected += 1
            continue
        dst = out / p.name
        if not dst.exists():
            try:
                os.symlink(p.resolve(), dst)
            except OSError:
                shutil.copy2(p, dst)
        kept += 1
    (work / "filter_report.json").write_text(json.dumps(
        {"kept": kept, "rejected_blurry": rejected, "scores": scores}, indent=1))
    log(f"filter: kept {kept}, rejected {rejected} blurry of {len(files)}")
    if kept < 10:
        log("WARNING: fewer than 10 usable images; reconstruction will likely fail")
    return kept


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("photos", type=Path)
    ap.add_argument("work", type=Path)
    ap.add_argument("--quality", choices=QUALITY, default="medium")
    ap.add_argument("--matcher", choices=["auto", "exhaustive", "sequential"], default="auto")
    ap.add_argument("--gpu", action=argparse.BooleanOptionalAction, default=shutil.which("nvidia-smi") is not None)
    ap.add_argument("--skip-blur-filter", action="store_true")
    ap.add_argument("--spurious", type=float, default=20,
                    help="ReconstructMesh --remove-spurious factor (floater/long-edge removal)")
    ap.add_argument("--min-component", type=float, default=0.02,
                    help="clean stage: drop mesh components smaller than this fraction of all faces")
    ap.add_argument("--preview", action="store_true", help="also render preview.png (needs the Docker image)")
    ap.add_argument("--from-stage", choices=STAGES, help="force re-run from this stage onward")
    a = ap.parse_args()

    photos, work = a.photos.resolve(), a.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    if photos.is_file() and photos.suffix.lower() == ".zip":
        scan = work / "scan"
        if not scan.exists():
            log(f"extracting {photos.name}")
            extract_scan_zip(photos, scan)
        photos = scan / "images" if (scan / "images").is_dir() else scan
    q = QUALITY[a.quality]
    mounts = [photos, work]
    gpu = a.gpu
    log(f"quality={a.quality} gpu={gpu} work={work}")

    images = work / "images"
    db = work / "database.db"
    sparse = work / "sparse"
    dense = work / "undistorted"
    mvs = work / "mvs"
    force_from = STAGES.index(a.from_stage) if a.from_stage else len(STAGES)

    def needed(stage, marker):
        return STAGES.index(stage) >= force_from or not marker.exists()

    n_images = None
    if needed("filter", images):
        n_images = stage_filter(photos, work, a.skip_blur_filter)
    else:
        n_images = len(list(images.iterdir()))

    matcher = a.matcher
    if matcher == "auto":
        # exhaustive is O(n^2); fall back to sequential for big capture sets
        matcher = "exhaustive" if n_images <= 300 else "sequential"
    log(f"{n_images} images, matcher={matcher}")

    if needed("features", db):
        if db.exists():
            db.unlink()
        run("colmap", ["feature_extractor", "--database_path", db, "--image_path", images,
                       "--ImageReader.single_camera", "1",
                       "--ImageReader.camera_model", "OPENCV",
                       "--SiftExtraction.max_image_size", q["max_size"],
                       "--SiftExtraction.use_gpu", int(gpu)], mounts, gpu)

    matched = work / ".matched"
    if needed("match", matched):
        run("colmap", [f"{matcher}_matcher", "--database_path", db,
                       "--SiftMatching.use_gpu", int(gpu)], mounts, gpu)
        matched.touch()

    model = sparse / "0"
    if needed("sparse", model):
        shutil.rmtree(sparse, ignore_errors=True)
        sparse.mkdir(parents=True)
        run("colmap", ["mapper", "--database_path", db, "--image_path", images,
                       "--output_path", sparse], mounts, gpu)
        if not model.exists():
            sys.exit("SfM failed: no model produced. Check overlap/coverage (see README).")
    model = pick_model(sparse)
    models = [d for d in sparse.iterdir() if d.is_dir()]
    if len(models) > 1:
        log(f"WARNING: SfM produced {len(models)} disconnected models; using the largest ({model.name}). "
            "Poor overlap between capture sections is the usual cause.")

    log("report: " + json.dumps(build_report(work, sparse, model)))

    if needed("undistort", dense / "images"):
        size = ["--max_image_size", q["max_size"]] if q.get("coverage") else []
        run("colmap", ["image_undistorter", "--image_path", images, "--input_path", model,
                       "--output_path", dense, "--output_type", "COLMAP", *size], mounts, gpu)

    scene = mvs / "scene.mvs"
    if needed("mvs_convert", scene):
        mvs.mkdir(exist_ok=True)
        run("InterfaceCOLMAP", ["-i", dense, "-o", scene, "--image-folder", dense / "images",
                                "-w", mvs], mounts, gpu)

    dense_mvs = mvs / "scene_dense.mvs"
    if needed("dense", dense_mvs):
        run("DensifyPointCloud", [scene, "-w", mvs, "--resolution-level", q["res_level"],
                                  "--number-views", 4], mounts, gpu)

    mesh_ply = mvs / "scene_dense_mesh.ply"
    if needed("mesh", mesh_ply):
        run("ReconstructMesh", [dense_mvs, "-w", mvs, "--target-face-num", q["faces"],
                                           "--remove-spurious", a.spurious,
                                           "--close-holes", q["holes"]], mounts, gpu)

    mesh_clean = mvs / "scene_dense_mesh_clean.ply"
    if needed("clean", mesh_clean):
        run("python3", ["/opt/mesh/clean_mesh.py", mesh_ply, mesh_clean, a.min_component],
            mounts, gpu, force_docker=True)

    out_glb = work / "model.glb"
    if q.get("coverage"):
        if needed("texture", out_glb):
            sess = find_session(photos)  # compass headings let the gaps be reported as bearings
            run("python3", ["/opt/mesh/coverage.py", dense, mesh_clean, out_glb, *([sess] if sess else [])],
                [*mounts, *([sess.parent] if sess else [])], gpu, force_docker=True)
    elif needed("texture", out_glb):
        run("TextureMesh", [dense_mvs, "-m", mesh_clean, "-w", mvs, "--export-type", "glb",
                            "--max-texture-size", q["tex"], "--export-texture-lossless", 0,
                            "-o", out_glb], mounts, gpu)

    if not out_glb.exists():
        # some OpenMVS builds write next to the .mvs instead of honouring -o
        cands = list(mvs.glob("*texture*.glb")) + list(mvs.glob("*.glb"))
        if cands:
            shutil.copy2(cands[0], out_glb)
    if out_glb.exists():
        finalize_glb(out_glb)

    if out_glb.exists() and not q.get("coverage"):
        try:  # phone-friendly copy; the full model stays for export. Never fail the job over this.
            run("python3", ["/opt/mesh/slim_glb.py", out_glb, work / "model_small.glb"],
                mounts, gpu, force_docker=True)
        except SystemExit as e:
            log(f"small model skipped: {e}")
        try:  # OBJ + textures for desktop tools (Blender, MeshLab, CAD)
            run("python3", ["/opt/mesh/export_obj.py", out_glb, work / "model_obj.zip"],
                mounts, gpu, force_docker=True)
        except SystemExit as e:
            log(f"OBJ export skipped: {e}")

    if out_glb.exists() and a.preview:
        run("python3", ["/opt/mesh/render_preview.py", out_glb, work / "preview.png"], mounts, gpu, force_docker=True)

    if out_glb.exists():
        log(f"DONE: {out_glb} ({out_glb.stat().st_size/1e6:.1f} MB)")
    else:
        sys.exit(f"texture stage finished but no .glb found; check {mvs}")


if __name__ == "__main__":
    main()
