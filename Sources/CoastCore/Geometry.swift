import Foundation
import simd

public enum Surface: Int { case seabed, limestone, canopy, bark, palm, leafSpray, reefRock, forest, coastalTree, outcrop, palmTrunk, dryLeaf, shell }

// Two float4s also form the Metal vertex-pulling layout.
public struct CoastVertex: Equatable {
    public var positionMaterial: V4
    public var normalShade: V4
    public var position: V3 { V3(positionMaterial.x, positionMaterial.y, positionMaterial.z) }
    var normal: V3 { V3(normalShade.x, normalShade.y, normalShade.z) }
    init(_ p: V3, _ n: V3, _ material: Float, _ shade: Float = 1) {
        positionMaterial = V4(p, material)
        normalShade = V4(n, shade)
    }
}

public struct CoastMesh {
    public internal(set) var vertices: [CoastVertex] = []
    public internal(set) var indices: [UInt32] = []

    mutating func vertex(_ p: V3, _ n: V3, _ material: Surface, shade: Float = 1, tint: Float = 0) {
        vertices.append(CoastVertex(p, n, Float(material.rawValue) + tint * 0.75, shade))
    }

    mutating func triangle(_ a: Int, _ b: Int, _ c: Int) {
        indices.append(UInt32(a))
        indices.append(UInt32(b))
        indices.append(UInt32(c))
    }

    mutating func connectRings(start: Int, sides: Int, tiers: Int) {
        for j in 0..<tiers {
            for k in 0..<sides {
                let next = (k + 1) % sides, a = start + j * sides
                triangle(a + k, a + sides + k, a + next)
                triangle(a + next, a + sides + k, a + sides + next)
            }
        }
    }
}

