import io, struct, sys, tempfile, unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import slim_glb

try:
    from PIL import Image
except ImportError:  # only the pipeline image has Pillow
    Image = None


def jpeg(size, quality=95):
    import os
    buf = io.BytesIO()
    Image.frombytes("RGB", size, os.urandom(size[0] * size[1] * 3)).save(buf, "JPEG", quality=quality)
    return buf.getvalue()


@unittest.skipIf(Image is None, "Pillow not installed")
class Slim(unittest.TestCase):
    def test_shrinks_textures_and_keeps_geometry(self):
        geom = struct.pack("<9f", 0, 0, 0, 1, 0, 0, 0, 1, 0)
        tex = jpeg((600, 400))
        doc = {"asset": {"version": "2.0"}, "buffers": [{"byteLength": len(geom) + len(tex)}],
               "bufferViews": [{"buffer": 0, "byteLength": len(geom)},
                               {"buffer": 0, "byteOffset": len(geom), "byteLength": len(tex)}],
               "images": [{"bufferView": 1, "mimeType": "image/jpeg"}]}
        with tempfile.TemporaryDirectory() as t:
            src, dst = Path(t) / "a.glb", Path(t) / "b.glb"
            slim_glb.write_glb(src, doc, geom + tex)
            old, new = slim_glb.slim(src, dst, max_px=200, quality=70)
            self.assertLess(new, old)
            d2, b2 = slim_glb.read_glb(dst)
            v0, v1 = d2["bufferViews"]
            self.assertEqual(b2[v0["byteOffset"]:v0["byteOffset"] + v0["byteLength"]], geom)
            im = Image.open(io.BytesIO(b2[v1["byteOffset"]:v1["byteOffset"] + v1["byteLength"]]))
            self.assertEqual(im.size, (200, 133))
            self.assertEqual(d2["buffers"][0]["byteLength"], len(b2))
            self.assertEqual(v1["byteOffset"] % 4, 0)

    def test_geometry_in_a_second_data_uri_buffer_survives(self):
        import base64
        geo = struct.pack("<9f", 5, 6, 7, 8, 9, 10, 11, 12, 13)
        tex = jpeg((300, 300))
        doc = {"asset": {"version": "2.0"},
               "buffers": [{"byteLength": len(tex)},
                           {"byteLength": len(geo), "uri": "data:application/octet-stream;base64," + base64.b64encode(geo).decode()}],
               "bufferViews": [{"buffer": 0, "byteLength": len(tex)}, {"buffer": 1, "byteLength": len(geo)}],
               "images": [{"bufferView": 0, "mimeType": "image/jpeg"}]}
        with tempfile.TemporaryDirectory() as t:
            src, dst = Path(t) / "a.glb", Path(t) / "b.glb"
            slim_glb.write_glb(src, doc, tex)
            slim_glb.slim(src, dst, max_px=100)
            d2, b2 = slim_glb.read_glb(dst)
            self.assertEqual(len(d2["buffers"]), 1)
            v = d2["bufferViews"][1]
            self.assertEqual(b2[v["byteOffset"]:v["byteOffset"] + v["byteLength"]], geo)


if __name__ == "__main__":
    unittest.main()
