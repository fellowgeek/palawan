import Foundation
import simd

private struct RockPillar {
    let centre, size, tilt, roofSlope: V2
    let height, twist, taper: Float
    let rotation: V2

    func distance(_ p: V3, warped: V2, crestRelief: Float) -> Float {
        let t = sat((p.y + 1.4) / height), delta = warped - centre - tilt * t
        let local = V2(delta.x * rotation.x + delta.y * rotation.y, -delta.x * rotation.y + delta.y * rotation.x)
        let q = local / size
        // Intersect oblique joint planes. Their flat facets survive erosion on exposed faces.
        let polygon = max(max(abs(q.x), abs(q.y)), max(abs(q.x * 0.77 + q.y * 0.63), abs(q.x * 0.68 - q.y * 0.78)))
        let rim = 1.04 - 0.12 * t - taper * smooth(0.50, 1.10, t)
        let side = (rim - polygon) * min(size.x, size.y)
        let ridge = height * (0.13 * abs(q.x + twist * q.y) + 0.20 * abs(q.y))
        return min(side, height + simd_dot(local, roofSlope) - ridge + crestRelief - p.y)
    }
}

extension Coastline {
    func makeMassif(_ island: Island, rng: inout SeedStream, mesh: inout CoastMesh) {
        let field = Field(seed: UInt32(truncatingIfNeeded: rng.next()))
        let axes = island.radii, height = island.height
        var pillars: [RockPillar] = []
        let strike = rng.range(-0.60, 0.60), lean = V2(rng.range(-0.14, 0.20), rng.range(-0.11, 0.13))
        let roof = V2(rng.range(-0.90, 0.65), rng.range(-0.85, 0.48))
        let crest = V2(rng.range(-0.37, 0.38), rng.range(-0.23, 0.26))
        func pillar(_ c: V2, _ size: V2, _ h: Float, edge: Bool) {
            let a = strike + rng.range(-0.26, 0.26)
            pillars.append(RockPillar(centre: c, size: size,
                                      tilt: (lean + V2(rng.range(-0.07, 0.07), rng.range(-0.045, 0.045))) * h,
                                      roofSlope: roof + V2(rng.range(-0.72, 0.72), rng.range(-0.67, 0.67)),
                                      height: h, twist: rng.range(-0.31, 0.37),
                                      taper: edge ? rng.range(0.11, 0.32) : rng.range(0.04, 0.21),
                                      rotation: V2(cos(a), sin(a))))
        }
        // A tilted ridge of bedrock gives the stacks a shared strike. Two broad summit slabs
        // and offset buttresses expose uninterrupted faces between the vertical joint systems.
        pillar(V2.zero, axes * V2(0.83, 0.73), height * 0.38, edge: false)
        pillar(crest * axes, axes * V2(rng.range(0.42, 0.58), rng.range(0.41, 0.56)), height, edge: false)
        let side: Float = crest.x < 0 ? 1 : -1
        pillar((crest + V2(0.49 * side, 0.18)) * axes, axes * V2(0.40, 0.43), height * rng.range(0.70, 0.91), edge: false)
        let count = rng.count(7, 11)
        for i in 0..<count {
            let angle = (Float(i) + rng.range(-0.30, 0.30)) * 2 * .pi / Float(count)
            let ring = V2(cos(angle), sin(angle)) * rng.range(0.53, 0.91)
            let size = axes * V2(rng.range(0.24, 0.46), rng.range(0.19, 0.42))
            let ridge = 0.95 - 0.58 * min(1.2, simd_length(ring - crest))
            pillar(ring * axes, size, height * (ridge + rng.range(-0.20, 0.11)), edge: true)
        }
        let jointDip = V2(rng.range(-0.19, 0.17), rng.range(-0.14, 0.16))
        let phase = V2(rng.range(0, 17), rng.range(0, 19))
        func density(_ p: V3) -> Float {
            let xz = V2(p.x, p.z), slant = xz + jointDip * p.y
            let macro = field.noise(slant * 0.24 + p.y * 0.026)
            let other = field.noise(slant * 0.33 - p.y * 0.079 + 14)
            let warped = xz + V2(macro - 0.5, other - 0.5) * 0.92
            let q = slant + V2(other, macro) * 0.68
            let strikeQ = rotate(q, -strike)
            let tooth = strikeQ.x * 0.72 + strikeQ.y * 0.21 + 0.50*other
            let phaseX = tooth - floor(tooth)
            let ridge = min(phaseX/0.26, (1-phaseX)/0.74)
            let crestRelief = (ridge - 0.42) * (1.35 + 1.45*macro)
            var solid: Float = -1000
            for pillar in pillars {
                let d = pillar.distance(p, warped: warped, crestRelief: crestRelief)
                let blend = max(0, 0.25 - abs(d - solid))
                solid = max(solid, d) + blend * blend
            }
            if solid < -2.4 { return solid }
            // Wedge-shaped cuts leave sloping, light-catching faces on both sides of a joint.
            // The secondary set crosses the main strike and breaks the ribs into tilted blades.
            let major = strikeQ.x * 0.49 + 0.14 * strikeQ.y + 0.64 * field.noise(q * 0.27 + phase)
            let cross = strikeQ.y * 0.66 - 0.12 * p.y + 0.55 * field.noise(q * 0.39 - phase)
            let joint = max(0, 1 - abs(major - major.rounded()) / 0.39)
            let flute = max(0, 1 - abs(cross - cross.rounded()) / 0.29)
            let karren = abs(field.noise(q * 1.7 + 0.029 * p.y) - 0.5)
            let summit = smooth(height * 0.43, height * 0.90, p.y)
            let cut = joint * (0.59 + 1.32 * macro + 0.91 * summit)
                    + flute * (0.24 + 0.59 * other + 0.37 * summit)
                    + (1 - smooth(0.009, 0.093, karren)) * 0.13
            let chips = field.noise(V2(p.x + p.y * 0.42, p.z - p.y * 0.31) * 1.31)
            let bed = p.y * 0.32 + simd_dot(xz, V2(0.13, -0.09)) + other * 0.26
            let ledge = 0.15 * (1 - smooth(0.014, 0.11, abs(bed - bed.rounded())))
            let tidalNotch = (0.79 + macro * 0.96) * exp(-pow((p.y - 0.23) / 0.66, 2))
            return min(p.y + 2.45, solid - cut - ledge - tidalNotch + (chips - 0.45) * 0.16)
        }

        // Surface nets weld neighbouring pillars and leave continuous rock around real recesses.
        let step: Float = island.distant ? 0.64 : 0.25
        let half = axes * 1.68 + 2.8
        let origin = V3(-half.x, -3.05, -half.y)
        let nx = Int(ceil(2 * half.x / step)) + 1, nz = Int(ceil(2 * half.y / step)) + 1
        let ny = Int(ceil((height * 1.48 + 7) / step)) + 1
        let strideY = nx, strideZ = nx * ny
        let offsets = [0, 1, strideY, strideY + 1, strideZ, strideZ + 1, strideZ + strideY, strideZ + strideY + 1]
        let corners = [V3(0,0,0), V3(1,0,0), V3(0,1,0), V3(1,1,0), V3(0,0,1), V3(1,0,1), V3(0,1,1), V3(1,1,1)]
        let edges = [(0,1), (2,3), (4,5), (6,7), (0,2), (1,3), (4,6), (5,7), (0,4), (1,5), (2,6), (3,7)]
        // A shell of empty voxels also bounds the six-neighbour connectivity search.
        var samples = [Float](repeating: -step, count: nx * ny * nz)
        for z in 1..<(nz - 1) {
            for y in 1..<(ny - 1) {
                for x in 1..<(nx - 1) {
                    samples[z * strideZ + y * strideY + x] = density(origin + V3(Float(x), Float(y), Float(z)) * step)
                }
            }
        }
        // Fractures can sever a small pocket of positive density. Retain the stone connected
        // to the foundation before extracting its surface or placing any vegetation on it.
        retainBedrock(&samples, width: nx, height: ny, depth: nz, foundation: 3)
        func occupied(_ grid: V3) -> Bool {
            let x = Int(grid.x.rounded()), y = Int(grid.y.rounded()), z = Int(grid.z.rounded())
            guard x > 0, x < nx - 1, y > 0, y < ny - 1, z > 0, z < nz - 1 else { return false }
            return samples[x + y * strideY + z * strideZ] > 0
        }
        let start = mesh.vertices.count, firstIndex = mesh.indices.count, tint = rng.range(0.18, 0.79)
        var cells = [Int32](repeating: -1, count: samples.count)
        for z in 0..<(nz - 1) {
            for y in 0..<(ny - 1) {
                for x in 0..<(nx - 1) {
                    let i = z * strideZ + y * strideY + x, inside = samples[i] > 0
                    guard offsets.dropFirst().contains(where: { (samples[i + $0] > 0) != inside }) else { continue }
                    var sum = V3.zero, crossings: Float = 0
                    for (a, b) in edges {
                        let va = samples[i + offsets[a]], vb = samples[i + offsets[b]]
                        if (va > 0) == (vb > 0) { continue }
                        sum += corners[a] + (corners[b] - corners[a]) * (va / (va - vb))
                        crossings += 1
                    }
                    let grid = V3(Float(x), Float(y), Float(z)) + sum / crossings
                    let local = origin + grid * step
                    var gradient = V3.zero
                    for c in 0..<8 { gradient += (corners[c] * 2 - 1) * samples[i + offsets[c]] }
                    let n = unit(-gradient), worldN = rotate(V2(n.x, n.z), island.angle)
                    let p = island.centre + rotate(V2(local.x, local.z), island.angle)
                    cells[i] = Int32(mesh.vertices.count)
                    let tangent = unit(simd_cross(n, abs(n.y) < 0.88 ? V3(0,1,0) : V3(1,0,0)))
                    let across = simd_cross(n, tangent)
                    var occluded: Float = 0
                    for lateral in [tangent, -tangent, across, -across] {
                        let direction = n * 0.54 + lateral * 0.84
                        if occupied(grid + direction * 2.7) || occupied(grid + direction * 6.9) { occluded += 0.15 }
                    }
                    mesh.vertex(V3(p.x, local.y, p.y), V3(worldN.x, n.y, worldN.y), .limestone,
                                shade: (1 - occluded) * (0.87 + 0.13 * field.noise(V2(local.x, local.z) * 0.77)), tint: tint)
                }
            }
        }
        func quad(_ i: Int, _ axis: Int, _ a: Int, _ b: Int, mesh: inout CoastMesh) {
            let inside = samples[i] > 0
            guard inside != (samples[i + axis] > 0) else { return }
            let v0 = Int(cells[i]), v1 = Int(cells[i - a]), v2 = Int(cells[i - a - b]), v3 = Int(cells[i - b])
            guard min(v0, v1, v2, v3) >= 0 else { return }
            if inside {
                mesh.triangle(v0, v1, v2); mesh.triangle(v0, v2, v3)
            } else {
                mesh.triangle(v0, v2, v1); mesh.triangle(v0, v3, v2)
            }
        }
        for z in 1..<(nz - 1) {
            for y in 1..<(ny - 1) {
                for x in 1..<(nx - 1) {
                    let i = z * strideZ + y * strideY + x
                    guard cells[i] >= 0 else { continue }
                    quad(i, 1, strideY, strideZ, mesh: &mesh)
                    quad(i, strideY, strideZ, 1, mesh: &mesh)
                    quad(i, strideZ, 1, strideY, mesh: &mesh)
                }
            }
        }
        let end = mesh.vertices.count
        guard end > start else { return }
        let windward = V2(cos(strike + 0.7), sin(strike + 0.7))
        if !island.distant {
            mesh.fractureSurface(fromVertex: start, fromIndex: firstIndex, field: field)
            // Projecting joint blocks share the wall's strike. Their split faces cast shadows
            // across neighbouring blocks, including in the reflected view of the stack.
            var blocks = SeedStream(state: island.seed ^ 0x1168a54f03)
            var occupiedBlocks: Set<SIMD3<Int32>> = []
            let blockCount = Int(axes.x * axes.y * 5.4)
            for _ in 0..<(blockCount * 4) {
                if occupiedBlocks.count == blockCount { break }
                let v = mesh.vertices[blocks.count(start, end-1)], p = v.position, n = v.normal
                guard p.y > 0.48, (-0.27...0.76).contains(n.y) else { continue }
                let band = field.noise(V2(p.x+0.16*p.y,p.z-0.21*p.y)*0.27)
                guard band > 0.35 else { continue }
                let cell = SIMD3(Int32(floor(p.x/0.72)), Int32(floor(p.y/1.18)), Int32(floor(p.z/0.72)))
                guard occupiedBlocks.insert(cell).inserted else { continue }
                let height = blocks.range(1.0,3.1) * (0.64 + 0.66*band) * (1 - 0.30*smooth(0.64,0.98,p.y/island.height))
                let width = height * blocks.range(0.20,0.43)
                let lean = simd_dot(V2(n.x,n.z), windward) * 0.18 + blocks.range(-0.10,0.10)
                mesh.jointBlock(at: v, height: height, width: width, lean: lean, chip: blocks.range(-1,1), tint: tint)
            }
        }
        let attempts = min(island.distant ? 2800 : 12500, Int(axes.x * axes.y * (island.distant ? 9 : 65)))
        for _ in 0..<attempts {
            let v = mesh.vertices[rng.count(start, end - 1)], p = v.position, n = v.normal
            guard p.y > 1.45, n.y > 0.20 else { continue }
            let moisture = field.fractal(V2(p.x + p.y * 0.18, p.z) * 0.145)
            let shelter = simd_dot(V2(n.x, n.z), windward) * 0.11
            guard moisture + n.y * 0.30 + shelter > 0.685 else { continue }
            let pocket = island.distant ? 0 : smooth(0.45, 0.70, moisture) * smooth(0.24, 0.80, n.y)
            let size = rng.range(0.28, 0.94) * (0.60 + 0.63 * n.y) * (1 + 0.59*pocket)
            let root = p - n * size * 0.24 - V3(0, size * 0.27, 0)
            if rng.value() < 0.56 {
                mesh.coastalTree(at: root, height: size * rng.range(1.35, 2.10), angle: rng.range(-.pi, .pi),
                                 spread: rng.range(0.85, 1.34) * (1 + 0.30*pocket), distant: island.distant)
            } else {
                mesh.tree(at: root, size: size, distant: island.distant, rng: &rng)
            }
        }
        if !island.distant {
            // Soil collects on upward-facing shelves and behind the summit teeth.
            var crowns = SeedStream(state: island.seed ^ 0x831c9ba2)
            var roots: [V3] = []
            let capacity = Int(axes.x*axes.y*0.44)
            for _ in 0..<1400 {
                if roots.count == capacity { break }
                let v = mesh.vertices[crowns.count(start, end-1)]
                let p = v.position, n = v.normal
                guard p.y > 1.8, n.y > 0.36 else { continue }
                let crest = smooth(0.54,0.84,p.y/height)
                let moisture = field.fractal(V2(p.x,p.z)*0.22 + p.y*0.033)
                guard moisture + 0.20*n.y + 0.22*crest > 0.70,
                      roots.allSatisfy({ simd_distance_squared($0,p) > 2.8 }) else { continue }
                roots.append(p)
                let size = crowns.range(1.45, 2.82)
                mesh.coastalTree(at: p - n*0.15 - V3(0,size*0.20,0), height: size,
                                 angle: crowns.range(-.pi,.pi), spread: crowns.range(1.16,1.48))
            }
            let camera = camera(at: 0, aspect: 1.78).eye
            let towardCamera = V2(camera.x, camera.z) - island.centre
            let front = atan2(towardCamera.y, towardCamera.x) - island.angle + rng.range(-0.77, 0.77)
            mesh.coastalLedge(island: island, angle: front, width: axes.x * rng.range(0.78, 1.27),
                              height: height * rng.range(0.13, 0.26), density: density)
        }
    }
}

