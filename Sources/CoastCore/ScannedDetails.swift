import Foundation
import simd

/// A low-resolution mesh of a sea-worn ledge. Each seed bends it onto its own karst shoreline.
struct Outcrop {
    struct Vertex {
        let position, normal: V3
        let uv: V2
    }
    let vertices: [Vertex]
    let indices: [UInt32]

    static let shared: Outcrop? = {
        let bundle = Bundle.module
        guard let url = bundle.url(forResource: "Outcrop", withExtension: "mesh"),
              let data = try? Data(contentsOf: url), data.count >= 12, data.prefix(4) == Data("COAS".utf8) else { return nil }
        return data.withUnsafeBytes { bytes in
            func word(_ i: Int) -> UInt32 { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            func value(_ i: Int) -> Float { Float(bitPattern: word(i)) }
            let nv = Int(word(4)), ni = Int(word(8)), end = 12 + nv * 32
            guard data.count == end + ni * 4, nv > 0, ni % 3 == 0 else { return nil }
            let vertices = (0..<nv).map { vertex -> Vertex in
                let k = 12 + vertex * 32
                return Vertex(position: V3(value(k), value(k+4), value(k+8)), normal: V3(value(k+12), value(k+16), value(k+20)),
                              uv: V2(value(k+24), value(k+28)))
            }
            let indices = (0..<ni).map { word(end + $0 * 4) }
            guard indices.allSatisfy({ $0 < UInt32(nv) }) else { return nil }
            return Outcrop(vertices: vertices, indices: indices)
        }
    }()
}

/// Five-by-five measured depths per canopy slice, in the same order as the color and normal atlases.
struct TreeDepth {
    static let variants = 3, grid = 5
    let heightScale: Float
    let slabs: [UInt8]

    static let crowns: [TreeDepth] = {
        let bundle = Bundle.module
        let stride = 4 + 3 * 4 * grid * grid
        guard let url = bundle.url(forResource: "TreeDepth", withExtension: "bin"),
              let data = try? Data(contentsOf: url), data.count == 4 + stride * variants,
              data.prefix(4) == Data("PTR1".utf8) else { return [] }
        return (0..<variants).map { i in
            let start = 4 + i * stride
            let bits = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: start, as: UInt32.self) }
            return TreeDepth(heightScale: Float(bitPattern: UInt32(littleEndian: bits)),
                             slabs: Array(data[start + 4..<start + stride]))
        }
    }()
}

extension CoastMesh {
    mutating func coastalTree(at base: V3, height: Float, angle: Float, spread: Float, distant: Bool = false) {
        let yaw = V2(cos(angle), sin(angle))
        let frame = unit(V3(yaw.x, spread, yaw.y))
        let lower: Float = -0.15 / 5.5, upper = lower + 1
        var tree = SeedStream(state: UInt64(base.x.bitPattern) << 32 | UInt64(base.z.bitPattern))
        let variant = tree.count(0, TreeDepth.variants - 1)
        let measured = TreeDepth.crowns
        guard measured.indices.contains(variant) else { return }
        let crown = measured[variant], extent = height * crown.heightScale
        let steps = !distant && height >= 2.3 ? TreeDepth.grid - 1 : 1
        for axis in 0..<3 {
            for layer in 0..<4 {
                let start = vertices.count
                for y in 0...steps {
                    for x in 0...steps {
                        let u = Float(x) / Float(steps), v = Float(y) / Float(steps)
                        let cell = ((axis * 4 + layer) * TreeDepth.grid + y) * TreeDepth.grid + x
                        let inside = steps == 1 ? 0.5 : Float(crown.slabs[cell]) / 255
                        let depth = (Float(layer) + inside) * 0.25
                        let local: V3
                        switch axis {
                        case 0: local = V3(u - 0.5, upper - v, depth - 0.5)
                        case 1: local = V3(depth - 0.5, upper - v, 0.5 - u)
                        default: local = V3(u - 0.5, lower + depth, v - 0.5)
                        }
                        let xz = V2(local.x*yaw.x - local.z*yaw.y, local.x*yaw.y + local.z*yaw.x) * (extent * spread)
                        let atlasU = (Float(layer) + u * 0.997 + 0.0015) / 4
                        let atlasV = (Float(variant * 3 + axis) + v * 0.997 + 0.0015) / Float(3 * TreeDepth.variants)
                        vertices.append(CoastVertex(base + V3(xz.x, local.y * extent, xz.y), frame,
                                                    Float(Surface.coastalTree.rawValue) + atlasV * 0.5, atlasU))
                    }
                }
                for y in 0..<steps {
                    for x in 0..<steps {
                        let i = start + y * (steps + 1) + x, next = i + steps + 1
                        triangle(i, next, i+1)
                        triangle(i+1, next, next+1)
                    }
                }
            }
        }
    }

    mutating func coastalLedge(island: Island, angle: Float, width: Float, height: Float, density: (V3) -> Float) {
        guard let scan = Outcrop.shared else { return }
        let direction = V2(cos(angle), sin(angle)), tangent = V2(direction.y, -direction.x)
        let reach = max(island.radii.x, island.radii.y) * 1.75 + 2
        let samples = 41
        var profile: [Float] = []
        for k in 0..<samples {
            let lateral = (Float(k) / Float(samples - 1) - 0.5) * width
            var radius = reach
            while radius > 0 {
                let p = direction * radius + tangent * lateral
                if density(V3(p.x, height * 0.38, p.y)) > 0 { break }
                radius -= 0.18
            }
            profile.append(radius)
        }
        let worldD = rotate(direction, island.angle), worldT = rotate(tangent, island.angle)
        let scale = V3(width / 40.93, height / 10.05, height / 10.05)
        let start = UInt32(vertices.count)
        for vertex in scan.vertices {
            let p = vertex.position
            let u = sat((p.x + 20.52) / 40.94), f = u * Float(samples - 1)
            let i = min(Int(f), samples - 2), d = mix(profile[i], profile[i+1], f - Float(i))
            let edge = abs(2*u - 1)
            let crest = smooth(0.41, 1.0, p.y / 10.05)
            let inset = height * (0.12 + 1.35 * edge * edge * edge + 0.69 * crest)
            let xz = island.centre + worldT * (p.x * scale.x) + worldD * (d + p.z * scale.z + height * 0.32 - inset)
            let n = vertex.normal / scale, nxz = worldT * n.x + worldD * n.z
            vertices.append(CoastVertex(V3(xz.x, p.y * scale.y - 0.72, xz.y), unit(V3(nxz.x, n.y, nxz.y)),
                                        Float(Surface.outcrop.rawValue) + sat(vertex.uv.y) * 0.5, sat(vertex.uv.x)))
        }
        indices.append(contentsOf: scan.indices.map { start + $0 })
    }
}
