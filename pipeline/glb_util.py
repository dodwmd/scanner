"""GLB reading/writing helpers, standard library only (shared by reconstruct.py and the in-image tools).

OpenMVS writes one buffer per texture atlas: the first lives in the GLB's BIN chunk and the others as
base64 data: URIs inside the JSON. Valid glTF, but 33% bigger than needed and several tools only read the
BIN chunk. merge_buffers folds everything into the single BIN chunk."""
import base64, json, struct
from pathlib import Path


def read_glb(path):
    """-> (json document, BIN chunk bytes)"""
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


def buffer_bytes(doc, binary, i, base_dir=None):
    """Bytes of buffer i: the BIN chunk (buffer 0 without a uri), a data: URI, or a sidecar file."""
    buf = doc["buffers"][i]
    uri = buf.get("uri")
    if uri is None:
        return binary
    if uri.startswith("data:"):
        return base64.b64decode(uri.split(",", 1)[1])
    return (Path(base_dir or ".") / uri).read_bytes()


def merge_buffers(doc, binary, base_dir=None):
    """Return (doc, binary) where every bufferView points into one buffer 0 (the BIN chunk)."""
    if len(doc["buffers"]) == 1 and "uri" not in doc["buffers"][0]:
        return doc, bytes(binary)
    sources = {}
    out = bytearray()
    for v in doc["bufferViews"]:
        b = v["buffer"]
        if b not in sources:
            sources[b] = buffer_bytes(doc, binary, b, base_dir)
        while len(out) % 4:
            out.append(0)
        start = v.get("byteOffset", 0)
        chunk = sources[b][start:start + v["byteLength"]]
        v["buffer"], v["byteOffset"], v["byteLength"] = 0, len(out), len(chunk)
        out += chunk
    while len(out) % 4:
        out.append(0)
    doc["buffers"] = [{"byteLength": len(out)}]
    return doc, bytes(out)
