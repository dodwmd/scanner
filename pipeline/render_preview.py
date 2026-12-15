#!/usr/bin/env python3
"""Render 3 software-GL views of a GLB to a PNG. Runs inside the scanner-pipeline image.
Usage: render_preview.py model.glb preview.png"""
import os, sys
os.environ["PYOPENGL_PLATFORM"] = "osmesa"
import numpy as np, trimesh, pyrender
from PIL import Image

scene_t = trimesh.load(sys.argv[1], force="scene")
scene = pyrender.Scene.from_trimesh_scene(scene_t, ambient_light=[0.6] * 3,
                                          bg_color=[0.85, 0.88, 0.92, 1.0])
b = scene_t.bounds
c = b.mean(0)
r = np.linalg.norm(b[1] - b[0]) / 2
renderer = pyrender.OffscreenRenderer(1000, 700)


def cam_pose(az, el, dist):
    az, el = np.radians(az), np.radians(el)
    pos = c + dist * np.array([np.cos(el) * np.sin(az), np.sin(el), np.cos(el) * np.cos(az)])
    f = c - pos
    f /= np.linalg.norm(f)
    up = np.array([0, 1, 0.0])  # the pipeline writes y-up GLBs (see finalize_glb)
    s = np.cross(f, up)
    s /= np.linalg.norm(s)
    u = np.cross(s, f)
    m = np.eye(4)
    m[:3, 0], m[:3, 1], m[:3, 2], m[:3, 3] = s, u, -f, pos
    return m


views = []
for az in (0, 60, 120):
    pose = cam_pose(az, -15, r * 1.4)
    cam = scene.add(pyrender.PerspectiveCamera(yfov=np.pi / 3), pose=pose)
    light = scene.add(pyrender.DirectionalLight(color=[1, 1, 1], intensity=4.0), pose=pose)
    views.append(renderer.render(scene)[0])
    scene.remove_node(cam)
    scene.remove_node(light)
Image.fromarray(np.hstack(views)).save(sys.argv[2])
print("saved", sys.argv[2])
