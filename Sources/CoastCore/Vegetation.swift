import Foundation
import simd

extension CoastMesh {
    mutating func tree(at base: V3, size: Float, distant: Bool, rng: inout SeedStream) {
        let spread = rng.range(0.72, 1.28) * size
        let centre = base + V3(rng.range(-0.16, 0.16), rng.range(0.65, 1.10), rng.range(-0.16, 0.16)) * size
        let spin = rng.range(0, 2 * .pi), shoots = distant ? 11 : rng.count(22, 30)
        var growth = rng.substream(reserving: 6 * shoots)
        if !distant && size > 0.68 {
            stem(from: base, to: centre, width: size * 0.044, tip: size * 0.023)
        }
        let limbs = distant ? 3 : growth.count(4, 6)
        for limb in 0..<limbs {
            let a = spin + Float(limb) * 2.39996 + growth.range(-0.30, 0.30)
            let radial = V3(cos(a), 0, sin(a)), side = V3(-sin(a), 0, cos(a))
            let fork = centre + radial * spread * growth.range(0.19, 0.46) + V3(0, size * growth.range(-0.03, 0.33), 0)
            if !distant && size > 0.68 {
                stem(from: centre, to: fork, width: size * 0.025, tip: size * 0.010)
            }
            for _ in stride(from: limb, to: shoots, by: limbs) {
                let direction = unit(radial + side * growth.range(-1.0, 1.0) + V3(0, growth.range(-0.25, 1.59), 0))
                let tip = fork + direction * spread * growth.range(0.42, 0.95)
                let axis = tip - fork
                let width = unit(side + V3(0, growth.range(-0.78, 0.62), 0)) * simd_length(axis) * growth.range(0.33, 0.58)
                let normal = unit(radial * 0.62 + V3(0, growth.range(0.47, 1.22), 0))
                let i = vertices.count, tag = Float(Surface.leafSpray.rawValue)
                // A hinged pair of wings follows the twig, so the spray can catch light on either flank.
                for j in 0...1 {
                    let root = j == 0 ? fork : tip
                    let material = tag + Float(1-j) * 0.5
                    vertices.append(CoastVertex(root - width, unit(normal - width / size), material, 0))
                    vertices.append(CoastVertex(root + normal * size * 0.080, normal, material, 0.5))
                    vertices.append(CoastVertex(root + width, unit(normal + width / size), material, 1))
                }
                triangle(i,i+3,i+1)
                triangle(i+1,i+3,i+4)
                triangle(i+1,i+4,i+2)
                triangle(i+2,i+4,i+5)
            }
        }
    }

    mutating func stem(from a: V3, to b: V3, width: Float, tip: Float) {
        let start = vertices.count, sides = 5
        let axis = unit(b - a)
        let u = unit(simd_cross(axis, abs(axis.z) < 0.9 ? V3(0, 0, 1) : V3(1, 0, 0)))
        let v = simd_cross(u, axis)
        for end in 0...1 {
            for j in 0..<sides {
                let angle = Float(j) * 2 * .pi / Float(sides)
                let n = cos(angle) * u + sin(angle) * v
                vertex((end == 0 ? a : b) + n * (end == 0 ? width : tip), n, .bark)
            }
        }
        connectRings(start: start, sides: sides, tiers: 1)
    }