extension Coastline {
    public func makeMesh() -> CoastMesh {
        var mesh = CoastMesh()
        mesh.vertices.reserveCapacity(320_000)
        mesh.indices.reserveCapacity(1_500_000)
        makeShelf(into: &mesh)
        scatterBeachDrift(on: &mesh)
        for island in islands { makeIsland(island, into: &mesh) }
        if view == .cove {
            var ledge = SeedStream(state: seed ^ 0x67ab7150d94c)
            let channel = islands[1].centre - islands[0].centre
            let shoal = islands[0].centre + channel * ledge.range(0.56, 0.64) + V2(0, 2.4)
            for i in 0..<4 {
                let p = i == 0 ? shoal : shoal + V2(ledge.range(-1.9, 1.9), ledge.range(-0.6, 0.6))
                let floor = bedHeight(p) - 0.18
                guard floor < -0.08, floor > -6 else { continue }
                let radius: Float = i == 0 ? 1.65 : ledge.range(0.37, 0.88)
                let crest: Float = i == 0 ? 1.08 : ledge.range(0.15, 0.48)
                makeBoulder(centre: p, base: floor, radii: V2(1.35, 0.80)*radius, height: crest-floor,
                            angle: ledge.range(-0.6, 0.6), rng: &ledge, mesh: &mesh)
            }
        }
        var reef = SeedStream(state: seed ^ 0x868ad742ae1)
        for _ in 0..<reef.count(6, 11) {
            let centre = V2(reef.range(-30, 30), reef.range(1, 34))
            for _ in 0..<reef.count(14, 30) {
                let p = centre + V2(reef.range(-4, 4), reef.range(-2.7, 2.7))
                let y = bedHeight(p), r = reef.range(0.26, 1.48)
                guard y < -0.46 && y > -6 else { continue }
                makeBoulder(centre: p, base: y - r * 0.25, radii: V2(r * 1.2, r), height: min(r, -y),
                          angle: reef.range(0, .pi), rng: &reef, mesh: &mesh)
            }
        }
        var plants = SeedStream(state: seed ^ 0x382947ddf43)
        var scrub = SeedStream(state: seed ^ 0x771cab9180c3)
        for bank in banks where bank.elevation > 0.7 {
            if bank.elevation > 1.2 {
                let inland = unit(V3(bank.centre.x, 0, -8))
                for _ in 0..<plants.count(7, 13) {
                    let cluster = bank.centre + V2(inland.x, inland.z) * plants.range(0.06, 0.47) * bank.radii
                    for _ in 0..<plants.count(2, 6) {
                        let position = cluster + V2(plants.range(-7, 7), plants.range(-9, 6))
                        let y = bedHeight(position)
                        guard y > 0.91, islands.allSatisfy({ $0.distant || simd_length((position - $0.centre) / $0.radii) > 1.02 }) else { continue }
                        mesh.coastalTree(at: V3(position.x, y - 0.05, position.y), height: plants.range(2.5, 6.1),
                                         angle: plants.range(-.pi, .pi), spread: plants.range(0.91, 1.20))
                    }
                }
            }
            if view == .cove && bank.elevation > 2 {
                let side: Float = bank.centre.x > 0 ? -1 : 1
                let grove = bank.centre + rotate(V2(side * bank.radii.x * 0.58, -bank.radii.y * 0.29), bank.angle)
                for _ in 0..<plants.count(15, 25) {
                    let p = grove + V2(plants.range(-3.6, 3.6), plants.range(-4.3, 4.3))
                    let y = bedHeight(p)
                    guard y > 0.84 else { continue }
                    mesh.coastalTree(at: V3(p.x, y - 0.10, p.y), height: plants.range(1.8, 4.7),
                                     angle: plants.range(-.pi, .pi), spread: plants.range(1.0, 1.26))
                }
                // Low scrub fills the dry pocket between the cliff and the open beach.
                advanceToCoveScrub(on: bank, side: side, rng: &scrub)
                for _ in 0..<3 {
                    let local = bank.radii * V2(side*scrub.range(0.58,0.72), scrub.range(-0.18,0.08))
                    let centre = bank.centre + rotate(local,bank.angle)
                    for _ in 0..<scrub.count(5,9) {
                        let p = centre + V2(scrub.range(-2.6,2.6),scrub.range(-2.2,2.2))
                        let y = bedHeight(p)
                        guard y > 1.02 else { continue }
                        let size = scrub.range(1.60,4.0)
                        mesh.coastalTree(at: V3(p.x,y-0.12,p.y), height: size,
                                         angle: scrub.range(-.pi,.pi), spread: scrub.range(1.08,1.32))
                    }
                }
            }
            // Coconuts grow in pockets of dry sand beyond the tidal limit.
            for _ in 0..<plants.count(4, 8) {
                let angle = plants.range(0, 2 * .pi)
                let local = V2(cos(angle) * bank.radii.x, sin(angle) * bank.radii.y) * plants.range(0.28, 0.72)
                let p = bank.centre + rotate(local, bank.angle)
                let y = bedHeight(p)
                let clearGround = islands.allSatisfy { island in
                    island.distant || simd_length(rotate(p - island.centre, -island.angle) / island.radii) > 1.27
                }
                if y > 0.45 && clearGround {
                    mesh.palm(at: V3(p.x, y - 0.12, p.y), height: plants.range(3.8, 6.6), rng: &plants)
                }
            }
        }
        return mesh
    }

    // In existing seeds, scrub follows the retired forked trees in the same random stream.
    func advanceToCoveScrub(on bank: Sandbank, side: Float, rng: inout SeedStream) {
        for _ in 0..<rng.count(4, 7) {
            let local = V2(side * bank.radii.x * rng.range(0.53, 0.66), bank.radii.y * rng.range(0.24, 0.71))
            guard bedHeight(bank.centre + rotate(local, bank.angle)) > 0.63 else { continue }
            _ = rng.substream(reserving: 2) // Height and orientation of a tree on dry sand.
            for _ in 0..<6 {
                _ = rng.substream(reserving: 8) // Three limb dimensions and five crown parameters.
                let shoots = rng.count(22, 30)
                _ = rng.substream(reserving: 6 * shoots)
            }
        }
    }

