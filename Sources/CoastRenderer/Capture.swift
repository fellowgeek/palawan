import CoastCore
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

extension MetalCoast {
    public func capture(_ scene: RenderedCoast, seconds: Double, cameraSeconds: Double? = nil,
                        width: Int, height: Int, to url: URL) throws {
        try capture(scene, timing: FrameTiming(seconds: seconds, cameraSeconds: cameraSeconds), width: width, height: height, to: url)
    }

    public func capture(_ scene: RenderedCoast, timing: FrameTiming, width: Int, height: Int, to url: URL) throws {
        let file = try MediaExport(to: url, extension: "png")
        defer { file.cleanUp() }
        guard (16...8192).contains(width), (16...8192).contains(height) else {
            throw RenderFailure("PNG dimensions must each be between 16 and 8192 pixels.")
        }
        try Task.checkCancellation()
        let targets = try FrameTargets(device: device, width: width, height: height, tracesWater: scene.tracesWater, quality: quality)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.outputFormat, width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        let rowStride = (width * 4 + 255) / 256 * 256
        guard let output = device.makeTexture(descriptor: desc), let command = queue.makeCommandBuffer(),
              let buffer = device.makeBuffer(length: rowStride * height, options: .storageModeShared) else {
            throw RenderFailure("Could not allocate the capture buffer.")
        }
        try encode(scene, timing: timing, targets: targets, output: output, command: command)
        guard let blit = command.makeBlitCommandEncoder() else { throw RenderFailure("Could not read back the rendered frame.") }
        blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: rowStride, destinationBytesPerImage: rowStride * height)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let data = Data(bytes: buffer.contents(), count: buffer.length)
        let bitmap = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowStride, space: space, bitmapInfo: bitmap, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(file.staging as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw RenderFailure("Could not create a PNG at \(url.path).")
        }
        var note = "Palawan · seed \(scene.coast.seed) · \(timing.motion) s · \(quality.rawValue)"
        if timing.camera != timing.motion { note += " · camera \(timing.camera) s" }
        let properties: [CFString: Any] = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: note]]
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        if !CGImageDestinationFinalize(dest) { throw RenderFailure("Could not finish writing \(url.path).") }
        try file.publish()
    }
}
