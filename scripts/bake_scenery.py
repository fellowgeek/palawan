"""Blender background bake of the pinned Poly Haven glTF models."""
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys

import bpy
import numpy as np
from mathutils.bvhtree import BVHTree

ROOT = Path(__file__).resolve().parents[1]
MATERIALS = ROOT / "Sources/CoastRenderer/Materials"
GEOMETRY = ROOT / "Sources/CoastCore/Resources"
SOURCE = Path(sys.argv[sys.argv.index("--") + 1])


def primitives(name):
    gltf = json.loads((SOURCE / (name + "_2k.gltf")).read_text())
    data = (SOURCE / gltf["buffers"][0]["uri"]).read_bytes()

    def accessor(index):
        a = gltf["accessors"][index]
        view = gltf["bufferViews"][a["bufferView"]]
        dtype = {5126: "<f4", 5125: "<u4", 5123: "<u2"}[a["componentType"]]
        components = {"VEC3": 3, "VEC2": 2, "SCALAR": 1}[a["type"]]
        return np.ndarray((a["count"], components), dtype, data, view.get("byteOffset", 0) + a.get("byteOffset", 0),
                          strides=(view.get("byteStride", np.dtype(dtype).itemsize * components), np.dtype(dtype).itemsize))

    for part in gltf["meshes"][0]["primitives"]:
        attributes = part["attributes"]
        yield (accessor(attributes["POSITION"]), accessor(attributes["NORMAL"]), accessor(attributes["TEXCOORD_0"]),
               accessor(part["indices"]).reshape(-1, 3), part["material"])


def load_image(name):
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(SOURCE / name), "-frames:v", "1",
                                   "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
    side = round((len(raw) / 3) ** 0.5)
    return np.frombuffer(raw, np.uint8).reshape(side, side, 3)


def save_image(name, array):
    h, w, c = array.shape
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-s", f"{w}x{h}", "-pix_fmt",
                    "rgba" if c == 4 else "rgb24", "-i", "-", "-frames:v", "1", str(MATERIALS / name)],
                   input=np.ascontiguousarray(array).tobytes(), check=True)


