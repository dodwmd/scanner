#!/usr/bin/env python3
"""Make a phone-friendly copy of a GLB: shrink and re-compress the embedded textures.

Textures are ~85% of a finished model (an 8-atlas room is 45 MB, 37 MB of it JPEG). Geometry is left
untouched. Runs inside the image (needs Pillow).
Usage: slim_glb.py in.glb out.glb [MAX_PX=1536] [QUALITY=78]"""
import io, json, struct, sys
from pathlib import Path


def read_glb(path):
    data = Path(path).read_bytes()
    magic, version, _ = struct.unpack("<4sII", data[:12])
    if magic != b"glTF" or version != 2:
        raise ValueError(f"{path} is not a GLB 2.0 file")
    jlen = struct.unpack("<I", data[12:16])[0]
    doc = json.loads(data[20:20 + jlen])
    off = 20 + jlen
    blen = struct.unpack("<I", data[off:off + 4])[0]
    return doc, data[off + 8:off + 8 + blen]


def write_glb(path, doc, binary):
    j = json.dumps(doc, separators=(",", ":")).encode()
    j += b" " * (-len(j) % 4)
    binary = bytes(binary) + b"\0" * (-len(binary) % 4)
    out = struct.pack("<4sII", b"glTF", 2, 12 + 8 + len(j) + 8 + len(binary))
    out += struct.pack("<I4s", len(j), b"JSON") + j + struct.pack("<I4s", len(binary), b"BIN\0") + binary
    tmp = Path(str(path) + ".tmp")
    tmp.write_bytes(out)
    tmp.replace(path)


def slim(src, dst, max_px=1536, quality=78):
    """Returns (old_bytes, new_bytes)."""
    from PIL import Image
    doc, binary = read_glb(src)
    views = doc["bufferViews"]
    images = doc.get("images", [])
    replaced = {}
    for img in images:
        if "bufferView" not in img:
            continue
        v = views[img["bufferView"]]
        raw = binary[v.get("byteOffset", 0):v.get("byteOffset", 0) + v["byteLength"]]
        pic = Image.open(io.BytesIO(raw)).convert("RGB")
        if max(pic.size) > max_px:
            s = max_px / max(pic.size)
            pic = pic.resize((max(1, round(pic.width * s)), max(1, round(pic.height * s))), Image.LANCZOS)
        buf = io.BytesIO()
        pic.save(buf, "JPEG", quality=quality, optimize=True)
        replaced[img["bufferView"]] = buf.getvalue()
        img["mimeType"] = "image/jpeg"
    # rebuild the binary: copy every view, swapping in the new image bytes
    out = bytearray()
    for i, v in enumerate(views):
        while len(out) % 4:
            out.append(0)
        start = v.get("byteOffset", 0)
        chunk = replaced.get(i, binary[start:start + v["byteLength"]])
        v["byteOffset"] = len(out)
        v["byteLength"] = len(chunk)
        out += chunk
    while len(out) % 4:
        out.append(0)
    doc["buffers"] = [{"byteLength": len(out)}]
    for v in views:
        v["buffer"] = 0
    write_glb(dst, doc, out)
    return Path(src).stat().st_size, Path(dst).stat().st_size


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    old, new = slim(sys.argv[1], sys.argv[2], *(int(a) for a in sys.argv[3:5]))
    print(f"slim: {old / 1e6:.1f} MB -> {new / 1e6:.1f} MB")
