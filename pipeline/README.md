# Offline reconstruction pipeline

Photo folder -> textured, app-sized GLB. COLMAP (SfM) + OpenMVS (dense/mesh/texture), run in a container.

    docker build -t scanner-pipeline pipeline/          # first build is slow (compiles OpenMVS)
    pipeline/reconstruct.py ~/photos/yard ~/scans/yard --quality medium --preview
    pipeline/reconstruct.py Scan_2026-12-13T09-36-25.zip ~/scans/yard     # zip exported from the Android app
    # -> ~/scans/yard/model.glb  (+ preview.png with --preview)

Input can be a photo folder or an app-exported zip (`session.json` + `images/`). With a zip, the blur
filter uses the blur scores the app recorded (no OpenCV needed). Zips with paths escaping the target are refused.

Stages (resumable; re-running skips finished ones, `--from-stage dense` forces a redo from there):
filter -> features -> match -> sparse -> undistort -> mvs_convert -> dense -> mesh -> clean -> texture

| quality | mesh faces | texture | notes |
|---|---|---|---|
| low | 100k | 4096 | fast check |
| medium | 200k | 4096 | |
| high | 500k | 8192 | not yet run |

`clean` drops mesh components smaller than `--min-component` (default 2%) of all faces: removes floaters.
OpenMVS's own `--remove-spurious` was tested (5/20/60) and barely changes anything here.

## Measured (South Building, 128 photos, `--quality low`, CPU only, 32 cores / 92 GB)
- Full run about 47 min (SfM ~25, dense ~12, mesh+texture ~7). No GPU was used.
- 1.64M-face mesh (49 MB GLB) -> 99k faces (3.3 MB) after face target + cleanup.

## Environment notes
- `docker` may be rootless podman: the script adds `--userns=keep-id` automatically, otherwise
  bind-mounted dirs are unwritable.
- Tools run natively if on PATH, otherwise in image `$SCANNER_IMAGE` (default `scanner-pipeline`).
- Image builds OpenMVS master on Ubuntu 24.04 with CGAL 6, halfmesh, tinygltf v2.9.7 from source,
  and a patch for OpenCV 4.6 (`IMWRITE_JPEGXL_QUALITY`). Pinning an OpenMVS commit would make it reproducible.
- Image is CPU-only. GPU/CUDA path is untested.
- >300 photos switch to sequential matching (assumes photos are ordered by capture time/name).
- Optional blur filter needs `pip install opencv-python-headless` on the host (untested).

## Capture tips (matter more than any setting)
- 60-80% overlap between neighbouring shots; move between shots, don't just rotate.
- Fixed exposure/focus if possible, overcast light, avoid moving people/cars.
- Orbit objects at 2-3 heights; for large areas walk lawnmower rows plus a perimeter loop.
- Reflective/glass/water/sky regions will not reconstruct.

## Output format
`model.glb` is self-contained: OpenMVS writes the texture as a sidecar JPG, and `finalize_glb` embeds it
(a bare GLB otherwise renders black in viewers) and rolls the scene from COLMAP's y-down frame to glTF y-up.
Up is the average camera up, so it assumes the phone was held upright. `python3 pipeline/test_finalize.py` tests it.
