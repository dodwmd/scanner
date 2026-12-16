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


def quat(R):
    """Rotation matrix -> (w, x, y, z), numerically safe for any rotation (Shepperd's method)."""
    t = np.trace(R)
    if t > 0:
        w = np.sqrt(1 + t) / 2
        return (w, (R[2, 1] - R[1, 2]) / (4 * w), (R[0, 2] - R[2, 0]) / (4 * w), (R[1, 0] - R[0, 1]) / (4 * w))
    i = int(np.argmax(np.diag(R)))
    j, k = (i + 1) % 3, (i + 2) % 3
    r = np.sqrt(1 + R[i, i] - R[j, j] - R[k, k]) / 2
    q = np.zeros(4)
    q[1 + i] = r
    q[0] = (R[k, j] - R[j, k]) / (4 * r)
    q[1 + j] = (R[j, i] + R[i, j]) / (4 * r)
    q[1 + k] = (R[k, i] + R[i, k]) / (4 * r)
    return tuple(q)


def ring_of_cameras(n=40, offset=30.0, noise=0.0, seed=1):
    """Cameras at the origin turning through a full circle, world up = +z, pitched up and down a bit.
    Returns (images, headings) where heading = offset - azimuth, as a compass would read."""
    rng = np.random.default_rng(seed)
    images, headings = [], {}
    for i in range(n):
        az = 360.0 * i / n
        pitch = np.radians(12 * np.sin(i * 0.9))
        a = np.radians(az)
        fwd = np.array([np.cos(a) * np.cos(pitch), np.sin(a) * np.cos(pitch), np.sin(pitch)])
        down = np.array([-np.cos(a) * np.sin(pitch), -np.sin(a) * np.sin(pitch), -np.cos(pitch)])
        right = np.cross(down, fwd)
        R = np.vstack([right, down, fwd])
        images.append((f"i{i}.jpg", quat(R), -R @ np.zeros(3), 1))
        headings[f"i{i}.jpg"] = (offset - az + rng.normal(0, noise)) % 360
    return images, headings


class Compass(unittest.TestCase):
    def test_recovers_offset_and_bearings(self):
        images, headings = ring_of_cameras()
        f = coverage.compass_frame(images, headings)
        self.assertIsNotNone(f)
        self.assertGreater(f["fit"], 0.99)
        self.assertAlmostEqual(f["up"][2], 1.0, places=1)
        # looking along +x of the SfM frame is azimuth 0 -> compass heading = offset (30)
        self.assertAlmostEqual(coverage.bearing_of(f, np.array([1.0, 0, 0])), 30.0, delta=3)
        # +y is a quarter turn counter-clockwise from above = 90 degrees less on a compass
        self.assertAlmostEqual(coverage.bearing_of(f, np.array([0, 1.0, 0])), 300.0, delta=3)

    def test_phone_compass_noise_still_fits(self):
        images, headings = ring_of_cameras(noise=20)
        f = coverage.compass_frame(images, headings)
        self.assertIsNotNone(f)
        self.assertAlmostEqual(coverage.bearing_of(f, np.array([1.0, 0, 0])), 30.0, delta=15)

    def test_unrelated_headings_give_no_bearings(self):
        images, _ = ring_of_cameras()
        rng = np.random.default_rng(3)
        junk = {n: float(rng.uniform(0, 360)) for n, *_ in images}
        self.assertIsNone(coverage.compass_frame(images, junk))

    def test_too_few_photos(self):
        images, headings = ring_of_cameras(n=10)
        self.assertIsNone(coverage.compass_frame(images, headings))
        images, headings = ring_of_cameras()
        self.assertIsNone(coverage.compass_frame(images, {}))

    def test_wind_names(self):
        self.assertEqual([coverage.wind(b) for b in (0, 44, 90, 200, 359)],
                         ["north", "north-east", "east", "south", "north"])


class Gaps(unittest.TestCase):
    def test_patches_get_bearing_height_and_surface(self):
        images, headings = ring_of_cameras()
        f = coverage.compass_frame(images, headings)
        # 3 patches of 10 faces each (a chain), one big gap patch on the wall at +x, high up (z=2.5),
        # one on the floor at -y, one tiny one that is ignored
        centres, normals, gap = [], [], []

        def patch(pos, normal, n, is_gap=True):
            for k in range(n):
                centres.append(np.array(pos) + [0, 0, 0.01 * k])
                normals.append(normal)
                gap.append(is_gap)

        patch([4, 0, 2.5], [-1, 0, 0], 12)
        patch([0, -4, -1.5], [0, 0, 1], 8)
        patch([-4, 0, 0], [1, 0, 0], 1)
        patch([0, 4, 0], [0, -1, 0], 60, is_gap=False)
        centres, normals, gap = np.array(centres), np.array(normals, float), np.array(gap)
        edges = np.array([[i, i + 1] for i in range(len(gap) - 1)
                          if (i < 11) or (12 <= i < 19) or (21 <= i < 80)])
        heights = np.array([-1.5, 0, 0, 2.5, 2.5, 0])
        out = coverage.gap_clusters(centres, normals, gap, edges, f, np.zeros(3), heights, min_share=2.0)
        self.assertEqual([g["surface"] for g in out], ["wall", "floor"])
        self.assertEqual(out[0]["height"], "high")
        self.assertEqual(out[1]["height"], "low")
        self.assertAlmostEqual(out[0]["bearing"], 30, delta=3)   # +x
        self.assertAlmostEqual(out[1]["bearing"], 30 + 90, delta=3)  # -y = quarter turn clockwise
        self.assertEqual(out[0]["direction"], "north-east")
        self.assertGreater(out[0]["share"], out[1]["share"])

    def test_no_gaps(self):
        images, headings = ring_of_cameras()
        f = coverage.compass_frame(images, headings)
        out = coverage.gap_clusters(np.zeros((3, 3)), np.zeros((3, 3)), np.zeros(3, bool),
                                    np.zeros((0, 2), int), f, np.zeros(3), np.zeros(3))
        self.assertEqual(out, [])


if __name__ == "__main__":
    unittest.main()
