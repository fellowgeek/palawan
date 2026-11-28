import Foundation
import simd

extension Coastline {
    /// Sample the rendered shelf triangles so centimetre-scale objects rest on the visible sand.
    func scatterBeachDrift(on mesh: inout CoastMesh) {
        let shelfIndices = mesh.indices.count
        var rng = SeedStream(state: seed ^ 0x738eed06f934)
        for i in stride(from: 0, to: shelfIndices, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])].position
            let b = mesh.vertices[Int(mesh.indices[i+1])].position
            let c = mesh.vertices[Int(mesh.indices[i+2])].position
            guard max(a.y, max(b.y, c.y)) > -0.08 else { continue }
            let centre = (a + b + c) / 3
            let patch = field.noise(V2(centre.x, centre.z) * 0.43)
            let strand = exp(-pow((centre.y - 0.31 - 0.24 * patch) / 0.19, 2))
            let areaNormal = simd_cross(b - a, c - a)
            let count = Int(0.5 * simd_length(areaNormal) * (0.53 + patch*patch*2.1 + 3.1*strand) + rng.value())
            let normal = unit(areaNormal)
            for _ in 0..<count {
                var u = rng.value(), v = rng.value()
                if u + v > 1 { u = 1-u; v = 1-v }
                let p = a + u*(b-a) + v*(c-a)
                guard p.y > -0.08 else { continue }
                let angle = rng.range(0, 2 * .pi)
                let horizontal = V3(cos(angle), 0, sin(angle))
                let along = unit(horizontal - normal * simd_dot(horizontal, normal))
                let across = simd_cross(along, normal)
                let kind = rng.value(), tint = rng.value()
                if kind < 0.47 || p.y < 0.04 {
                    mesh.shellChip(at: p, along: along, across: across, normal: normal,
                                   length: rng.range(0.022, 0.080), tint: tint)
                } else if kind < 0.86 {
                    let size = rng.value()
                    mesh.fallenLeaf(at: p, along: along, across: across, normal: normal,
                                    length: 0.073 + 0.22*size*size, tint: tint)
                } else {
                    let length = rng.range(0.10, 0.32), lift = normal * 0.005
                    let fork = p + lift + (along * 0.62 + across * 0.09) * length
                    mesh.stem(from: p + lift, to: fork, width: length*0.020, tip: length*0.014)
                    mesh.stem(from: fork, to: p + lift + along*length, width: length*0.014, tip: length*0.005)
                }
            }
        }
    }
}

extension CoastMesh {
    fileprivate mutating func fallenLeaf(at p: V3, along: V3, across: V3, normal: V3, length: Float, tint: Float) {
        let start = vertices.count
        for row in 0...5 {
            let t = Float(row)/5, belly = max(0.018, sin(.pi * t))
            let spine = p + length * (along*(t-0.5) + across*(tint-0.5)*0.22*belly)
            let width = length * (0.14 + 0.08*tint) * belly
            let curl = length * (0.008 + 0.11*t*t*t + 0.015*belly)
            for edge in -1...1 {
                let k = Float(edge)
                let lift = curl + width * abs(k) * (0.25 + 0.18*k)
                vertex(spine + k*width*across + lift*normal, unit(normal - 0.42*k*across - 0.26*t*t*along),
                       .dryLeaf, shade: edge == 0 ? 0.69 : 1, tint: tint)
            }
            if row == 0 { continue }
            for column in 0..<2 {
                let a = start + (row-1)*3 + column
                triangle(a, a+1, a+3)
                triangle(a+1, a+4, a+3)
            }
        }
    }

    fileprivate mutating func shellChip(at p: V3, along: V3, across: V3, normal: V3, length: Float, tint: Float) {
        let start = vertices.count
        vertex(p + normal*length*0.035, normal, .shell, shade: 0.67, tint: tint)
        for ring in 1...2 {
            let r = Float(ring) * 0.5
            for ray in 0...6 {
                let angle = (Float(ray)/6 - 0.5) * (1.42 + 0.73*tint)
                let direction = along*cos(angle) + across*sin(angle)
                let ridge: Float = ray.isMultiple(of: 2) ? 0.055 : 0
                let lip: Float = ring == 1 ? 0.14 : 0.018
                vertex(p + length * (direction*r + normal*(lip+ridge*r)),
                       unit(normal + direction*(r-0.45) - across*ridge), .shell,
                       shade: ridge > 0 ? 1 : 0.78, tint: tint)
                if ray == 0 { continue }
                let edge = vertices.count - 1
                if ring == 1 { triangle(start, edge, edge-1) }
                else {
                    triangle(edge-8, edge, edge-1)
                    triangle(edge-8, edge-7, edge)
                }
            }
        }
    }
}