extension CoastMesh {
    /// An asymmetric limestone fin with a buried back and two exposed fracture planes.
    fileprivate mutating func jointBlock(at wall: CoastVertex, height: Float, width: Float, lean: Float, chip: Float, tint: Float) {
        let outward = wall.normal
        let side = unit(simd_cross(V3(0,1,0), outward)), up = simd_cross(outward, side)
        func point(_ x: Float, _ y: Float, _ relief: Float) -> V3 {
            wall.position + side*(width*x + height*y*lean) + up*(height*y) + outward*(width*relief)
        }
        let a = point(-0.43,-0.48,-0.31), b = point(0.31,-0.39,-0.34)
        let c = point(0.53,0.16+0.12*chip,-0.18), d = point(0.23,0.44+0.12*chip,0.025)
        let e = point(-0.15,0.46-0.10*chip,0.045), f = point(-0.41,0.13,-0.22)
        let lower = point(-0.11,-0.20,0.36), upper = point(0.02,0.23,0.31), back = point(0,0,-0.54)
        func face(_ a: V3, _ b: V3, _ c: V3, _ mesh: inout CoastMesh) {
            let first = mesh.vertices.count, n = unit(simd_cross(b-a,c-a))
            for p in [a,b,c] { mesh.vertex(p,n,.limestone,shade: wall.normalShade.w,tint: tint) }
            mesh.triangle(first, first+1, first+2)
        }
        face(a,b,lower,&self)
        face(b,c,lower,&self)
        face(c,upper,lower,&self)
        face(c,d,upper,&self)
        face(d,e,upper,&self)
        face(e,f,upper,&self)
        face(f,lower,upper,&self)
        face(f,a,lower,&self)
        for (i, j) in [(a,b),(b,c),(c,d),(d,e),(e,f),(f,a)] { face(j,i,back,&self) }
    }