def bake_tree(name):
    parts = list(primitives(name))
    gltf = json.loads((SOURCE / (name + "_2k.gltf")).read_text())
    positions = np.concatenate([p[0] for p in parts])
    normals = np.concatenate([p[1] for p in parts])
    uv = np.concatenate([p[2] for p in parts])
    offset = 0
    faces = []
    for pos, _, _, indices, _ in parts:
        faces.append(indices.astype(np.int32) + offset)
        offset += len(pos)
    faces = np.concatenate(faces)
    materials = np.concatenate([np.full(len(p[3]), p[4], np.uint8) for p in parts])
    bvh = BVHTree.FromPolygons(positions.tolist(), faces.tolist(), all_triangles=True)
    maps = [material["pbrMetallicRoughness"]["baseColorTexture"] for material in gltf["materials"]]
    atlas = [load_image(Path(gltf["images"][gltf["textures"][m["index"]]["source"]]["uri"]).name) for m in maps]
    alpha = load_image(name + "_leaves_alpha_2k.jpg")[:, :, 0]
    side, layers, grid = 256, 4, 5
    height = positions[:, 1].max()
    extent = max(np.abs(positions[:, (0, 2)]).max() * 2.08, height / 0.94)
    lower = -0.15 / 5.5
    # Track the nearest occupied point in each slab to recover crown depth and sky visibility.
    depths = np.full((3 * side, layers * side), np.nan)
    occupancy = np.zeros((36, 36, 36), np.float32)
    relief = np.full((3, layers, grid, grid), 128, np.uint8)
    def voxel(point):
        coord = point / extent + np.array((0.5, -lower, 0.5))
        return np.clip((coord * 36).astype(np.int32), 0, 35).T

    color = np.zeros((3 * side, layers * side, 4), np.uint8)
    normal = np.zeros((3 * side, layers * side, 3), np.uint8)
    normal[:] = (128, 128, 255)
    row, col = np.indices((side, side))
    u = ((col.ravel() + 0.5) / side - 0.5) * extent
    top = extent * (1 + lower - (row.ravel() + 0.5) / side)
    for axis, direction in enumerate(((0, 0, -1), (-1, 0, 0), (0, -1, 0))):
        ray = np.array(direction, dtype=np.float32)
        for layer in range(layers):
            far = (lower * extent if axis == 2 else -extent / 2) + (layer + 1) * extent / layers
            depth = np.full(side * side, far)
            start = np.stack(((u, top, depth), (depth, top, -u), (u, depth, extent * (0.5 + lower) - top))[axis], axis=1)
            pending = np.arange(side * side)
            rgb = np.zeros((side * side, 4), np.uint8)
            nrm = np.zeros((side * side, 3), np.uint8)
            nrm[:] = (128, 128, 255)
            depth_hit = np.full(side * side, np.nan)
            remaining = np.full(len(start), extent / layers)
            for _ in range(9):
                hits, xyz, which = [], [], []
                for i in pending:
                    point, _, face, _ = bvh.ray_cast(start[i], direction, remaining[i])
                    if face is not None:
                        hits.append(face)
                        xyz.append(tuple(point))
                        which.append(i)
                if not hits:
                    break
                hits, xyz, which = np.array(hits), np.array(xyz), np.array(which)
                ix = faces[hits]
                a, b, c = (positions[ix[:, j]] for j in range(3))
                e1, e2, e3 = b - a, c - a, xyz - a
                def dot(x, y):
                    return np.einsum("ij,ij->i", x, y)
                d0, d1, d2 = dot(e1, e1), dot(e1, e2), dot(e2, e2)
                d3, d4 = dot(e1, e3), dot(e2, e3)
                det = np.maximum(d0 * d2 - d1 * d1, 1.e-22)
                wb, wc = (d2 * d3 - d1 * d4) / det, (d0 * d4 - d1 * d3) / det
                w = np.stack((1 - wb - wc, wb, wc), axis=1)
                tex = np.einsum("ijk,ij->ik", uv[ix], w)
                m = materials[hits]
                for k, material in enumerate(maps):
                    transform = material.get("extensions", {}).get("KHR_texture_transform", {})
                    if transform:
                        tex[m == k] = tex[m == k] * transform["scale"] + transform["offset"]
                pixels = (np.mod(tex, 1.) * atlas[0].shape[0]).astype(np.int32)
                cutout = (m == 1) & (alpha[pixels[:, 1], pixels[:, 0]] < 96)
                for k, image in enumerate(atlas):
                    selected = (m == k) & ~cutout
                    pix = pixels[selected]
                    rgb[which[selected], :3] = image[pix[:, 1], pix[:, 0]]
                    rgb[which[selected], 3] = 255
                smooth = np.einsum("ijk,ij->ik", normals[ix], w)
                smooth /= np.maximum(0.001, np.linalg.norm(smooth, axis=1, keepdims=True))
                # Encode a full signed normal into two channels, leaving blue for sky visibility.
                normal_oct = smooth / np.maximum(0.001, np.abs(smooth).sum(axis=1, keepdims=True))
                oct_uv = normal_oct[:, (0, 2)].copy()
                folded = normal_oct[:, 1] < 0
                oct_uv[folded] = (1 - np.abs(oct_uv[folded, ::-1])) * np.where(oct_uv[folded] < 0, -1, 1)
                nrm[which[~cutout], :2] = np.rint(np.clip((oct_uv[~cutout] + 1) * 127.5, 0, 255))
                solid = xyz[~cutout]
                depth_hit[which[~cutout]] = solid[:, (2, 0, 1)[axis]]
                np.add.at(occupancy, tuple(voxel(solid)), 1)
                pending = which[cutout]
                if not len(pending):
                    break
                remaining[pending] -= np.linalg.norm(start[pending] - xyz[cutout], axis=1) + 0.0005
                start[pending] = xyz[cutout] + ray * 0.0005
                pending = pending[remaining[pending] > 0]
            tile_depth = depth_hit.reshape(side, side)
            depths[axis*side:(axis+1)*side, layer*side:(layer+1)*side] = tile_depth
            for y in range(grid):
                for x in range(grid):
                    cy, cx = round(y * (side-1) / (grid-1)), round(x * (side-1) / (grid-1))
                    patch = tile_depth[max(0,cy-28):cy+29, max(0,cx-28):cx+29]
                    if np.isfinite(patch).any():
                        inside = 1 - (far - np.nanmedian(patch)) / (extent/layers)
                        relief[axis, layer, y, x] = round(np.clip(inside, 0.015, 0.985) * 255)
            tile = rgb.reshape(side, side, 4)
            # Extend edge colors beneath transparent texels before mip filtering.
            occupied = tile[:, :, 3] > 0
            tile_normals = nrm.reshape(side, side, 3)
            for _ in range(4):
                next_mask = occupied.copy()
                for delta in ((1,0), (-1,0), (0,1), (0,-1)):
                    fill = np.roll(occupied, delta, axis=(0,1)) & ~next_mask
                    tile[fill, :3] = np.roll(tile[:, :, :3], delta, axis=(0,1))[fill]
                    tile_normals[fill] = np.roll(tile_normals, delta, axis=(0,1))[fill]
                    next_mask |= fill
                occupied = next_mask
            color[axis*side:(axis+1)*side, layer*side:(layer+1)*side] = tile
            normal[axis*side:(axis+1)*side, layer*side:(layer+1)*side] = tile_normals
    # Integrate sky visibility through a coarse canopy volume along nine upward directions.
    density = np.minimum(1., occupancy / 48.)
    pad = np.pad(density, 24)
    sky = np.zeros_like(density)
    directions = [(0., 1., 0.)] + [(0.78*np.cos(a), 0.62, 0.78*np.sin(a)) for a in np.arange(8)*np.pi/4]
    for direction in directions:
        transmission = np.ones_like(density)
        for step in (1, 3, 5, 8, 12, 17, 23):
            x, y, z = 24 + np.rint(np.array(direction)*step).astype(int)
            transmission *= np.exp(-0.45 * pad[x:x+36, y:y+36, z:z+36])
        sky += transmission / len(directions)
    for axis in range(3):
        for layer in range(layers):
            tile = np.s_[axis*side:(axis+1)*side, layer*side:(layer+1)*side]
            depth = depths[tile].ravel()
            valid = np.isfinite(depth)
            points = np.stack(((u, top, depth), (depth, top, -u), (u, depth, extent * (0.5+lower) - top))[axis], axis=1)
            ao = np.ones(side*side, np.float32)
            ao[valid] = sky[tuple(voxel(points[valid]))]
            normal[tile][:,:,2] = np.rint(ao.reshape(side, side)*255)
    print(f"{name} baked with {np.count_nonzero(color[:,:,3])} occupied texels", flush=True)
    return color, normal, struct.pack("<f", float(0.94*extent/height)) + relief.tobytes()


