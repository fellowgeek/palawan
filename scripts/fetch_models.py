"""Fetch the pinned geometry and color channels used by the offline Blender bake."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import md5
from pathlib import Path
import sys
from urllib.request import Request, urlopen

BASE = "https://dl.polyhaven.org/file/ph-assets/Models"
FILES = [
    ("gltf", "island_tree_01", "island_tree_01_2k.gltf", "5facbb0c10b6bce8956bba1c179bfdad"),
    ("gltf", "island_tree_01", "island_tree_01.bin", "8271f2d12c2727bd647ce0c242acdcec"),
    ("jpg", "island_tree_01", "island_tree_01_diff_2k.jpg", "06808aa5ccbfbc2a7e2f99a23f412c17"),
    ("jpg", "island_tree_01", "island_tree_01_leaves_diff_2k.jpg", "9898a7bf79fe6214f7ca8c3b139c4116"),
    ("jpg", "island_tree_01", "island_tree_01_leaves_alpha_2k.jpg", "38e12b7531d4c13ec9d3cf70342ccb6c"),
    ("jpg", "island_tree_01", "island_tree_01_branches_diff_2k.jpg", "3210126439a8423b3caba28de0f3c25f"),
    ("gltf", "island_tree_02", "island_tree_02_2k.gltf", "8f26ebaa1648086a1958ce67a8154e64"),
    ("jpg", "island_tree_02", "island_tree_02_diff_2k.jpg", "1593cf55910abff0a418b2799870471a"),
    ("jpg", "island_tree_02", "island_tree_02_leaves_diff_2k.jpg", "9898a7bf79fe6214f7ca8c3b139c4116"),
    ("jpg", "island_tree_02", "island_tree_02_branches_diff_2k.jpg", "3210126439a8423b3caba28de0f3c25f"),
    ("gltf", "island_tree_02", "island_tree_02.bin", "7fa9d6ee752b670cabb65053a5c6395b"),
    ("jpg", "island_tree_02", "island_tree_02_leaves_alpha_2k.jpg", "38e12b7531d4c13ec9d3cf70342ccb6c"),
    ("gltf", "island_tree_03", "island_tree_03_2k.gltf", "9b20befb448eee719f97bd29e2c8fae3"),
    ("jpg", "island_tree_03", "island_tree_03_diff_2k.jpg", "91582e78a04764cdd32082dff1a700f2"),
    ("jpg", "island_tree_03", "island_tree_03_leaves_diff_2k.jpg", "9898a7bf79fe6214f7ca8c3b139c4116"),
    ("jpg", "island_tree_03", "island_tree_03_branches_diff_2k.jpg", "3210126439a8423b3caba28de0f3c25f"),
    ("gltf", "island_tree_03", "island_tree_03.bin", "fc2c29ce9665baa6964ea137d1f25ec7"),
    ("jpg", "island_tree_03", "island_tree_03_leaves_alpha_2k.jpg", "38e12b7531d4c13ec9d3cf70342ccb6c"),
    ("gltf", "coastal_cliff_02", "coastal_cliff_02_2k.gltf", "eafa7dd7437be09a065850624871b942"),
    ("gltf", "coastal_cliff_02", "coastal_cliff_02.bin", "e6324e54479fd0f9aefe707dfa9e728b"),
    ("jpg", "coastal_cliff_02", "coastal_cliff_02_diff_2k.jpg", "42b243a7d28f370b4a6ac050ea16d615"),
    ("jpg", "coastal_cliff_02", "coastal_cliff_02_nor_gl_2k.jpg", "fff741bb05b8107d829a10af63096730"),
]


def fetch(root, spec):
    kind, model, name, checksum = spec
    path = root / name
    if path.exists() and md5(path.read_bytes()).hexdigest() == checksum:
        return
    request = Request(f"{BASE}/{kind}/2k/{model}/{name}", headers={"User-Agent": "Palawan scenery importer/1"})
    with urlopen(request, timeout=150) as response:
        data = response.read()
    if md5(data).hexdigest() != checksum:
        raise ValueError(f"Published source checksum differs for {name}")
    path.write_bytes(data)


if __name__ == "__main__":
    root = Path(sys.argv[1])
    root.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=4) as workers:
        list(workers.map(lambda spec: fetch(root, spec), FILES))
