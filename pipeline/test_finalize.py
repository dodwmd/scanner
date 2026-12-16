import json, struct, sys, tempfile, unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import glb_util
import reconstruct


def make_glb(path, jpg_name="tex.jpg"):
    doc = {"asset": {"version": "2.0"}, "buffers": [{"byteLength": 4}],
           "bufferViews": [{"buffer": 0, "byteLength": 4}],
           "images": [{"uri": jpg_name}],
           "nodes": [{"mesh": 0, "matrix": [1, 0, 0, 0, 0, 0, -1, 0, 0, 1, 0, 0, 0, 0, 0, 1]}]}
    j = json.dumps(doc).encode()
    j += b" " * (-len(j) % 4)
    b = b"\x01\x02\x03\x04"
    path.write_bytes(struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(j) + 8 + len(b))
                     + struct.pack("<I4s", len(j), b"JSON") + j + struct.pack("<I4s", len(b), b"BIN\0") + b)


def parse(path):
    d = path.read_bytes()
    jl = struct.unpack("<I", d[12:16])[0]
    doc = json.loads(d[20:20 + jl])
    bl = struct.unpack("<I", d[20 + jl:24 + jl])[0]
    return doc, d[28 + jl:28 + jl + bl], len(d), struct.unpack("<I", d[8:12])[0]


class Finalize(unittest.TestCase):
    def test_embeds_texture_and_rolls_upright(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "tex.jpg").write_bytes(b"\xff\xd8JPEGDATA\xff\xd9")
            make_glb(t / "m.glb")
            reconstruct.finalize_glb(t / "m.glb")
            doc, binary, size, declared = parse(t / "m.glb")
            self.assertEqual(size, declared)
            img = doc["images"][0]
            self.assertNotIn("uri", img)
            self.assertEqual(img["mimeType"], "image/jpeg")
            v = doc["bufferViews"][img["bufferView"]]
            self.assertEqual(binary[v["byteOffset"]:v["byteOffset"] + v["byteLength"]], b"\xff\xd8JPEGDATA\xff\xd9")
            self.assertEqual(doc["buffers"][0]["byteLength"], len(binary))
            self.assertEqual(doc["nodes"][0]["matrix"][5], -1)  # y flipped
            before = (t / "m.glb").read_bytes()
            reconstruct.finalize_glb(t / "m.glb")  # idempotent
            self.assertEqual((t / "m.glb").read_bytes(), before)

    def test_missing_texture_is_an_error(self):
        with tempfile.TemporaryDirectory() as t:
            make_glb(Path(t) / "m.glb", "gone.jpg")
            with self.assertRaises(SystemExit):
                reconstruct.finalize_glb(Path(t) / "m.glb")


class MergeBuffers(unittest.TestCase):
    def test_data_uri_buffers_are_folded_into_the_bin_chunk(self):
        import base64
        geo2 = bytes(range(16))
        doc = {"asset": {"version": "2.0"},
               "buffers": [{"byteLength": 4},
                           {"byteLength": 16, "uri": "data:application/octet-stream;base64," + base64.b64encode(geo2).decode()}],
               "bufferViews": [{"buffer": 0, "byteLength": 4}, {"buffer": 1, "byteOffset": 4, "byteLength": 8}],
               "nodes": [{"mesh": 0}]}
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            glb_util.write_glb(t / "m.glb", doc, b"\x01\x02\x03\x04")
            reconstruct.finalize_glb(t / "m.glb")
            d2, b2, size, declared = parse(t / "m.glb")
            self.assertEqual(size, declared)
            self.assertEqual(len(d2["buffers"]), 1)
            self.assertNotIn("uri", d2["buffers"][0])
            v0, v1 = d2["bufferViews"]
            self.assertEqual(b2[v0["byteOffset"]:v0["byteOffset"] + 4], b"\x01\x02\x03\x04")
            self.assertEqual(b2[v1["byteOffset"]:v1["byteOffset"] + 8], geo2[4:12])
            self.assertEqual({v["buffer"] for v in d2["bufferViews"]}, {0})


class PickModel(unittest.TestCase):
    def make(self, root, sizes):
        for name, n in sizes.items():
            d = Path(root) / name
            d.mkdir()
            (d / "images.bin").write_bytes(b"x" * n)

    def test_largest_model_wins_even_if_not_zero(self):
        with tempfile.TemporaryDirectory() as t:
            self.make(t, {"0": 300, "1": 90000, "2": 5000})
            self.assertEqual(reconstruct.pick_model(t).name, "1")

    def test_single_and_empty(self):
        with tempfile.TemporaryDirectory() as t:
            self.assertIsNone(reconstruct.pick_model(t))
            self.make(t, {"0": 10})
            self.assertEqual(reconstruct.pick_model(t).name, "0")
            (Path(t) / "junk").mkdir()  # directories without a model are ignored
            self.assertEqual(reconstruct.pick_model(t).name, "0")


class Report(unittest.TestCase):
    def model(self, root, name, n):
        d = Path(root) / name
        d.mkdir()
        (d / "images.bin").write_bytes(struct.pack("<Q", n) + b"x" * n * 10)

    def test_counts_used_stray_and_unmatched(self):
        with tempfile.TemporaryDirectory() as t:
            t = Path(t)
            (t / "sparse").mkdir()
            self.model(t / "sparse", "0", 3)
            self.model(t / "sparse", "1", 40)
            (t / "filter_report.json").write_text(json.dumps({"kept": 50, "rejected_blurry": 4}))
            r = reconstruct.build_report(t, t / "sparse", t / "sparse" / "1")
            self.assertEqual((r["photos"], r["blurry"], r["used"], r["stray"], r["unmatched"], r["models"]),
                             (54, 4, 40, 3, 7, 2))
            self.assertEqual(json.loads((t / "report.json").read_text()), r)


if __name__ == "__main__":
    unittest.main()