    private func makeShelf(into mesh: inout CoastMesh) {
        let sides = 170, rows = 166
        // Preserve metre-scale relief near the camera and extend the outer skirt to the horizon.
        func axis(_ i: Int, _ n: Int) -> Float {
            let t = Float(2 * i) / Float(n) - 1, a = abs(t)
            let distance = 61 * a + 52 * a * a * a + 910 * pow(a, 12)
            return t < 0 ? -distance : distance
        }
        for j in 0...rows {
            for i in 0...sides {
                let p = V2(axis(i, sides), axis(j, rows) - 8)
                let h = bedHeight(p)
                mesh.vertex(V3(p.x, h, p.y), V3(0, 1, 0), .seabed)
            }
        }
        let width = sides + 1
        for j in 0...rows {
            for i in 0...sides {
                let k = j * width + i
                let dx = mesh.vertices[j * width + min(i + 1, sides)].position - mesh.vertices[j * width + max(0, i - 1)].position
                let dz = mesh.vertices[min(rows, j + 1) * width + i].position - mesh.vertices[max(0, j - 1) * width + i].position
                mesh.vertices[k].normalShade = V4(unit(simd_cross(dz, dx)), 1)
                if i < sides && j < rows {
                    mesh.triangle(k, k + width, k + 1)
                    mesh.triangle(k + 1, k + width, k + width + 1)
                }
            }
        }
    }

    private func makeIsland(_ island: Island, into mesh: inout CoastMesh) {
        var rng = SeedStream(state: island.seed)
        let axes = island.radii
        if island.distant && island.centre.y < -72 {
            makeForestedRidge(island, rng: &rng, mesh: &mesh)
            return
        }
        var jungle = SeedStream(state: island.seed ^ 0xf4a720adbb)
        makeWoodland(island, rng: &jungle, mesh: &mesh)
        makeMassif(island, rng: &rng, mesh: &mesh)
        if island.distant { return }
        // Keep detached talus independent of the trees growing on its parent cliff.
        var talus = SeedStream(state: island.seed ^ 0x49e82137c0)
        for _ in 0..<talus.count(3, 6) {
            let a = talus.range(0, 2 * .pi)
            let cluster = V2(cos(a), sin(a)) * axes * talus.range(0.94, 1.54)
            let largest = talus.range(0.95, 2.45)
            for stone in 0..<talus.count(3, 6) {
                let offset = V2(talus.range(-2.6, 2.6), talus.range(-2.0, 2.0))
                let p = island.centre + rotate(cluster + offset, island.angle)
                let floor = bedHeight(p)
                let shoaling: Float = view == .cove ? smooth(-1.5, 0.25, floor) : 0
                let r = (stone == 0 ? largest : largest * talus.range(0.19, 0.67)) * (1 - 0.62*shoaling)
                let h = floor - r * (0.27 + 0.36*shoaling)
                makeBoulder(centre: p, base: h, radii: V2(r * talus.range(0.76, 1.72), r), height: r * talus.range(0.60, 1.23),
                            angle: a + talus.range(-0.32, 0.32), rng: &talus, mesh: &mesh)
            }
        }
    }

    private func makeForestedRidge(_ island: Island, rng: inout SeedStream, mesh: inout CoastMesh) {
        let field = Field(seed: UInt32(truncatingIfNeeded: rng.next()))
        let sides = 134, rings = 55, start = mesh.vertices.count
        func summit(_ q: V2) -> V3 {
            let p = island.centre + rotate(q * island.radii * 1.21, island.angle)
            let shoulder = pow(max(0, 1 - simd_length_squared(q)), 0.59)
            let warp = q + V2(field.noise(q * 4.2), field.noise(q * 3.1 + 11)) * 0.12
            let cut = abs(2 * field.noise(warp * V2(3.8, 1.9) + 6.2) - 1)
            let relief = 0.57 + 0.44 * field.fractal(warp * 2.68) + 0.10 * pow(1 - cut, 2)
            let h = -1.9 + shoulder * island.height * relief + shoulder * field.fractal(q * 14.6) * 2.9
            return V3(p.x, h, p.y)
        }
        for k in 0...rings {
            for j in 0..<sides {
                let a = 2 * .pi * Float(j) / Float(sides)
                let q = V2(cos(a), sin(a)) * (1.012 - 1.011 * Float(k) / Float(rings))
                let p = summit(q)
                let n = unit(simd_cross(summit(q + V2(0, 0.009)) - p, summit(q + V2(0.009, 0)) - p))
                mesh.vertex(p, n, .forest, shade: 0.85, tint: field.fractal(q * 3.7))
            }
        }
        mesh.connectRings(start: start, sides: sides, tiers: rings)
        // Sample uniformly over the projected hillside. Root short crowns in broad patches so
        // the outline breaks into treetops and the visible forest has its own contact shadows.
        let trees = min(1950, Int(island.radii.x * island.radii.y * 1.85))
        for _ in 0..<trees {
            let a = rng.range(0, 2 * .pi), radius = sqrt(rng.value())
            let q = V2(cos(a), sin(a)) * radius
            let p = summit(q)
            guard p.y > 0.9, field.fractal(q * 3.1) > 0.32 else { continue }
            let r = rng.range(0.64, 1.42)
            mesh.coastalTree(at: p - V3(0, r * 0.43, 0), height: r * 2.3,
                             angle: rng.range(-.pi, .pi), spread: rng.range(0.98, 1.23), distant: true)
        }
    }

