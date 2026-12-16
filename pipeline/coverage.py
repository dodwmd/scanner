#!/usr/bin/env python3
"""Colour a coarse mesh by how well the photos cover it. Runs inside the image.

Usage: coverage.py UNDISTORTED_DIR MESH.ply OUT.glb [SESSION.json]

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


MIN_FIT_IMAGES, MIN_FIT_R = 15, 0.85
WINDS = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]


def compass_frame(images, headings):
    """Relate the SfM frame to the real world using the compass headings the phone recorded.

    SfM coordinates are arbitrary, so: "up" is the normal of the plane that the cameras' viewing
    directions lie in (people turn about a vertical axis), signed so image-down points down; then
    the horizontal azimuth of each camera is compared with its recorded heading. One offset fits
    all of them if the model and the compass agree. Returns None when they do not (too few photos,
    scattered fit), in which case the app falls back to generic advice. R is the circular
    resultant length of the residuals: 1 = perfect, 0 = no relation."""
    rows = [(rotation(q), headings.get(name)) for name, q, _t, _c in images]
    rows = [(R, h) for R, h in rows if h is not None]
    if len(rows) < MIN_FIT_IMAGES:
        return None
    view = np.array([R[2] for R, _ in rows])
    down = np.array([R[1] for R, _ in rows])
    head = np.array([h for _, h in rows], float)
    up = np.linalg.svd(view, full_matrices=False)[2][2]
    if (-down.mean(axis=0)) @ up < 0:
        up = -up
    e1 = np.cross(up, [1.0, 0.0, 0.0])
    if np.linalg.norm(e1) < 0.1:
        e1 = np.cross(up, [0.0, 1.0, 0.0])
    e1 /= np.linalg.norm(e1)
    e2 = np.cross(up, e1)
    az = np.degrees(np.arctan2(view @ e2, view @ e1))
    r = np.exp(1j * np.radians(head + az)).mean()
    if abs(r) < MIN_FIT_R:
        return None
    return {"up": up, "e1": e1, "e2": e2, "offset": float(np.degrees(np.angle(r))), "fit": float(abs(r))}


def bearing_of(frame, direction):
    """Compass bearing (0 = north, clockwise) of a direction given in SfM coordinates."""
    az = np.degrees(np.arctan2(direction @ frame["e2"], direction @ frame["e1"]))
    return float((frame["offset"] - az) % 360)


def wind(bearing):
    return WINDS[int(((bearing + 22.5) % 360) // 45)]


def gap_clusters(centres, normals, gap, edges, frame, origin, heights, top=4, min_share=1.0):
    """The biggest connected patches of gap faces, located from [origin] (the middle of the walk).

    centres/normals: per face; gap: bool per face; edges: (n, 2) pairs of adjacent faces;
    heights: per-vertex height along 'up' (to say how high a patch is relative to the model).
    Returns [{bearing, direction, height, surface, share}] biggest first; share is % of all faces."""
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    idx = np.nonzero(gap)[0]
    if not len(idx):
        return []
    remap = np.full(len(gap), -1)
    remap[idx] = np.arange(len(idx))
    keep = gap[edges[:, 0]] & gap[edges[:, 1]]
    a, b = remap[edges[keep, 0]], remap[edges[keep, 1]]
    n = len(idx)
    _, label = connected_components(coo_matrix((np.ones(len(a)), (a, b)), shape=(n, n)), directed=False)
    lo, hi = np.percentile(heights, [2, 98])
    out = []
    for lab in np.unique(label):
        members = idx[label == lab]
        share = 100.0 * len(members) / len(gap)
        if share < min_share:
            continue
        c = centres[members].mean(axis=0)
        nrm = normals[members].mean(axis=0)
        frac = float(np.clip(((c @ frame["up"]) - lo) / max(hi - lo, 1e-9), 0, 1))
        flat = abs(nrm @ frame["up"]) / max(np.linalg.norm(nrm), 1e-9) > 0.75
        surface = ("floor" if frac < 0.5 else "ceiling") if flat else "wall"
        height = "low" if frac < 0.33 else ("high" if frac > 0.67 else "middle")
        b = bearing_of(frame, c - origin)
        out.append({"bearing": round(b), "direction": wind(b), "height": height,
                    "surface": surface, "share": round(share, 1)})
    out.sort(key=lambda g: -g["share"])
    return out[:top]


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
    gaps = None
    if len(sys.argv) > 4:
        try:
            sess = json.loads(Path(sys.argv[4]).read_text())
            headings = {Path(p["file"]).name: p.get("heading") for p in sess.get("photos", [])}
            frame = compass_frame(images, headings)
        except (OSError, ValueError, KeyError):
            frame = None
        if frame is not None:
            origin = np.mean([-rotation(q).T @ t for _, q, t, _ in images], axis=0)
            fc = verts[faces].mean(axis=1)
            gaps = gap_clusters(fc, np.asarray(mesh.face_normals, float), fgrade == 0,
                                np.asarray(mesh.face_adjacency), frame, origin, verts @ frame["up"])
            print(f"compass fit R={frame['fit']:.2f}; {len(gaps)} gap patches")
        else:
            print("compass fit too weak for gap bearings")
    summary = {
        "gaps": gaps,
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
