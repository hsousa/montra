#!/usr/bin/env python3
"""Rewrites a GLB with only what montra draws: shapes and material names, no textures. For adding a model to models/.

    scripts/slim-model.py <in.glb> <out.glb>
"""
import json, struct, sys

data = open(sys.argv[1], "rb").read()
length = struct.unpack_from("<I", data, 12)[0]
root, body = json.loads(data[20:20 + length]), data[28 + length:]
WIDTH = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}
SIZE = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}
out, views, accessors, kept = bytearray(), [], [], {}


def keep(index):
    if index not in kept:
        a = root["accessors"][index]
        view = root["bufferViews"][a["bufferView"]]
        row = WIDTH[a["type"]] * SIZE[a["componentType"]]
        start, stride = view.get("byteOffset", 0) + a.get("byteOffset", 0), view.get("byteStride", row)
        while len(out) % 4:
            out.append(0)
        views.append({"buffer": 0, "byteOffset": len(out), "byteLength": row * a["count"]})
        for i in range(a["count"]):
            out.extend(body[start + i * stride:start + i * stride + row])
        kept[index] = len(accessors)
        accessors.append({k: a[k] for k in ("componentType", "count", "type", "min", "max", "normalized") if k in a} | {"bufferView": len(views) - 1})
    return kept[index]


for mesh in root["meshes"]:
    mesh.pop("extras", None)
    for piece in mesh["primitives"]:
        piece["attributes"] = {k: keep(v) for k, v in piece["attributes"].items() if k in ("POSITION", "NORMAL", "JOINTS_0", "WEIGHTS_0")}
        if "indices" in piece:
            piece["indices"] = keep(piece["indices"])
        piece.pop("extensions", None)
for skin in root.get("skins", []):
    if "inverseBindMatrices" in skin:
        skin["inverseBindMatrices"] = keep(skin["inverseBindMatrices"])
for animation in root.get("animations", []):
    for sampler in animation["samplers"]:
        sampler["input"], sampler["output"] = keep(sampler["input"]), keep(sampler["output"])
materials = []
for m in root["materials"]:
    plain = {k: v for k, v in m.get("pbrMetallicRoughness", {}).items() if k.endswith("Factor")}
    materials.append({"name": m["name"], "pbrMetallicRoughness": plain})
small = {k: root[k] for k in ("asset", "scene", "scenes", "nodes", "meshes", "skins", "animations") if k in root}
small |= {"materials": materials, "accessors": accessors, "bufferViews": views, "buffers": [{"byteLength": len(out)}]}
text = json.dumps(small, separators=(",", ":")).encode()
text += b" " * (-len(text) % 4)
out.extend(b"\0" * (-len(out) % 4))
with open(sys.argv[2], "wb") as f:
    f.write(struct.pack("<4sIIII", b"glTF", 2, 28 + len(text) + len(out), len(text), 0x4E4F534A) + text + struct.pack("<II", len(out), 0x004E4942) + out)
