import Foundation
import simd

public enum CoastView: String, CaseIterable {
    case archipelago = "Archipelago"
    case cove = "Beach Cove"
    case passage = "Limestone Passage"
}

struct Island {
    let centre: V2
    let radii: V2
    let height: Float
    let angle: Float
    let distant: Bool
    let seed: UInt64
}

struct Sandbank {
    let centre: V2
    let radii: V2
    let angle: Float
    let elevation: Float
}

public struct Camera {
    public let eye: V3
    public let target: V3
    public let fov: Float
}

public struct Coastline {
    public let seed: UInt64
    public let view: CoastView
    public let clarity: Float
    public let wind: Float
    public let cloudCover: Float
    public let shaderSeed: UInt32
    let islands: [Island]
    let banks: [Sandbank]
    let field: Field
    private let eye: V3
    private let aim: V3
    private let sunAzimuth: Float
    private let sunElevation: Float
    private let phase: Float

    public init(seed: UInt64) {
        self.seed = seed
        // Half of the seed space uses elevated views. The other half is split between two low viewpoints.
        switch seed & 3 {
        case 1: view = .passage
        case 2: view = .cove
        default: view = .archipelago
        }
        var rng = SeedStream(state: seed)
        var layout = SeedStream(state: seed ^ 0x1b72a73e5f4a8149)
        let handedness: Float = layout.value() < 0.5 ? -1 : 1
        shaderSeed = UInt32(truncatingIfNeeded: rng.next())
        field = Field(seed: shaderSeed)
        clarity = rng.range(0.68, 1.36)
        wind = rng.range(0.67, 1.24)
        cloudCover = rng.range(0.40, 0.61)
        phase = rng.range(0, 2 * .pi)
        // A quartering sun separates the near walls and casts foliage shadows across cove sand.
        let azimuth = view == .cove ? rng.range(0.64, 1.26) : rng.range(0.82, 2.48)
        sunAzimuth = azimuth * (rng.value() < 0.5 ? 1 : -1)
        sunElevation = view == .cove ? rng.range(0.37, 0.88) : rng.range(0.32, 1.01)
        var formations: [Island] = [], beaches: [Sandbank] = []

        func island(_ x: Float, _ z: Float, _ rx: Float, _ rz: Float, _ h: Float, far: Bool = false) {
            formations.append(Island(
                centre: V2(handedness * (x + rng.range(-0.25, 0.25) * rx), z + rng.range(-0.32, 0.32) * rz),
                radii: V2(rx * rng.range(0.86, 1.15), rz * rng.range(0.85, 1.17)),
                height: h * rng.range(0.82, 1.18), angle: rng.range(-0.48, 0.48),
                distant: far, seed: rng.next()))
        }
        func bank(_ x: Float, _ z: Float, _ rx: Float, _ rz: Float, _ angle: Float, _ height: Float) {
            beaches.append(Sandbank(centre: V2(handedness * (x + rng.range(-1.7, 1.7)), z + rng.range(-1.6, 1.6)),
                                    radii: V2(rx, rz), angle: angle * handedness, elevation: height))
        }
        let start: V3, target: V3
        switch view {
        case .archipelago:
            start = V3(6, rng.range(13.5, 18), 48)
            target = V3(0, 6.0, -5)
            let hero = layout.range(5.5, 15.5), gap = layout.range(9, 22)
            island(hero, layout.range(-9, 1), 9, 6.6, 21)
            island(-gap, layout.range(-29, -13), 8.0, 7.2, layout.range(12, 20))
            island(-32, 1, 10, 11, 13)
            island(23, -30, 8, 6, 11)
            bank(hero + 2.1, -4.5, 9.7, 6.7, -0.28, layout.range(0.31, 0.91))
            bank(-3, 15, 13, 6, -0.63, -0.58)
        case .cove:
            start = V3(4, rng.range(3.4, 5.7), 39)
            target = V3(0, 4.6, -3)
            island(-23, -3, 12, 9, 17)
            island(layout.range(7.7, 15.7), layout.range(-14, -3), 6.55, 6.25, 16)
            island(-13, -27, 10, 6, 12)
            bank(-28, 13, 21, 28, -0.29, 2.45)
            bank(-20, 33, 14, 11, 0.38, 0.84)
            bank(9, -8, 9.5, 6.6, 0.15, 0.22)
        case .passage:
            start = V3(1, rng.range(2.6, 4.4), 36)
            target = V3(1.5, 4.2, -9)
            island(layout.range(-25, -17), layout.range(0, 6), 10.2, 10, 17)
            island(layout.range(13, 22), layout.range(-12, -2), 11, 6.5, 17)
            island(-10, -32, 9, 7, 13)
            bank(-22, 2, 16, 14, -0.46, 1.02)
            bank(15, -14, 15, 8, 0.30, 1.28)
            bank(-3, 20, 13, 10, 0.52, -0.61)
        }
        eye = start * V3(handedness, 1, 1) + V3(rng.range(-2.3, 2.3), 0, rng.range(-2, 2))
        aim = target * V3(handedness, 1, 1) + V3(rng.range(-1.8, 1.8), rng.range(-0.45, 0.45), 0)
        for (x, z, w, h) in [(-76, -63, 18, 16), (52, -73, 13, 12), (-38, -124, 14, 14),
                             (19, -163, 11, 9), (-105, -173, 33, 23), (102, -185, 38, 23),
                             (-45, -246, 35, 20), (58, -278, 26, 15)] {
            island(Float(x), Float(z), Float(w), Float(w) * 0.64, Float(h), far: true)
        }
        islands = formations
        banks = beaches
    }

