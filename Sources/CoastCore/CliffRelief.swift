import Foundation
import simd

/// Band-limited copies of the cliff surveys displace the mesh at their material scales.
struct CliffRelief {
    let side: Int
    let pixels: [UInt8]

    private init(_ name: String, side: Int) {
        self.side = side
        let bundle = Bundle.module
        if let url = bundle.url(forResource: name, withExtension: "r8"), let data = try? Data(contentsOf: url),
           data.count == side * side {
            pixels = Array(data)
        } else {
            pixels = []
        }
    }

    static let cliff = CliffRelief("CliffHeight", side: 256)
    static let joints = CliffRelief("JointHeight", side: 64)
    static let flutes = CliffRelief("FluteHeight", side: 64)

    @inline(__always) private func sample(_ u: Float, _ v: Float) -> Float {
        let x = u * Float(side) - 0.5, y = v * Float(side) - 0.5
        let ix = Int(floor(x)), iy = Int(floor(y)), mask = side - 1
        let a = (iy & mask) * side, b = ((iy + 1) & mask) * side
        let l = ix & mask, r = (ix + 1) & mask
        return mix(mix(Float(pixels[a+l]), Float(pixels[a+r]), x - Float(ix)),
                   mix(Float(pixels[b+l]), Float(pixels[b+r]), x - Float(ix)), y - Float(iy)) / 255
    }

    func height(at q: V3, weights w: V3) -> Float {
        guard !pixels.isEmpty else { return 0.5 }
        return simd_dot(w, V3(sample(q.z, -q.y), sample(q.x, q.z), sample(q.x, -q.y)))
    }

    // Dissolution widens joints along the local rock strike. Individual slots fade out along the bed.
    static func slot(_ p: V3, tint: Float) -> Float {
        let azimuth = 0.38 + 2.46*tint, strike = V2(cos(azimuth),sin(azimuth))
        let xz = V2(p.x,p.z), cross = simd_dot(xz,V2(-strike.y,strike.x))
        let bend = 0.13*sin(p.y*0.46 + cross*0.21) + 0.047*sin(cross*1.83 + p.y*0.91)
        let q = (simd_dot(xz,strike) + (0.08-0.22*tint)*p.y + bend) / 0.94 + 8*tint
        let bed = floor(q), centre = 0.5 + 0.24*sin(bed*4.61 + tint*7)
        let d = abs(q-bed-centre) * 0.94
        let open = smooth(-0.70,0.61,sin(1.78*bed + 0.41*cross + 0.31*p.y + tint*6))
        return open * (1-smooth(0.012,0.13,d))
    }

    static func displacement(_ p: V3, weights w: V3, tint: Float) -> Float {
        let q = p / 16 + V3(tint, -tint, tint * 0.72)
        let dipped = V3(p.x + 0.13*p.y, p.y, p.z - 0.09*p.y)
        let offset = V3(tint*2.1, tint*0.31, -tint)
        return (cliff.height(at: q, weights: w) - 0.5) * 0.49
             + (flutes.height(at: dipped/7.2 + offset, weights: w) - 0.5) * 1.03
             + (joints.height(at: dipped/4.3 + offset, weights: w) - 0.47) * 0.29 - slot(p, tint: tint) * 0.18 * (1 - w.y)
    }
}
