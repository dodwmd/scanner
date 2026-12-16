#!/usr/bin/env python3
"""Make a Wavefront OBJ package (model.obj + model.mtl + textures, zipped) from a GLB, for apps that
cannot open GLB (Blender, MeshLab, CAD and many desktop viewers read OBJ). The textures are copied
out of the GLB untouched (still JPEG, no re-encoding). Runs inside the image (needs numpy).
Usage: export_obj.py in.glb out.zip"""
import sys, zipfile
from pathlib import Path
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from glb_util import merge_buffers, read_glb

DTYPES = {5126: "<f4", 5125: "<u4", 5123: "<u2", 5121: "u1"}
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3}


def accessor(doc, binary, i):
    a = doc["accessors"][i]
    v = doc["bufferViews"][a["bufferView"]]
    dt = np.dtype(DTYPES[a["componentType"]])
    n = a["count"] * WIDTH[a["type"]]
    off = v.get("byteOffset", 0) + a.get("byteOffset", 0)
    arr = np.frombuffer(binary, dtype=dt, count=n, offset=off)
    return arr.reshape(a["count"], WIDTH[a["type"]]) if a["type"] != "SCALAR" else arr


def node_matrix(doc):
    for node in doc.get("nodes", []):
        if "mesh" in node and "matrix" in node:
            return np.array(node["matrix"], float).reshape(4, 4).T  # glTF is column-major
    return np.eye(4)


def export(src, dst):
    doc, binary = read_glb(src)
    doc, binary = merge_buffers(doc, binary, Path(src).parent)
    m = node_matrix(doc)
    textures = {}  # material index -> (file name, bytes)
    for mi, mat in enumerate(doc.get("materials", [])):
        tex = mat.get("pbrMetallicRoughness", {}).get("baseColorTexture", {}).get("index")
        if tex is None:
            continue
        img = doc["images"][doc["textures"][tex]["source"]]
        v = doc["bufferViews"][img["bufferView"]]
        off = v.get("byteOffset", 0)
        ext = "png" if img.get("mimeType") == "image/png" else "jpg"
        textures[mi] = (f"texture_{mi}.{ext}", binary[off:off + v["byteLength"]])
    obj = ["# Meshwalk model (y-up)", "mtllib model.mtl"]
    base = 1
    for mesh in doc["meshes"]:
        for prim in mesh["primitives"]:
            pos = accessor(doc, binary, prim["attributes"]["POSITION"]).astype(float)
            pos = pos @ m[:3, :3].T + m[:3, 3]
            uv = accessor(doc, binary, prim["attributes"]["TEXCOORD_0"]) if "TEXCOORD_0" in prim["attributes"] else None
            if uv is not None:  # OpenMVS leaves NaN/huge UVs on a few unused vertices; OBJ readers choke on them
                uv = np.where(np.isfinite(uv) & (np.abs(uv) < 1e4), uv, 0.0)
            idx = accessor(doc, binary, prim["indices"]).astype(np.int64).reshape(-1, 3) + base
            obj.append(f"o part{prim.get('material', 0)}")
            if prim.get("material") in textures:
                obj.append(f"usemtl mat{prim['material']}")
            obj += ["v %.5f %.5f %.5f" % tuple(p) for p in pos]
            if uv is not None:
                obj += ["vt %.5f %.5f" % (u, 1.0 - v) for u, v in uv]
                obj += ["f %d/%d %d/%d %d/%d" % (a, a, b, b, c, c) for a, b, c in idx]
            else:
                obj += ["f %d %d %d" % tuple(f) for f in idx]
            base += len(pos)
    mtl = []
    for mi, (name, _) in textures.items():
        mtl += [f"newmtl mat{mi}", "Ka 1 1 1", "Kd 1 1 1", f"map_Kd {name}", ""]
    with zipfile.ZipFile(dst, "w") as z:
        z.writestr("model.obj", "\n".join(obj) + "\n", zipfile.ZIP_DEFLATED)
        z.writestr("model.mtl", "\n".join(mtl), zipfile.ZIP_DEFLATED)
        for _, (name, data) in textures.items():
            z.writestr(name, data, zipfile.ZIP_STORED)
    return Path(dst).stat().st_size


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    print(f"obj package: {export(sys.argv[1], sys.argv[2]) / 1e6:.1f} MB")
