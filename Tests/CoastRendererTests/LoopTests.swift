import CoastCore
import Metal
import XCTest
@testable import CoastRenderer

final class LoopTests: XCTestCase {
    func testLoopCameraSpeedPreservesWaterTimingAndWrapsAtTheOpeningFrame() {
        let start = 24.0, duration = 12.0
        let regular = FrameTiming(start: start, elapsed: 3, duration: duration)
        let fast = FrameTiming(start: start, elapsed: 3, duration: duration, cameraSpeed: 8)
        XCTAssertEqual(fast.camera - start, (regular.camera - start) * 8, accuracy: 1e-10)
        XCTAssertEqual(regular.wavePhase, fast.wavePhase)
        XCTAssertEqual(regular.motion, fast.motion)
        let wrapped = FrameTiming(start: start, elapsed: duration, duration: duration, cameraSpeed: 8)
        XCTAssertEqual(wrapped.camera, start)
    }

    func testDefaultWaterUsesRasterOnOlderAppleGPUs() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple1), !device.supportsFamily(.apple9) else {
            throw XCTSkip("Requires an Apple GPU that predates hardware ray tracing.")
        }
        let coast = Coastline(seed: 7210)
        let engine = try MetalCoast(device: device, quality: .balanced)
        let scene = try engine.prepare(coast: coast, mesh: coast.makeMesh())
        XCTAssertFalse(scene.tracesWater)
    }

    func testLoopBoundaryMatchesTheCapturedFrameOnTheGPU() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Requires a Metal GPU.") }
        let coast = Coastline(seed: 7210)
        // Use single-sample coverage on the compatibility path for byte-for-byte comparisons.
        let quality: RenderQuality = device.supportsFamily(.apple9) ? .balanced : .low
        let engine = try MetalCoast(device: device, quality: quality)
        let scene = try engine.prepare(coast: coast, mesh: coast.makeMesh())
        let width = 128, height = 72, row = width * 4
        let targets = try FrameTargets(device: device, width: width, height: height, tracesWater: scene.tracesWater, quality: quality)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalCoast.outputFormat, width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        let out = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let readback = try XCTUnwrap(device.makeBuffer(length: row * height, options: .storageModeShared))
        func pixels(_ timing: FrameTiming) throws -> Data {
            let command = try XCTUnwrap(engine.queue.makeCommandBuffer())
            try engine.encode(scene, timing: timing, targets: targets, output: out, command: command)
            let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
            blit.copy(from: out, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(x: 0, y: 0, z: 0),
                      sourceSize: .init(width: width, height: height, depth: 1), to: readback,
                      destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: readback.length)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            return Data(bytes: readback.contents(), count: readback.length)
        }
        let start = 32.75, duration = 24.0
        let still = try pixels(FrameTiming(seconds: start))
        let first = try pixels(FrameTiming(start: start, elapsed: 0, duration: duration))
        let middle = try pixels(FrameTiming(start: start, elapsed: duration / 2, duration: duration))
        let wrapped = try pixels(FrameTiming(start: start, elapsed: duration, duration: duration))
        XCTAssertEqual(still, first)
        XCTAssertNotEqual(first, middle)
        XCTAssertEqual(first, wrapped)
    }
}