    private func makeWoodland(_ island: Island, rng: inout SeedStream, mesh: inout CoastMesh) {
        let field = Field(seed: UInt32(truncatingIfNeeded: rng.next()))
        let axes = island.radii * V2(0.99, 0.93)
        let offset = rotate(V2(axes.x * rng.range(-0.18, 0.18), -axes.y * 0.18), island.angle)
        let height = island.height * (island.distant ? rng.range(0.65, 0.95) : rng.range(0.43, 0.68))
        func surface(_ q: V2) -> V3 {
            let xz = island.centre + offset + rotate(q * axes, island.angle)
            let hump = pow(max(0, 1 - simd_length_squared(q)), 0.70)
            let surface = -0.72 + hump * height * (0.78 + 0.38 * field.fractal(q * 2.9))
            let ledges = field.fractal((q + V2(1.4,0.7)) * 9.3) - 0.5
            return V3(xz.x, surface + ledges * (1.3 + 0.094*height), xz.y)
        }
        let start = mesh.vertices.count, sides = 73, rings = 27
        let tint = 0.18 + 0.61 * field.noise(V2(2.7, 1.3))
        for k in 0...rings {
            for j in 0..<sides {
                let a = Float(j) * 2 * .pi / Float(sides)
                let q = V2(cos(a), sin(a)) * (1 - 0.999 * Float(k) / Float(rings))
                let p = surface(q)
                let n = unit(simd_cross(surface(q + V2(0, 0.02)) - p, surface(q + V2(0.02, 0)) - p))
                mesh.vertex(p, n, .canopy, shade: 0.76, tint: tint)
            }
        }
        mesh.connectRings(start: start, sides: sides, tiers: rings)
        let count = min(island.distant ? 390 : 750, Int(axes.x * axes.y * (island.distant ? 1.05 : 4.5)))
        for _ in 0..<count {
            let a = rng.range(0, 2 * .pi), radius = sqrt(rng.value()) * 0.99
            let q = V2(cos(a), sin(a)) * radius
            let p = surface(q)
            guard p.y > 1.15 else { continue }
            let size = island.distant ? rng.range(0.59, 1.56) : rng.range(0.35, 0.96)
            let pocket = field.fractal(q*3.3) * 0.43 + rng.value()*0.57
            if pocket > 0.49 {
                mesh.coastalTree(at: p - V3(0,size*0.39,0), height: size*rng.range(2.0,3.3),
                                 angle: rng.range(-.pi,.pi), spread: rng.range(0.88,1.23), distant: island.distant)
            } else {
                mesh.tree(at: p - V3(0,size*0.43,0), size: size, distant: island.distant, rng: &rng)
            }
        }
    }

