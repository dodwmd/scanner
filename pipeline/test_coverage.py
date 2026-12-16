"""coverage.analyse/classify on a synthetic scene. Needs numpy (run inside the image):
  docker run --rm -v $PWD:/t -w /t scanner-pipeline python3 test_coverage.py"""
import unittest
import numpy as np
import coverage

W, H = 100, 100
CAMS = {1: (W, H, 100.0, 100.0, 50.0, 50.0)}


def cam(x):
    # identity rotation, camera at (x, 0, 0) looking down +z
    return ("c.jpg", (1.0, 0.0, 0.0, 0.0), np.array([-x, 0.0, 0.0]), 1)


def run(verts, xs):
    verts = np.array(verts, float)
    normals = np.tile([0.0, 0.0, -1.0], (len(verts), 1))  # wall facing the cameras
    img = np.full((H, W, 3), 200, np.uint8)
    return coverage.analyse(verts, normals, CAMS, [cam(x) for x in xs], lambda n: img)


class T(unittest.TestCase):
    def test_wide_baseline_is_good(self):
        count, spread, colour = run([[0, 0, 5]], [-2, 0, 2])
        self.assertEqual(count[0], 3)
        self.assertGreater(spread[0], 40)
        self.assertEqual(coverage.classify(count, spread)[0], 2)
        self.assertEqual(colour[0].tolist(), [200, 200, 200])

    def test_same_spot_is_weak(self):
        count, spread, _ = run([[0, 0, 5]], [0, 0.01, 0.02])
        self.assertEqual(count[0], 3)
        self.assertEqual(coverage.classify(count, spread)[0], 1)

    def test_two_views_weak_one_or_none_gap(self):
        _, _, _ = run([[0, 0, 5]], [0])
        c1, s1, _ = run([[0, 0, 5]], [0])
        c2, s2, _ = run([[0, 0, 5]], [-2, 2])
        c0, s0, _ = run([[40, 0, 5]], [0])  # far outside the frame
        self.assertEqual(coverage.classify(c1, s1)[0], 0)
        self.assertEqual(coverage.classify(c2, s2)[0], 1)
        self.assertEqual(coverage.classify(c0, s0)[0], 0)

    def test_behind_camera_and_grazing_not_counted(self):
        c, _, _ = run([[0, 0, -5]], [0])
        self.assertEqual(c[0], 0)
        verts = np.array([[0, 0, 5.0]])
        grazing = np.array([[1.0, 0.0, 0.0]])  # surface edge-on to the camera
        c, _, _ = coverage.analyse(verts, grazing, CAMS, [cam(0)], lambda n: None)
        self.assertEqual(c[0], 0)

    def test_boundary_vertices(self):
        faces = np.array([[0, 1, 2], [1, 3, 2]])  # two triangles sharing edge 1-2
        self.assertEqual(sorted(coverage.boundary_vertices(faces)), [0, 1, 2, 3])
        closed = np.array([[0, 1, 2], [0, 2, 3], [0, 3, 1], [1, 3, 2]])  # tetrahedron
        self.assertEqual(len(coverage.boundary_vertices(closed)), 0)


if __name__ == "__main__":
    unittest.main()