    /// Subdivide the exposed isosurface without allocating a finer volume over empty sky or solid rock.
    fileprivate mutating func fractureSurface(fromVertex first: Int, fromIndex offset: Int, field: Field) {
        let faces = Array(indices[offset...])
        indices.removeSubrange(offset...)
        var midpoints: [UInt64: UInt32] = [:]
        midpoints.reserveCapacity(faces.count / 2)
        func midpoint(_ a: UInt32, _ b: UInt32, mesh: inout CoastMesh) -> UInt32 {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let existing = midpoints[key] { return existing }
            let va = mesh.vertices[Int(a)], vb = mesh.vertices[Int(b)]
            let next = UInt32(mesh.vertices.count)
            mesh.vertices.append(CoastVertex((va.position + vb.position) * 0.5, unit(va.normal + vb.normal),
                                              va.positionMaterial.w, (va.normalShade.w + vb.normalShade.w) * 0.5))
            midpoints[key] = next
            return next
        }
        for i in stride(from: 0, to: faces.count, by: 3) {
            let a = faces[i], b = faces[i + 1], c = faces[i + 2]
            let ab = midpoint(a, b, mesh: &self), bc = midpoint(b, c, mesh: &self), ca = midpoint(c, a, mesh: &self)
            indices.append(contentsOf: [a,ab,ca, ab,b,bc, ca,bc,c, ab,bc,ca])
        }
        for i in first..<vertices.count {
            let v = vertices[i], p = v.position, n = v.normal
            let tint = (v.positionMaterial.w - Float(Surface.limestone.rawValue)) / 0.75
            let squared = n * n, fourth = squared * squared, weights = fourth / max(0.001, fourth.sum())
            // Preserve the wall normal for triplanar weights. The raster and ray shaders recover
            // the displaced facet from the triangle and resolve the finer slopes from the height tile.
            let h = CliffRelief.displacement(p, weights: weights, tint: tint) + 0.35 * field.limestoneDisplacement(p)
            vertices[i] = CoastVertex(p + n * h, n, v.positionMaterial.w,
                                      v.normalShade.w * (0.90 + 0.10 * smooth(-0.20, 0.06, h)))
        }
    }
}

/// The grid has an empty outer shell. Keep the solid core connected to the foundation, plus its thin surface skin.
func retainBedrock(_ samples: inout [Float], width: Int, height: Int, depth: Int, foundation: Int) {
    let plane = width * height
    var attached = [Bool](repeating: false, count: samples.count)
    var frontier: [Int] = []
    for z in 1..<(depth - 1) {
        for x in 1..<(width - 1) {
            let i = z * plane + foundation * width + x
            if samples[i] > 0.075 {
                attached[i] = true
                frontier.append(i)
            }
        }
    }
    let neighbours = [-1, 1, -width, width, -plane, plane]
    var cursor = 0
    while cursor < frontier.count {
        let i = frontier[cursor]
        cursor += 1
        for offset in neighbours {
            let n = i + offset
            if !attached[n] && samples[n] > 0.075 {
                attached[n] = true
                frontier.append(n)
            }
        }
    }
    for i in 0..<samples.count where samples[i] > 0 && !attached[i] {
        if !neighbours.contains(where: { attached[i + $0] }) { samples[i] = -max(0.075, samples[i]) }
    }
}