def bake_outcrop():
    pos, normals, uv, faces, _ = next(primitives("coastal_cliff_02"))
    mesh = bpy.data.meshes.new("Coastal outcrop")
    mesh.from_pydata(pos.tolist(), [], faces.tolist())
    obj = bpy.data.objects.new("Coastal outcrop", mesh)
    bpy.context.collection.objects.link(obj)
    layer = mesh.uv_layers.new()
    layer.data.foreach_set("uv", uv[faces.ravel()].ravel())
    # UV seams are split in glTF. Weld positions before decimation, preserving per-loop UVs.
    import bmesh
    bm = bmesh.new()
    bm.from_mesh(mesh)
    bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=0.00001)
    bm.to_mesh(mesh)
    bm.free()
    modifier = obj.modifiers.new("Display mesh", "DECIMATE")
    modifier.ratio = 0.009
    result = obj.evaluated_get(bpy.context.evaluated_depsgraph_get()).to_mesh()
    result.calc_loop_triangles()
    uv_layer = result.uv_layers.active.data
    vertex_ids, vertices, indices = {}, [], []
    for tri in result.loop_triangles:
        for corner in tri.loops:
            index = result.loops[corner].vertex_index
            uv = tuple(uv_layer[corner].uv)
            key = (index, *uv)
            if key not in vertex_ids:
                v = result.vertices[index]
                vertex_ids[key] = len(vertices)
                vertices.append((*v.co, *v.normal, *uv))
            indices.append(vertex_ids[key])
    with (GEOMETRY / "Outcrop.mesh").open("wb") as out:
        out.write(struct.pack("<4sII", b"COAS", len(vertices), len(indices)))
        out.write(np.asarray(vertices, dtype="<f4").tobytes())
        out.write(np.asarray(indices, dtype="<u4").tobytes())
    print(f"Coastal outcrop baked with {len(indices)//3} triangles")
    shutil.copyfile(SOURCE / "coastal_cliff_02_diff_2k.jpg", MATERIALS / "OutcropColor.jpg")
    shutil.copyfile(SOURCE / "coastal_cliff_02_nor_gl_2k.jpg", MATERIALS / "OutcropNormal.jpg")


trees = [bake_tree(name) for name in ("island_tree_01", "island_tree_02", "island_tree_03")]
save_image("IslandTree.png", np.concatenate([tree[0] for tree in trees]))
save_image("IslandTreeNormals.png", np.concatenate([tree[1] for tree in trees]))
(GEOMETRY / "TreeDepth.bin").write_bytes(b"PTR1" + b"".join(tree[2] for tree in trees))
bake_outcrop()
