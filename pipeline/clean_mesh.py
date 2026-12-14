#!/usr/bin/env python3
"""Drop small disconnected components (floaters) from a PLY mesh. Runs inside the image.
Usage: clean_mesh.py in.ply out.ply MIN_FRAC   (keep components with >= MIN_FRAC of total faces)"""
import sys
import numpy as np
import trimesh

src, dst, min_frac = sys.argv[1], sys.argv[2], float(sys.argv[3])
m = trimesh.load(src, process=False, force="mesh")
labels = trimesh.graph.connected_component_labels(m.face_adjacency, node_count=len(m.faces))
counts = np.bincount(labels)
keep = counts >= max(1, min_frac * len(m.faces))
mask = keep[labels]
print(f"components={len(counts)} kept={int(keep.sum())} "
      f"faces {len(m.faces)} -> {int(mask.sum())} (largest={counts.max()})")
m.update_faces(mask)
m.remove_unreferenced_vertices()
m.export(dst)
