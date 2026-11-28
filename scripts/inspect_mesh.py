"""Import a Palawan OBJ into an empty, background Blender session and save a native copy."""

from pathlib import Path
import sys

import bpy

if not bpy.app.background:
    raise SystemExit("Run this script with Blender's --background option.")

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
if len(args) != 2:
    raise SystemExit("Expected an input OBJ and an output .blend path after --")

source, destination = (Path(p).resolve() for p in args)
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.wm.obj_import(filepath=str(source), forward_axis="NEGATIVE_Z", up_axis="Y",
                      use_split_objects=False, use_split_groups=False)
meshes = [obj.data for obj in bpy.context.scene.objects if obj.type == "MESH"]
faces = sum(len(mesh.polygons) for mesh in meshes)
if faces == 0:
    raise SystemExit("The coast export contained no faces.")

bpy.context.scene.unit_settings.system = "METRIC"
bpy.ops.wm.save_as_mainfile(filepath=str(destination))
print(f"Imported {faces:,} coastal faces into {destination.name}")
