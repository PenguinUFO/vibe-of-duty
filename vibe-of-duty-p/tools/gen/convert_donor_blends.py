"""Converts the packs' 5.x .blend parts into FBX the 4.3 tool can read (Docs/MODELS.md).

Run (Blender 5.2 - the .blends are 5.x):
  "C:\\Program Files\\Blender Foundation\\Blender 5.2\\blender.exe" --background ^
      --python vibe-of-duty-p/tools/gen/convert_donor_blends.py

Each source .blend: bakes modifiers and transforms into the meshes, drops the armature, writes the FBX
beside the source (the paths split_weapon_models.py's DONOR_BLEND reads). A part changes - rerun it.
"""
import bpy
import os
import numpy as np
from mathutils import Matrix

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
JOBS = [  # (the pack's source .blend, the FBX beside it)
    ("ak/low-poly-an-94/source/an-94-cobra.blend", "an-94-cobra.fbx"),
    ("ak/low-poly-ak-74/source/ak-74-mag.blend", "ak-74-mag.fbx"),
    ("ak/low-poly-spetsnaz-akmnsb/source/AKMNSB_PBS.blend", "AKMNSB_PBS.fbx"),
]

for src_rel, name in JOBS:
    src = os.path.join(ROOT, "models_incoming", src_rel)
    dst = os.path.join(os.path.dirname(src), name)
    bpy.ops.wm.open_mainfile(filepath=src)
    meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
    bpy.ops.object.select_all(action='DESELECT')
    for ob in meshes:
        ob.select_set(True)
        ob.hide_set(False)
    bpy.context.view_layer.objects.active = meshes[0]
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    for ob in meshes:
        bpy.context.view_layer.objects.active = ob
        for mod in list(ob.modifiers):
            bpy.ops.object.modifier_apply(modifier=mod.name)
    bpy.context.view_layer.update()
    for ob in meshes:
        ob.data.transform(ob.matrix_world)
        ob.matrix_world = Matrix.Identity(4)
    for o in list(bpy.context.scene.objects):
        if o.type != "MESH":
            bpy.data.objects.remove(o, do_unlink=True)
    for ob in meshes:
        ob.select_set(True)
    bpy.context.view_layer.objects.active = meshes[0]
    pts = np.array([tuple(v.co) for ob in meshes for v in ob.data.vertices])
    print("BAKE %s: %d verts  x %+.4f..%+.4f  y %+.4f..%+.4f  z %+.4f..%+.4f" % (
        name, len(pts), pts[:, 0].min(), pts[:, 0].max(),
        pts[:, 1].min(), pts[:, 1].max(), pts[:, 2].min(), pts[:, 2].max()))
    bpy.ops.export_scene.fbx(filepath=dst, use_selection=True, apply_unit_scale=True,
                             apply_scale_options='FBX_SCALE_NONE', add_leaf_bones=False,
                             bake_anim=False, use_mesh_modifiers=True, mesh_smooth_type='FACE')
print("DONE")