    mutating func palm(at base: V3, height: Float, rng: inout SeedStream) {
        let lean = V3(rng.range(-0.25, 0.25), 0, rng.range(-0.22, 0.22)) * height
        let spin = rng.range(0, 2 * .pi)
        var growth = rng.substream(reserving: 33)
        let curl = V3(-lean.z, 0, lean.x) * growth.range(-0.65, 0.65)
        func trunk(_ t: Float) -> V3 {
            base + V3(0, height*t, 0) + lean * (t*t*(2-t)) + curl * sin(.pi*t)
        }
        let first = vertices.count, sides = 10, rings = 16
        for i in 0...rings {
            let t = Float(i) / Float(rings), centre = trunk(t)
            let radius = height * (0.030 - 0.012*t + 0.029*exp(-t*15) + 0.0035*pow(t, 9))
            let axial = unit(trunk(t + 0.002) - trunk(t - 0.002))
            for j in 0..<sides {
                let angle = spin + Float(j)*2 * .pi / Float(sides)
                let radial = V3(cos(angle),0,sin(angle))
                let n = unit(radial - axial * simd_dot(radial,axial))
                vertex(centre + n*radius, n, .palmTrunk, tint: t)
            }
        }
        connectRings(start: first, sides: sides, tiers: rings)

        let crown = trunk(1), fronds = growth.count(18, 23)
        for j in 0..<fronds {
            let age = (Float(j) + growth.range(0.05,0.90)) / Float(fronds)
            let a = spin + Float(j)*2.39996 + growth.range(-0.24,0.24)
            let outward = V3(cos(a),0,sin(a)), side = V3(-sin(a),0,cos(a))
            let length = height * growth.range(0.41, 0.60) * (0.66 + 0.34*sin(.pi*age))
            let droop = 0.31 + age * growth.range(0.87,1.31)
            let elevation = 1.34 - 1.17*age
            let twist = growth.range(-0.24,0.24), tint = sat(age*0.86 + growth.range(-0.09,0.14))
            let root = crown + outward * height * 0.016 + V3(0,(0.068-age*0.105)*height,0)
            func spine(_ t: Float) -> V3 {
                let reach = t * (0.22 + 0.70*age) + 0.34*t*t
                return root + length * (outward*reach + side*(twist*t*t) + V3(0,t*elevation - t*t*droop,0))
            }
            let firstRib = vertices.count, stations = 12
            for k in 0...stations {
                let t = Float(k)/Float(stations), axis = unit(spine(t+0.008) - spine(t-0.008))
                let up = unit(simd_cross(side, axis)), lateral = unit(simd_cross(axis, up))
                let radius = length * (0.013*(1-t) + 0.001)
                for (v,w): (Float,Float) in [(1,0),(-0.5,0.866),(-0.5,-0.866)] {
                    let n = up*v + lateral*w
                    vertex(spine(t) + n*radius, n, .palm, shade: 0.78+0.22*t, tint: tint*0.7)
                }
            }
            connectRings(start: firstRib, sides: 3, tiers: stations)
            let pairs = growth.count(28, 37)
            for k in 0..<pairs {
                for sign: Float in [-1, 1] {
                    let t = 0.095 + 0.89*(Float(k) + growth.range(0,0.74))/Float(pairs)
                    let axis = unit(spine(t+0.005) - spine(t-0.005))
                    let reach = length * (0.03 + 0.19*pow(sin(t * .pi),0.65)) * growth.range(0.80,1.13)
                    let fan = side*sign + outward*growth.range(0.19,0.56)
                    let bend = reach*(0.44 + age*0.60 + growth.range(-0.18,0.25))
                    let halfWidth = length * growth.range(0.008,0.014) * (0.48 + 0.52*sin(t * .pi))
                    let direction = unit(fan - V3(0,bend/reach,0))
                    let across = unit(axis - direction*simd_dot(axis,direction))
                    var n = unit(simd_cross(direction,across))
                    if n.y < 0 { n = -n }
                    let blade = vertices.count, attach = spine(t), color = sat(tint + growth.range(-0.045,0.045))
                    vertex(attach, n, .palm, shade: 0.69, tint: color)
                    for f: Float in [0.37, 0.73] {
                        let mid = attach + fan*(reach*f) + V3(0, reach*0.16*sin(f * .pi) - bend*f*f,0)
                        let width = halfWidth * (1.25 - 0.65*f)
                        vertex(mid - across*width, unit(n - across*0.34), .palm, shade: 0.88, tint: color)
                        vertex(mid + n*width*0.28, n, .palm, shade: 0.98, tint: color)
                        vertex(mid + across*width, unit(n + across*0.34), .palm, shade: 0.85, tint: color)
                    }
                    vertex(attach + fan*reach - V3(0,bend,0), n, .palm, tint: min(1, color+0.047))
                    for (a,b,c) in [(0,1,2),(0,2,3),(1,4,2),(2,4,5),(2,5,3),(3,5,6),(4,7,5),(5,7,6)] {
                        triangle(blade+a, blade+b, blade+c)
                    }
                }
            }
        }
    }
}
