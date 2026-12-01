# Coastal assets

Swift generates the islands, sandbanks, reefs, palms, camera paths and sun direction from the seed. Three scanned coastal trees, one scanned ledge and a library of measured surfaces supply detail at wallpaper resolution. The release contains every runtime asset. Asset credits also ship inside the app.

## Source photographs and scans

The Poly Haven file lists and upstream checksums are pinned in `scripts/import_scans.py` and `scripts/fetch_models.py`. CC0 allows copying, modification and redistribution, including in paid products. Attribution is optional. [Poly Haven asset license](https://polyhaven.com/license)

| Source and author | Bundled files | Use | Source license |
| --- | --- | --- | --- |
| [Aerial Rocks 02](https://polyhaven.com/a/aerial_rocks_02), Rob Tuytel | CliffColor.jpg, CliffNormal.jpg, CliffARM.jpg, CliffHeight.r8 | A 50 m cliff survey projected over a 16 m patch in the generated landscape. The 256² height field deforms subdivided limestone. The shader resolves photographed color, OpenGL normals, ambient occlusion and roughness. | [CC0 1.0 Universal][cc0] |
| [Marble Cliff 01](https://polyhaven.com/a/marble_cliff_01), Amal Kumar | JointColor.jpg, JointDetail.png, JointHeight.r8 | This 4.3 m carbonate face supplies intersecting joints between the cliff and grain scales. The normal X and Y components occupy red and green, with measured height in blue. A filtered 64² copy displaces the island mesh. | [CC0 1.0 Universal][cc0] |
| [Rock 3](https://polyhaven.com/a/rock_3), Rob Tuytel | ShoreColor.jpg, ShoreNormal.jpg | A 1.5 m seaside rock patch supplies pits and grain at its measured scale. | [CC0 1.0 Universal][cc0] |
| [Coast Sand 03](https://polyhaven.com/a/coast_sand_03), Rob Tuytel | SandColor.jpg, SandNormal.jpg | A 3 m patch of grains, coral fragments and gravel, mixed with light carbonate sand and dampened at the waterline. | [CC0 1.0 Universal][cc0] |
| [Kloofendal 48d Partly Cloudy, Pure Sky](https://polyhaven.com/a/kloofendal_48d_partly_cloudy_puresky), Greg Zaal and Jarod Guest | Daylight.sky | The 4096 × 1024 upper hemisphere of the 4K HDR panorama in linear RGB9E5. The brightest sample supplies the solar position. The renderer aligns it to the procedural sun while retaining a level horizon. | [CC0 1.0 Universal][cc0] |
| [Island Tree 01](https://polyhaven.com/a/island_tree_01), [Island Tree 02](https://polyhaven.com/a/island_tree_02) and [Island Tree 03](https://polyhaven.com/a/island_tree_03), Rob Tuytel and Rico Cilliers | IslandTree.png, IslandTreeNormals.png, TreeDepth.bin | Each surveyed crown occupies a separate band of the atlas. Blender bakes twelve depth slices, signed octahedral normals and sky visibility through the crown. A 5 × 5 depth grid per slice brings the nearer branches forward. | [CC0 1.0 Universal][cc0] |
| [Coastal Cliff 02](https://polyhaven.com/a/coastal_cliff_02), Rob Tuytel | Outcrop.mesh, OutcropColor.jpg, OutcropNormal.jpg | An 8,489-triangle section of weathered coastal rock. The generator bends and embeds each ledge into its own bedrock profile and varies its scale and orientation. | [CC0 1.0 Universal][cc0] |

[cc0]: https://creativecommons.org/publicdomain/zero/1.0/

The scans are geological and botanical analogues from Poly Haven. The app renders its own frames. Development references under `sample/` are excluded from the source release. Earlier development commits contain reference photographs with unverified redistribution rights.

Earlier commits contain offline still-rendering assets under `Sources/CoastRenderer/StillAssets/` from Marble Cliff 01, Kloofendal 48d Partly Cloudy, Pure Sky, and Island Tree 01–03. Their sources have the same [CC0 1.0 Universal][cc0] dedication as the corresponding runtime assets.

## Rebuild the assets

The files are checked into Git. To reproduce the imports, use Python 3, FFmpeg on the command path and Blender 5.2 for the mesh and tree bake. The temporary directory holds the full-resolution source meshes and original image channels.

```sh
python3 scripts/import_scans.py
python3 scripts/bake_flutes.py
model_cache="$(mktemp -d)"
python3 scripts/fetch_models.py "$model_cache"
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup --python-exit-code 1 --python scripts/bake_scenery.py -- "$model_cache"
./scripts/build-app.sh
```

Color maps use sRGB sampling. Roughness, ambient occlusion and normals use linear sampling. The depth-slice bake uses the source leaf opacity and extends edge colors under transparent pixels before mipmapping. The normal atlas stores the octahedral coordinates in RG and sky visibility in B. TreeDepth.bin starts with PTR1 followed by the height scale and 300 normalized depth samples per tree. The Blender bake retains per-corner texture coordinates through decimation.

## Generated material maps

Fallen leaves, fluted shell chips and small twigs are seeded meshes. Each one rests on a sampled shelf triangle and participates in land shading, shadows and reflections. [Beach geometry](Sources/CoastCore/BeachDrift.swift)

Three project-specific maps were generated with ImageGen. Broadleaf.png supplies the smaller leaf sprays, Reef.jpg supplies submerged coral rubble and KarstFlutes.png supplies the elevation of chipped limestone.

Earlier commits also contain ImageGen outputs `Limestone.jpg` and `Clouds.jpg`. The applicable OpenAI terms assign any rights OpenAI holds in output to the recipient to the extent permitted by law. U.S. copyright protection requires sufficient human authorship. [OpenAI Terms of Use](https://openai.com/policies/terms-of-use/) · [OpenAI Services Agreement](https://openai.com/policies/services-agreement/) · [U.S. Copyright Office](https://www.copyright.gov/newsnet/2025/1060.html)

### KarstFlutes.png

The 832 × 832 grayscale master includes a 64-pixel overlap. The bake blends the opposing edges, calculates normals across the wrap and packs normal XY and height into a 768 × 768 linear texture. A 64 × 64 area average displaces the mesh. Both sample a 7.2 m patch with up to 1.03 m of relief, aligned with the 4.3 m surveyed joints. [Height master](scripts/assets/KarstFlutes.png) · [Bake script](scripts/bake_flutes.py) · [Runtime detail](Sources/CoastRenderer/Materials/FluteDetail.png)

Square seamless grayscale displacement texture for a physically lit limestone cliff in Palawan. Orthographic surface elevation of a four-metre-wide vertical wall, entirely filled edge to edge with jagged compact tropical karst. Long narrow flutes angled slightly from vertical split into chipped, knife-edged ribs with angular triangular shoulders and intersecting oblique joints. Irregular spacing: some broad unbroken planes, some sharp slivers and fine cracks. White and light gray are raised projecting stone, middle grays are sloping planes, the deepest slots are charcoal. Continuous geometric height values, evenly distributed across the tile, with natural variation in the top and bottom halves. Texture data only, no cast shadows, no directional lighting, no moss, no foliage, no horizon, text, labels or border.

### Broadleaf.png

Create a high-detail color-and-alpha cutout texture for a photorealistic tropical forest canopy in a 3D game. One loose, spreading, fan-shaped Philippine coastal broadleaf branch, front view orthographic. A slender, subtly forked brown twig starts exactly at the bottom centre; an irregular spray of about 100 small distinct paired glossy oval leaves on fine branchlets fans out to upper left and upper right. Each individual leaf and the small transparent gaps between them are clearly readable. Rich natural olive, deep forest green and subdued lime new growth with dappled tonal variation, photographed in soft diffuse neutral daylight. Flat isolated asset, square framing, the whole fan within the frame, generous transparent spaces between fine leaf tips. Genuine transparent alpha background, no scenery, container, soil, shadows outside the leaves, labels, text or border.

### Reef.jpg

Square seamless, photorealistic physically based albedo material texture, perfectly orthographic view straight down on a four-metre patch of shallow Philippine limestone reef floor. Dense overlapping knobbly olive-brown and muted ochre coral heads, dark encrusting algae, grey coral rubble, a few pale bleached fragments and small natural sand gaps. Fine granular branching, brain-coral ridges and pitted microstructure. Neutral diffuse daylight as if the water and its color cast were removed. Earthy grey, olive, ochre, muted brown and bone colors. Truly full frame repeated texture, even scale edge to edge. No water surface, no blue tint, no caustics, no ripples, no fish, no horizon, no labels or frames. No starfish or prominent hero object.

## Apple TV icon

The layered Home Screen icon uses the archipelago at seed 8316 and time zero. The foreground follows the above-water silhouette of the first limestone island, including its leaves. A second render with that island removed supplies the scenery behind it during focus movement. The Top Shelf images use the full coast. The finished layers are in [the TV asset catalog](Packaging/TVAssets.xcassets).
