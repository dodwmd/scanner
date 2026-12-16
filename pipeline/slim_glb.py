#!/usr/bin/env python3
"""Make a phone-friendly copy of a GLB: shrink and re-compress the embedded textures.

Textures are ~85% of a finished model (an 8-atlas room is 45 MB, 37 MB of it JPEG). Geometry is left
untouched. Runs inside the image (needs Pillow).
Usage: slim_glb.py in.glb out.glb [MAX_PX=1536] [QUALITY=78]"""
import io, sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from glb_util import merge_buffers, read_glb, write_glb  # noqa: E402,F401


def slim(src, dst, max_px=1536, quality=78):
    """Returns (old_bytes, new_bytes)."""
    from PIL import Image
    doc, binary = read_glb(src)
    doc, binary = merge_buffers(doc, binary, Path(src).parent)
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
