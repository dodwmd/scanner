#!/usr/bin/env python3
"""Writes app/assets/sample/sample_room.glb: a small synthetic low-poly room (NOT a real scan).

Pure standard library. Run: python3 tools/make_sample_glb.py
"""
import json
import struct
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "app/assets/sample/sample_room.glb"

# name, (x0,y0,z0), (x1,y1,z1), RGB 0..255. Metres, y up. The room is open at the front and top.
BOXES = [
    ("floor", (-2.0, -0.05, -1.6), (2.0, 0.0, 1.6), (176, 140, 104)),
    ("rug", (-1.1, 0.0, -0.5), (0.7, 0.012, 0.9), (70, 96, 110)),
    ("wall_back", (-2.0, 0.0, -1.7), (2.0, 2.5, -1.6), (226, 224, 218)),
    ("wall_left", (-2.1, 0.0, -1.7), (-2.0, 2.5, 1.6), (214, 212, 206)),
    ("wall_right", (2.0, 0.0, -1.7), (2.1, 2.5, 1.6), (214, 212, 206)),
    ("window", (-0.6, 0.9, -1.59), (0.8, 2.0, -1.57), (150, 196, 224)),
    ("sofa_base", (-1.7, 0.0, -1.5), (-0.1, 0.42, -0.65), (62, 128, 120)),
    ("sofa_back", (-1.7, 0.42, -1.5), (-0.1, 0.9, -1.3), (54, 112, 105)),
    ("sofa_arm_l", (-1.7, 0.42, -1.3), (-1.5, 0.65, -0.65), (54, 112, 105)),
    ("sofa_arm_r", (-0.3, 0.42, -1.3), (-0.1, 0.65, -0.65), (54, 112, 105)),
    ("table_top", (0.0, 0.42, -0.1), (0.9, 0.46, 0.6), (120, 80, 50)),
    ("table_leg1", (0.05, 0.0, -0.05), (0.12, 0.42, 0.02), (96, 62, 38)),
    ("table_leg2", (0.78, 0.0, -0.05), (0.85, 0.42, 0.02), (96, 62, 38)),
    ("table_leg3", (0.05, 0.0, 0.48), (0.12, 0.42, 0.55), (96, 62, 38)),
    ("table_leg4", (0.78, 0.0, 0.48), (0.85, 0.42, 0.55), (96, 62, 38)),
    ("shelf", (1.3, 0.0, -1.55), (1.95, 1.7, -1.2), (150, 110, 74)),
    ("book1", (1.35, 1.0, -1.5), (1.5, 1.35, -1.25), (190, 80, 70)),
    ("book2", (1.52, 1.0, -1.5), (1.65, 1.3, -1.25), (230, 190, 90)),
    ("pot", (1.45, 0.0, 0.7), (1.8, 0.35, 1.05), (160, 96, 70)),
    ("plant", (1.5, 0.35, 0.75), (1.75, 0.95, 1.0), (72, 150, 84)),
]

FACES = [  # normal, 4 corner picks (0 = min, 1 = max per axis)
    ((0, 1, 0), [(0, 1, 0), (0, 1, 1), (1, 1, 1), (1, 1, 0)]),
    ((0, -1, 0), [(0, 0, 0), (1, 0, 0), (1, 0, 1), (0, 0, 1)]),
    ((0, 0, 1), [(0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1)]),
    ((0, 0, -1), [(0, 0, 0), (0, 1, 0), (1, 1, 0), (1, 0, 0)]),
    ((1, 0, 0), [(1, 0, 0), (1, 1, 0), (1, 1, 1), (1, 0, 1)]),
    ((-1, 0, 0), [(0, 0, 0), (0, 0, 1), (0, 1, 1), (0, 1, 0)]),
]


def build(extra=()):
    blob = bytearray()
    views, accessors, prims, materials = [], [], [], []

    def add_view(data, target):
        while len(blob) % 4:
            blob.append(0)
        views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data), "target": target})
        blob.extend(data)
        return len(views) - 1

    for name, lo, hi, rgb in list(BOXES) + list(extra):
        pos, nor, idx = [], [], []
        for n, corners in FACES:
            base = len(pos) // 3
            for c in corners:
                p = [hi[a] if c[a] else lo[a] for a in range(3)]
                pos += p
                nor += n
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        mins = [min(pos[i::3]) for i in range(3)]
        maxs = [max(pos[i::3]) for i in range(3)]
        pv = add_view(struct.pack(f"<{len(pos)}f", *pos), 34962)
        nv = add_view(struct.pack(f"<{len(nor)}f", *nor), 34962)
        iv = add_view(struct.pack(f"<{len(idx)}H", *idx), 34963)
        a = len(accessors)
        accessors += [
            {"bufferView": pv, "componentType": 5126, "count": len(pos) // 3, "type": "VEC3", "min": mins, "max": maxs},
            {"bufferView": nv, "componentType": 5126, "count": len(nor) // 3, "type": "VEC3"},
            {"bufferView": iv, "componentType": 5123, "count": len(idx), "type": "SCALAR"},
        ]
        materials.append({
            "name": name,
            "pbrMetallicRoughness": {
                "baseColorFactor": [round((c / 255) ** 2.2, 4) for c in rgb] + [1.0],
                "metallicFactor": 0.0,
                "roughnessFactor": 0.85,
            },
        })
        prims.append({"attributes": {"POSITION": a, "NORMAL": a + 1}, "indices": a + 2, "material": len(materials) - 1})

    gltf = {
        "asset": {"version": "2.0", "generator": "scanner tools/make_sample_glb.py (synthetic sample)"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": "sample_room"}],
        "meshes": [{"primitives": prims}],
        "materials": materials,
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(blob)}],
    }
    js = json.dumps(gltf, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    blob.extend(b"\0" * (-len(blob) % 4))
    total = 12 + 8 + len(js) + 8 + len(blob)
    return (
        struct.pack("<4sII", b"glTF", 2, total)
        + struct.pack("<II", len(js), 0x4E4F534A) + js
        + struct.pack("<II", len(blob), 0x004E4942) + bytes(blob)
    )


# Pink patches, as the coverage check would paint holes (used only by tools/demo_pipeline.py).
GAPS = [
    ("gap_wall", (-1.95, 0.3, -1.59), (-1.0, 1.4, -1.57), (255, 20, 147)),
    ("gap_floor", (0.9, 0.001, 0.8), (1.6, 0.012, 1.5), (255, 20, 147)),
]

if __name__ == "__main__":
    data = build()
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(data)
    print(f"wrote {OUT} ({len(data)} bytes)", file=sys.stderr)
