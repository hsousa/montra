"""Makes models/iphone-duo.glb from the .blend its author gives away (see models/iphone-duo.json for whose it is).

    blender -b --disable-autoexec duo.blend -P scripts/duo-model.py -- models/iphone-duo.glb

Keeps the first of its four phones, names what montra tells apart, and adds one animation: open at 0 s, closed at 2 s.
"""
import math, sys
import bpy
from mathutils import Matrix, Vector

out = sys.argv[sys.argv.index("--") + 1]
scene = bpy.context.scene
bpy.context.view_layer.update()
# The four phones follow each other, each starting with its hinge.
meshes = [o for o in scene.objects if o.type == "MESH"]
phone = meshes[:[o.name for o in meshes].index("middle-block.001")]


def called(thing, material):
    """What a surface is in the description, by the object it is on and its material in the .blend."""
    if thing in ("screen", "screen-foldable"):
        return ("Outer screen" if thing == "screen" else "Inner screen") if material == "screen" else "Bezel"
    if thing == "apple-logo":
        return "Logo"
    if thing in ("Plane.008", "Plane.009"):
        return "Button"
    if material in ("black", "less-black"):
        return "Bezel"
    if material == "screen":
        return "Camera"
    if thing.startswith("Circle"):
        return "Camera ring"
    if material == "apple-material":
        return "Back" if thing == "back" else "Camera plate"
    if thing == "middle-block":
        return "Hinge"
    return {"apple-material-sides": "Frame", "apple-material-sides-lighter": "Antenna"}[material]


for o in phone:
    for m in [m for m in o.modifiers if m.type == "ARMATURE"]:
        o.modifiers.remove(m)  # Flat without it.
bpy.context.view_layer.update()
depsgraph = bpy.context.evaluated_depsgraph_get()
groups = {"Camera side": [], "Screen side": [], "Hinge": [], "Inner display": []}
materials = {}
for o in phone:
    name = o.name
    if o.material_slots and o.material_slots[0].material.name == "glass":
        continue  # Only reflects.
    mesh = bpy.data.meshes.new_from_object(o.evaluated_get(depsgraph), depsgraph=depsgraph)
    mesh.transform(o.matrix_world)
    for i, slot in enumerate(o.material_slots):
        new = called(name, slot.material.name)
        if new not in materials:
            materials[new] = bpy.data.materials.new(new)
        mesh.materials[i] = materials[new]
    if name == "Plane.006":
        # The raised plate's top is black glass, with a round flash.
        for new in ("Camera glass", "Flash"):
            materials[new] = bpy.data.materials.new(new)
            mesh.materials.append(materials[new])
        kinds = [m.name for m in mesh.materials]
        top = min(v.co.y for v in mesh.vertices)
        for face in mesh.polygons:
            kind = kinds[face.material_index]
            if kind == "Camera plate" and face.normal.y < -0.99 and face.center.y < top + 0.002:
                face.material_index = kinds.index("Camera glass")
            elif kind == "Camera":
                face.material_index = kinds.index("Flash")
    middle = sum(v.co.x for v in mesh.vertices) / len(mesh.vertices)
    group = "Inner display" if name == "screen-foldable" else "Hinge" if name == "middle-block" else "Camera side" if middle < 0 else "Screen side"
    groups[group].append(mesh)
# The .blend has no front camera on the outer screen, and a capture leaves its place empty: a black disc just in front.
screen = next(m for m in groups["Screen side"] if "Outer screen" in m.materials)
glass = [screen.vertices[v].co for f in screen.polygons if screen.materials[f.material_index].name == "Outer screen" for v in f.vertices]
right, top, wide = max(c.x for c in glass), max(c.z for c in glass), max(c.x for c in glass) - min(c.x for c in glass)
at, radius, steps = 0.1035 * wide, 0.039 * wide, 96
ring = [(right - at + radius * math.cos(2 * math.pi * i / steps), min(c.y for c in glass) - 0.0004, top - at + radius * math.sin(2 * math.pi * i / steps)) for i in range(steps)]
disc = bpy.data.meshes.new("Front camera")
disc.from_pydata(ring, [], [range(steps)])
disc.materials.append(materials["Bezel"])
groups["Screen side"].append(disc)
for o in list(scene.objects):
    bpy.data.objects.remove(o, do_unlink=True)

every = [v.co for g in groups.values() for m in g for v in m.vertices]
# The halves meet at the inner face.
inside = max(v.co.y for m in groups["Screen side"] for v in m.vertices)
hinge = Vector((0, inside + 0.0005, sum((min(c.z for c in every), max(c.z for c in every))) / 2))
scene.render.fps = 10
turns = {"Camera side": -180, "Hinge": -90, "Screen side": 0, "Inner display": 0}
for name, parts in groups.items():
    top = bpy.data.objects.new(name, None)
    scene.collection.objects.link(top)
    top.location = hinge
    top.rotation_mode = "QUATERNION"
    for i, mesh in enumerate(parts):
        mesh.transform(Matrix.Translation(-hinge))
        o = bpy.data.objects.new(f"{name} {i + 1}", mesh)
        scene.collection.objects.link(o)
        o.parent = top
    for frame, share in ((0, 0), (20, 1)):
        top.rotation_quaternion = Matrix.Rotation(math.radians(turns[name] * share), 4, "Z").to_quaternion()
        # Shut inside the phone, where nothing shows it. Its halves can't turn: it is one piece.
        top.scale = Vector((1, 1, 1)) * ((1 - share) if name == "Inner display" else 1)
        top.keyframe_insert("rotation_quaternion", frame=frame)
        top.keyframe_insert("scale", frame=frame)
scene.frame_start, scene.frame_end = 0, 20
scene.frame_set(0)
bpy.ops.export_scene.gltf(filepath=out, export_format="GLB", export_apply=False, export_texcoords=False, export_attributes=False,
                          export_animations=True, export_animation_mode="SCENE", export_anim_scene_split_object=False, export_force_sampling=True, export_optimize_animation_size=True,
                          export_image_format="NONE", export_yup=True)