    public func camera(at seconds: Double, aspect: Float) -> Camera {
        let a = Float(seconds.truncatingRemainder(dividingBy: 600)) * (2 * .pi / 600)
        let yaw = 0.052 * sin(2 * a + phase)
        var offset = rotate(V2(eye.x - aim.x, eye.z - aim.z), yaw)
        // Pull back in a portrait crop so both walls still read as a passage.
        offset *= max(1, min(1.8, 0.96 / max(0.25, aspect)))
        offset *= 1 + 0.014 * sin(3 * a + phase)
        let cameraEye = V3(aim.x + offset.x, eye.y + 0.32 * sin(2 * a + phase), aim.z + offset.y)
        let target = aim + V3(0.74 * sin(2 * a), 0.17 * sin(a), 0.35 * cos(a + phase))
        return Camera(eye: cameraEye, target: target, fov: (43 + 0.75 * sin(a + phase)) * .pi / 180)
    }

    public func sun(at seconds: Double) -> V3 {
        let a = Float(seconds.truncatingRemainder(dividingBy: 1_800)) * (2 * .pi / 1_800)
        let az = sunAzimuth + 0.14 * sin(a + phase)
        let el = sunElevation + 0.085 * sin(a)
        return V3(sin(az) * cos(el), sin(el), cos(az) * cos(el))
    }

    func bedHeight(_ p: V2) -> Float {
        let patch = field.fractal(p * 0.066)
        var height = -14.5 + 3.2 * (patch - 0.5) - smooth(33, 132, simd_length(p)) * 14
        for island in islands {
            let q = rotate(p - island.centre, -island.angle) / island.radii
            let d = simd_length(q) + (patch - 0.5) * 0.22
            guard d < 3.8 else { continue }
            let shelf = 0.18 - max(0, d - 0.72) * 3.1 - max(0, d - 1.42) * 5.3
            height = max(height, shelf + (patch - 0.5) * 0.9)
        }
        for bank in banks {
            let d = simd_length(rotate(p - bank.centre, -bank.angle) / bank.radii)
            let edge = d + (field.noise(p * 0.10) - 0.5) * 0.10
            height = max(height, bank.elevation - 1.55 * edge * edge + 0.22 * (patch - 0.5))
        }
        let foreground = exp(-simd_length_squared((p - V2(2, 20)) / V2(48, 26)))
        let shoal = -14.4 + foreground * 12.2 + (patch - 0.5) * 5.5
        let floor = max(height, shoal - smooth(38, 108, simd_length(p)) * 18)
        let reef = smooth(0.40, 0.61, patch) * smooth(0.31, 1.55, -floor)
        let channelX = 3 + 10 * sin(p.y * 0.043 + phase)
        let channel = exp(-pow((p.x - channelX) / 8.6, 2)) * smooth(0.8, 4.2, -floor)
        return floor + reef * (0.21 + 0.78 * field.noise(p * 0.80)) - 7.3 * channel
    }
}