    private func makeBoulder(centre: V2, base: Float, radii: V2, height: Float, angle: Float,
                           rng: inout SeedStream, mesh: inout CoastMesh) {
        let start = mesh.vertices.count
        let field = Field(seed: UInt32(truncatingIfNeeded: rng.next()))
        let sides = 25
        let tiers = 12
        let lean = V2(rng.range(-0.39, 0.41), rng.range(-0.27, 0.32))
        let tilt = V2(rng.range(-0.26, 0.26), rng.range(-0.25, 0.25))
        let ribs = rng.range(3.4, 7.6), joints = rng.count(13, 26)
        let crest = rng.range(0.89, 1.05), summitSlope = rng.range(0.56, 0.80)
        let topOffset = V2(rng.range(-0.28, 0.28), rng.range(-0.25, 0.25))
        let verdure = rng.range(0.06, 0.78)
        let material: Surface = base + height * 0.92 < 0.12 ? .reefRock : .limestone
        for k in 0...tiers {
            let t = Float(k) / Float(tiers + 1)
            let roof = smooth(0.55, 1.04, t)
            let cap = (1 - 0.20 * t) * (1 - 0.88 * smooth(summitSlope, 1.025, t))
            for j in 0..<sides {
                let a = Float(j) * 2 * .pi / Float(sides)
                let d = V2(cos(a), sin(a))
                let u = d * 2.8 + t * lean
                let outline = 0.74 + 0.42 * field.noise(d * 1.75 + 3.6)
                let macro = field.noise(u * 1.3 + V2(t, -t) * 0.8)
                let ribsUV = d * ribs + V2(t * 0.51, -t * 0.74)
                let gully = 1 - abs(2 * field.noise(ribsUV) - 1)
                let incision = pow(gully, 6)
                let chip = field.noise(d * 14.7 + V2(t * 5.7, t * 7.1))
                let joint = Float(j * joints) / Float(sides) + 0.79 * field.noise(d * 2.2 + t * 1.6)
                let fraction = joint - floor(joint)
                let crack = exp(-min(fraction, 1 - fraction) * 12)
                let slab = field.noise(V2(Float(Int(floor(joint)) % joints) * 3.74, t * 0.51))
                let r = cap * (outline + (macro - 0.5) * 0.39 - incision * 0.12 + (chip - 0.5) * 0.12
                               + (slab - 0.5) * 0.12 - crack * 0.072)
                let ridgeHeight = 0.58 + 0.45 * field.noise(d * 1.85 + 7.1) + 0.19 * macro
                let teeth = rooftop(d, field: field) * 0.12
                let cut = ((ridgeHeight - 1) * 0.82 + teeth) * (1 - smooth(0.83, 1, t) * 0.80)
                let y = base + height * (t * mix(1, crest, roof) + cut * roof)
                let ledge = 0.034 * (field.noise(d * 3.2 + Float(k / 5) * 0.61) - 0.5)
                let local = (d * (r + ledge) + lean * t + topOffset * roof) * radii
                let p = centre + rotate(local, angle)
                let skew = simd_dot(d, tilt) * roof * (1 - roof * 0.73)
                let shade = 0.97 - 0.26 * incision - 0.17 * crack + 0.08 * chip
                mesh.vertex(V3(p.x, y + height * skew, p.y), V3(0, 1, 0), material, shade: shade, tint: verdure)
            }
        }
        for k in 0...tiers {
            for j in 0..<sides {
                let i = start + k * sides + j
                let tangent = mesh.vertices[start + k * sides + (j + 1) % sides].position
                    - mesh.vertices[start + k * sides + (j + sides - 1) % sides].position
                let vertical = mesh.vertices[start + min(tiers, k + 1) * sides + j].position
                    - mesh.vertices[start + max(0, k - 1) * sides + j].position
                let n = unit(simd_cross(vertical, tangent))
                mesh.vertices[i].normalShade = V4(n, mesh.vertices[i].normalShade.w)
            }
        }
        mesh.connectRings(start: start, sides: sides, tiers: tiers)
        let peak = centre + rotate((lean + topOffset) * radii, angle)
        let top = mesh.vertices.count
        mesh.vertex(V3(peak.x, base + height * crest, peak.y), V3(0, 1, 0), material, tint: verdure)
        for j in 0..<sides { mesh.triangle(start + tiers * sides + j, top, start + tiers * sides + (j + 1) % sides) }

    }

    private func rooftop(_ direction: V2, field: Field) -> Float {
        let coarse = field.noise(direction * 3.7 + 2)
        let split = abs(field.noise(direction * 6.3) * 2 - 1)
        return coarse - 0.48 + (split - 0.38) * 0.65
    }
}
