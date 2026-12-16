#!/usr/bin/env python3
"""Colour a coarse mesh by how well the photos cover it. Runs inside the image.

Usage: coverage.py UNDISTORTED_DIR MESH.ply OUT.glb

Reads the COLMAP model in UNDISTORTED_DIR/sparse (cameras.bin, images.bin) and, for every
mesh vertex, counts the photos that see it from a usable angle. Vertices are coloured
from the best-facing photo, then tinted:
  seen by >= 3 photos spread over >= 12 degrees   -> true colour
  seen by 2 photos, or all from nearly one spot    -> pink tint (weak)
  seen by 0-1 photos                               -> solid pink (gap)
Vertices on the mesh border (the edge of a hole) are also pink. Occlusion is not
modelled, so this errs on the side of over-reporting coverage.
"""
import json, struct, sys
from pathlib import Path
import numpy as np

PINK = np.array([255, 20, 147], dtype=float)
MIN_VIEWS, MIN_SPREAD_DEG, MAX_INCIDENCE_DEG = 3, 12.0, 75.0


def read_cameras(path):
    cams = {}
    with open(path, "rb") as f:
        (n,) = struct.unpack("<Q", f.read(8))
        for _ in range(n):
            cid, model, w, h = struct.unpack("<iiQQ", f.read(24))
            if model == 1:      # PINHOLE fx fy cx cy
                fx, fy, cx, cy = struct.unpack("<4d", f.read(32))
            elif model == 0:    # SIMPLE_PINHOLE f cx cy
                fx, cx, cy = struct.unpack("<3d", f.read(24))
                fy = fx
            else:
                raise SystemExit(f"unsupported camera model {model}; expected an undistorted model")
            cams[cid] = (w, h, fx, fy, cx, cy)
    return cams


def read_images(path):
    out = []
    with open(path, "rb") as f:
        (n,) = struct.unpack("<Q", f.read(8))
        for _ in range(n):
            f.read(4)  # image id
            q = struct.unpack("<4d", f.read(32))
            t = np.array(struct.unpack("<3d", f.read(24)))
            (cid,) = struct.unpack("<i", f.read(4))
            name = b""
            while (c := f.read(1)) != b"\0":
                name += c
            (npts,) = struct.unpack("<Q", f.read(8))
            f.seek(npts * 24, 1)
            out.append((name.decode(), q, t, cid))
    return out


def rotation(q):
    w, x, y, z = q
    return np.array([
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])


def analyse(verts, normals, cams, images, load_image):
    """Return (view_count, spread_deg, colour) per vertex."""
    n = len(verts)
    count = np.zeros(n, int)
    best = np.full(n, -1.0)
    colour = np.full((n, 3), 170.0)
    dirs_sum = np.zeros((n, 3))   # mean unit direction to the cameras
    dirs = []                     # per camera: (mask, unit dirs)
    cos_min = np.cos(np.radians(MAX_INCIDENCE_DEG))
    for name, q, t, cid in images:
        w, h, fx, fy, cx, cy = cams[cid]
        R = rotation(q)
        centre = -R.T @ t
        pc = verts @ R.T + t
        z = pc[:, 2]
        with np.errstate(divide="ignore", invalid="ignore"):
            u = fx * pc[:, 0] / z + cx
            v = fy * pc[:, 1] / z + cy
        to_cam = centre - verts
        dist = np.linalg.norm(to_cam, axis=1)
        to_cam = to_cam / np.maximum(dist, 1e-9)[:, None]
        facing = np.abs(np.einsum("ij,ij->i", normals, to_cam))
        ok = (z > 0) & (u >= 0) & (u < w - 1) & (v >= 0) & (v < h - 1) & (facing > cos_min)
        idx = np.nonzero(ok)[0]
        if not len(idx):
            continue
        count[idx] += 1
        dirs.append((idx, to_cam[idx]))
        dirs_sum[idx] += to_cam[idx]
        better = idx[facing[idx] > best[idx]]
        if len(better):
            img = load_image(name)
            if img is not None:
                ih, iw = img.shape[:2]
                px = np.clip((u[better] * iw / w).astype(int), 0, iw - 1)
                py = np.clip((v[better] * ih / h).astype(int), 0, ih - 1)
                colour[better] = img[py, px, :3]
                best[better] = facing[better]
    # spread: widest angle from the mean viewing direction (cheap proxy for baseline)
    mean = dirs_sum / np.maximum(np.linalg.norm(dirs_sum, axis=1), 1e-9)[:, None]
    widest = np.ones(n)
    for idx, d in dirs:
        widest[idx] = np.minimum(widest[idx], np.einsum("ij,ij->i", d, mean[idx]))
    spread = np.degrees(np.arccos(np.clip(widest, -1, 1))) * 2  # ~ max pairwise angle
    spread[count < 2] = 0
    return count, spread, colour


def classify(count, spread):
    """0 = gap, 1 = weak, 2 = good"""
    grade = np.zeros(len(count), int)
    grade[count >= 2] = 1
    grade[(count >= MIN_VIEWS) & (spread >= MIN_SPREAD_DEG)] = 2
    return grade


def boundary_vertices(faces):
    e = np.sort(np.vstack([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]]), axis=1)
    uniq, c = np.unique(e, axis=0, return_counts=True)
    return np.unique(uniq[c == 1].ravel())


def main():
    import trimesh
    from PIL import Image
    undist, ply, out = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
    sparse = undist / "sparse"
    cams, images = read_cameras(sparse / "cameras.bin"), read_images(sparse / "images.bin")
    mesh = trimesh.load(ply, process=False, force="mesh")
    verts = np.asarray(mesh.vertices, float)
    normals = np.asarray(mesh.vertex_normals, float)
    cache = {}

    def load_image(name):
        if name not in cache:
            try:
                cache[name] = np.asarray(Image.open(undist / "images" / name).convert("RGB"))
            except OSError:
                cache[name] = None
        return cache[name]

    count, spread, colour = analyse(verts, normals, cams, images, load_image)
    grade = classify(count, spread)
    border = np.zeros(len(verts), bool)
    border[boundary_vertices(np.asarray(mesh.faces))] = True
    colour[grade == 1] = colour[grade == 1] * 0.45 + PINK * 0.55
    colour[grade == 0] = PINK
    colour[border] = PINK
    rgba = np.hstack([colour, np.full((len(verts), 1), 255.0)]).astype(np.uint8)
    out_mesh = trimesh.Trimesh(verts, mesh.faces, vertex_colors=rgba, process=False)
    out_mesh.export(out)
    faces = np.asarray(mesh.faces)
    grade[border] = 0  # a hole's rim counts as a gap in the totals too
    fgrade = grade[faces].min(axis=1)
    summary = {
        "photos": len(images), "vertices": len(verts),
        "good_pct": round(100 * float((fgrade == 2).mean()), 1),
        "weak_pct": round(100 * float((fgrade == 1).mean()), 1),
        "gap_pct": round(100 * float((fgrade == 0).mean()), 1),
        "border_vertices": int(border.sum()),
    }
    Path(out).with_name("coverage.json").write_text(json.dumps(summary))
    print("coverage:", json.dumps(summary))


if __name__ == "__main__":
    main()
