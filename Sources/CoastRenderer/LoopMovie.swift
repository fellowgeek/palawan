import AVFoundation
import CoastCore
import CoreVideo
import Foundation
import Metal

extension MetalCoast {
    public func writeLoop(_ scene: RenderedCoast, start: Double, width: Int, height: Int,
                          duration: Int, fps: Int, to url: URL, cameraSpeed: Double = 1, firstFrame: ((CVPixelBuffer) -> Void)? = nil,
                          progress: (Int, Int) -> Void) async throws {
        guard min(width, height) >= 16, max(width, height) <= 4096, min(width, height) <= 2304,
              width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            throw RenderFailure("H.264 needs even dimensions from 16 pixels up to 4096 × 2304 in either orientation.")
        }
        guard (2...120).contains(duration), (1...60).contains(fps) else {
            throw RenderFailure("Choose 2–120 seconds and 1–60 frames per second.")
        }
        let file = try MediaExport(to: url, extension: "mp4")
        defer { file.cleanUp() }
        let writer = try AVAssetWriter(outputURL: file.staging, fileType: .mp4)
        let rate = Double(width * height * fps) * (quality == .high ? 0.26 : quality == .balanced ? 0.17 : 0.11)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: kCVImageBufferTransferFunction_sRGB as String,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(250_000, Int(rate)),
                                               AVVideoExpectedSourceFrameRateKey: fps,
                                               AVVideoMaxKeyFrameIntervalKey: fps * 2]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RenderFailure("The installed H.264 encoder does not support these dimensions.")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let attributes: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                                        kCVPixelBufferMetalCompatibilityKey as String: true,
                                        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(input) else { throw RenderFailure("Cannot add the MP4 video track.") }
        writer.add(input)
        let metadata = AVMutableMetadataItem()
        metadata.identifier = .commonIdentifierDescription
        metadata.value = "Palawan · seed \(scene.coast.seed) · \(start) s · \(quality.rawValue)" as NSString
        writer.metadata = [metadata]
        guard writer.startWriting() else { throw writer.error ?? RenderFailure("Could not start the video encoder.") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        var created: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &created) == kCVReturnSuccess,
              let cache = created, let pool = adaptor.pixelBufferPool else { throw RenderFailure("Could not allocate the video surface pool.") }
        let targets = try FrameTargets(device: device, width: width, height: height, tracesWater: scene.tracesWater, quality: quality)
        let count = duration * fps
        for index in 0..<count {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? RenderFailure("Video encoding stopped.") }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            try autoreleasepool {
                var newPixel: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &newPixel) == kCVReturnSuccess, let pixel = newPixel else {
                    throw RenderFailure("Could not get an encoder frame.")
                }
                var newTexture: CVMetalTexture?
                let usage = [kCVMetalTextureUsage: MTLTextureUsage.renderTarget.rawValue] as CFDictionary
                let result = CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixel, usage, Self.outputFormat, width, height, 0, &newTexture)
                guard result == kCVReturnSuccess, let texture = newTexture, let output = CVMetalTextureGetTexture(texture),
                      let command = queue.makeCommandBuffer() else { throw RenderFailure("Could not bind the video frame to Metal.") }
                let stamp = CMTime(value: Int64(index), timescale: Int32(fps))
                let timing = FrameTiming(start: start, elapsed: Double(index) / Double(fps), duration: Double(duration), cameraSpeed: cameraSpeed)
                try encode(scene, timing: timing, targets: targets, output: output, command: command)
                command.commit()
                withExtendedLifetime(texture) { command.waitUntilCompleted() }
                if let error = command.error { throw error }
                if index == 0 { firstFrame?(pixel) }
                guard adaptor.append(pixel, withPresentationTime: stamp) else { throw writer.error ?? RenderFailure("Could not encode frame \(index).") }
            }
            if (index + 1).isMultiple(of: fps) { progress(index + 1, count) }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: Int32(fps)))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RenderFailure("Could not finish the MP4.") }
        try file.publish()
    }
}
