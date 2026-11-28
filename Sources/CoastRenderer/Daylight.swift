import Foundation
import Metal

struct Daylight {
    let texture: MTLTexture
    let sun: SIMD2<Float>

    init(url: URL, device: MTLDevice, queue: MTLCommandQueue) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let header = 20
        let packed = data.prefix(4) == Data("PSK9".utf8)
        let stride = packed ? 4 : 8
        guard data.count >= header, packed || data.prefix(4) == Data("PSKY".utf8) else {
            throw RenderFailure("Invalid daylight hemisphere header.")
        }
        func word(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        let width = Int(word(4)), height = Int(word(8))
        guard (1...8192).contains(width), (1...4096).contains(height),
              data.count == header + width * height * stride else { throw RenderFailure("Incomplete daylight hemisphere.") }
        sun = SIMD2(Float(bitPattern: word(12)), Float(bitPattern: word(16)))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: packed ? .rgb9e5Float : .rgba16Float,
                                                           width: width, height: height, mipmapped: true)
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc), let cmd = queue.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else { throw RenderFailure("Could not load the photographic daylight.") }
        self.texture = texture
        texture.label = "Photographic sky radiance"
        data.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!.advanced(by: header), bytesPerRow: width * stride)
        }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error = cmd.error { throw error }
    }
}
