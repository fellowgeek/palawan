import Foundation
import simd

public typealias V2 = SIMD2<Float>
public typealias V3 = SIMD3<Float>
public typealias V4 = SIMD4<Float>

@inline(__always) func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func sat(_ x: Float) -> Float { min(1, max(0, x)) }
@inline(__always) func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = sat((x - a) / (b - a))
    return t * t * (3 - 2 * t)
}
@inline(__always) func unit(_ v: V3) -> V3 {
    simd_length_squared(v) > 0.0000001 ? simd_normalize(v) : V3(0, 1, 0)
}
@inline(__always) func rotate(_ v: V2, _ angle: Float) -> V2 {
    let c = cos(angle), s = sin(angle)
    return V2(c * v.x - s * v.y, s * v.x + c * v.y)
}

// SplitMix64 defines the sequence independently of the Swift standard library.
struct SeedStream {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var n = state
        n = (n ^ (n >> 30)) &* 0xbf58476d1ce4e5b9
        n = (n ^ (n >> 27)) &* 0x94d049bb133111eb
        return n ^ (n >> 31)
    }
    // Reserve a deterministic subsequence so adding fine geometry does not move later plants.
    mutating func substream(reserving draws: Int) -> SeedStream {
        let stream = self
        state &+= UInt64(draws) &* 0x9e3779b97f4a7c15
        return stream
    }
    mutating func value() -> Float { Float(next() >> 40) / 16_777_216 }
    mutating func range(_ lo: Float, _ hi: Float) -> Float { mix(lo, hi, value()) }
    mutating func count(_ lo: Int, _ hi: Int) -> Int { lo + Int(next() % UInt64(hi - lo + 1)) }
}

struct Field {
    let seed: UInt32

    @inline(__always) private func hash(_ x: Int, _ y: Int) -> Float {
        var h = (UInt32(truncatingIfNeeded: x) &* 0x8da6b343) ^ (UInt32(truncatingIfNeeded: y) &* 0xd8163841) ^ seed
        h = (h ^ (h >> 16)) &* 0x7feb352d
        h = (h ^ (h >> 15)) &* 0x846ca68b
        return Float((h ^ (h >> 16)) >> 8) / 16_777_216
    }

    @inline(__always) func noise(_ p: V2) -> Float {
        let ix = Int(floor(p.x)), iy = Int(floor(p.y))
        var fx = p.x - Float(ix), fy = p.y - Float(iy)
        fx = fx * fx * (3 - 2 * fx)
        fy = fy * fy * (3 - 2 * fy)
        return mix(mix(hash(ix, iy), hash(ix + 1, iy), fx),
                   mix(hash(ix, iy + 1), hash(ix + 1, iy + 1), fx), fy)
    }

    func fractal(_ p: V2) -> Float {
        noise(p) * 0.56 + noise(p * 2.07 + V2(13, 7)) * 0.28 + noise(p * 4.17 - V2(3, 17)) * 0.16
    }

    @inline(__always) func volume(_ p: V3) -> Float {
        let z = floor(p.z), u = p.z - z
        let plane = V2(p.x, p.y) + V2(31, 73) * z
        return mix(noise(plane), noise(plane + V2(31, 73)), u * u * (3 - 2 * u))
    }

    func limestoneDisplacement(_ world: V3) -> Float {
        let warp = volume(world * 0.53) - 0.5
        var q = V3(world.x + 0.14 * world.y, world.z - 0.10 * world.y, world.y * 0.36) * 1.34
        q += V3(warp * 0.67, -warp * 0.54, warp * 0.32)
        var amplitude: Float = 0.19, carry: Float = 1, relief: Float = 0
        // Large solution channels guide smaller fissures and chips on the same bed.
        for _ in 0..<4 {
            let ridge = 1 - abs(volume(q) * 2 - 1)
            let groove = ridge * ridge * carry
            relief -= amplitude * (groove - 0.37)
            carry = min(1, 0.36 + groove * 1.28)
            amplitude *= 0.47
            q = q * 2.11 + V3(6.3, 12.7, -3.2)
        }
        return relief + (volume(world * 4.7) - 0.5) * 0.054
    }
}

public func lookAt(_ eye: V3, _ target: V3) -> simd_float4x4 {
    let forward = simd_normalize(target - eye)
    let side = simd_normalize(simd_cross(forward, V3(0, 1, 0)))
    let up = simd_cross(side, forward)
    return simd_float4x4(columns: (
        V4(side.x, up.x, -forward.x, 0), V4(side.y, up.y, -forward.y, 0),
        V4(side.z, up.z, -forward.z, 0),
        V4(-simd_dot(side, eye), -simd_dot(up, eye), simd_dot(forward, eye), 1)
    ))
}

public func perspective(fov: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let y = 1 / tan(fov / 2)
    let z = far / (near - far)
    return simd_float4x4(diagonal: V4(y / aspect, y, z, 0))
        + simd_float4x4(columns: (.zero, .zero, V4(0, 0, 0, -1), V4(0, 0, near * z, 0)))
}

public func sunProjection(direction: V3) -> simd_float4x4 {
    let centre = V3(0, 6, -23)
    let ortho = simd_float4x4(columns: (V4(1 / 108.0, 0, 0, 0), V4(0, 1 / 89.0, 0, 0),
                                       V4(0, 0, -1 / 500.0, 0), V4(0, 0, 0, 1)))
    return ortho * lookAt(centre + direction * 230, centre)
}
