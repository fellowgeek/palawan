import simd

/// Fraction of open-water wind reaching the lagoons, plus its world-space gradient.
public struct WindExposure {
    public static let side = 128
    public static let span: Float = 240
    public static let centre = V2(0, -20)
    public let samples: [V4]

    init(islands: [Island], downwind: V2) {
        let across = V2(-downwind.y, downwind.x)
        let blockers = islands.map { island -> (V2, Float, Float, Float) in
            let alongRadius = simd_length(rotate(downwind, -island.angle) * island.radii)
            let crossRadius = simd_length(rotate(across, -island.angle) * island.radii)
            return (island.centre, alongRadius, crossRadius, island.height)
        }
        let spacing = Self.span / Float(Self.side)
        var exposure = [Float](repeating: 1, count: Self.side * Self.side)
        for z in 0..<Self.side {
            for x in 0..<Self.side {
                let uv = (V2(Float(x), Float(z)) + 0.5) / Float(Self.side)
                let p = Self.centre + (uv - 0.5) * Self.span
                var shelter: Float = 0
                for (centre, alongRadius, crossRadius, height) in blockers {
                    let relative = p - centre, along = simd_dot(relative, downwind), cross = abs(simd_dot(relative, across))
                    let axial = max(0, along - 0.5 * alongRadius)
                    let width = crossRadius + axial * 0.12
                    let lee = smooth(-alongRadius, 0.45 * alongRadius, along) * (1 - smooth(0, 4.8 * height, axial))
                    let wake = lee * (1 - smooth(0.55 * width, 1.9 * width, cross))
                    let shore = 1 - smooth(0.80, 1.74, simd_length(V2(along / alongRadius, cross / crossRadius)))
                    shelter = max(shelter, max(wake * 0.84, shore * 0.70))
                }
                let edge = max(abs(uv.x-0.5), abs(uv.y-0.5))
                exposure[z * Self.side + x] = 1 - shelter * (1 - smooth(0.40, 0.49, edge))
            }
        }
        var result: [V4] = []
        result.reserveCapacity(exposure.count)
        for z in 0..<Self.side {
            for x in 0..<Self.side {
                let row = z * Self.side
                let dx = exposure[row + min(x+1, Self.side-1)] - exposure[row + max(0, x-1)]
                let dz = exposure[min(z+1, Self.side-1)*Self.side+x] - exposure[max(0, z-1)*Self.side+x]
                result.append(V4(exposure[row+x], dx/(2*spacing), dz/(2*spacing), 0))
            }
        }
        samples = result
    }
}

extension Coastline {
    public var windDirection: V2 {
        var hash = (shaderSeed ^ (shaderSeed >> 16)) &* 0x7feb352d
        hash = (hash ^ (hash >> 15)) &* 0x846ca68b
        let phase = Float((hash ^ (hash >> 16)) >> 8) * (2 * .pi / 16777216)
        // In the inverse transform a positive temporal phase travels opposite the wave vector.
        return -V2(cos(phase), sin(phase))
    }

    public func makeWindExposure() -> WindExposure {
        WindExposure(islands: islands, downwind: windDirection)
    }
}
