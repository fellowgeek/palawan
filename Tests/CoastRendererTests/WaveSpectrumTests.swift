import Accelerate
import Metal
import XCTest
@testable import CoastRenderer

final class WaveSpectrumTests: XCTestCase {
    func testInverseTransformReconstructsKnownWaveHeightAndBothSlopes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("This test exercises a Metal GPU.") }
        let library = try MetalCoast.shaderLibrary(device: device)
        let kernels = try WaveKernels(device: device, library: library)
        let side = 256, length = side * side, byteCount = length * MemoryLayout<SIMD4<Float>>.stride
        let input = try XCTUnwrap(device.makeBuffer(length: byteCount, options: .storageModeShared))
        memset(input.contents(), 0, byteCount)
        let bins = input.contents().bindMemory(to: SIMD4<Float>.self, capacity: length)
        bins[3 + 5 * side] = SIMD4(0.5, 0, 0, 0)
        bins[(side-3) + (side-5)*side] = SIMD4(0, 0, 0.5, 0)
        let rows = try XCTUnwrap(device.makeBuffer(length: byteCount, options: .storageModePrivate))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: side, height: side, mipmapped: false)
        desc.textureType = .type2DArray
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let texture = try XCTUnwrap(device.makeTexture(descriptor: desc))
        let queue = try XCTUnwrap(device.makeCommandQueue()), command = try XCTUnwrap(queue.makeCommandBuffer())
        let groups = MTLSize(width: side, height: 1, depth: 1)
        let rowPass = try XCTUnwrap(command.makeComputeCommandEncoder())
        var time = SIMD4<Float>.zero
        rowPass.setComputePipelineState(kernels.rows)
        rowPass.setBytes(&time, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        rowPass.setBuffer(input, offset: 0, index: 1)
        rowPass.setBuffer(rows, offset: 0, index: 2)
        rowPass.dispatchThreadgroups(groups, threadsPerThreadgroup: groups)
        rowPass.endEncoding()
        let columnPass = try XCTUnwrap(command.makeComputeCommandEncoder())
        columnPass.setComputePipelineState(kernels.columns)
        columnPass.setBuffer(rows, offset: 0, index: 0)
        columnPass.setTexture(texture, index: 0)
        columnPass.dispatchThreadgroups(groups, threadsPerThreadgroup: groups)
        columnPass.endEncoding()
        let element = MemoryLayout<SIMD4<UInt16>>.stride
        let output = try XCTUnwrap(device.makeBuffer(length: length * element, options: .storageModeShared))
        let copy = try XCTUnwrap(command.makeBlitCommandEncoder())
        copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(x: 0, y: 0, z: 0),
                  sourceSize: .init(width: side, height: side, depth: 1), to: output, destinationOffset: 0,
                  destinationBytesPerRow: side * element, destinationBytesPerImage: length * element)
        copy.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        var field = [SIMD4<Float>](repeating: .zero, count: length)
        field.withUnsafeMutableBytes { bytes in
            var packed = vImage_Buffer(data: output.contents(), height: vImagePixelCount(side),
                                       width: vImagePixelCount(side * 4), rowBytes: side * element)
            var floats = vImage_Buffer(data: bytes.baseAddress, height: packed.height,
                                       width: packed.width, rowBytes: side * MemoryLayout<SIMD4<Float>>.stride)
            let status = vImageConvert_Planar16FtoPlanarF(&packed, &floats, vImage_Flags(kvImageNoFlags))
            XCTAssertEqual(status, kvImageNoError)
        }
        for (x, z) in [(0,0), (4,12), (21,15), (123,197)] {
            let phase = 2 * Float.pi * Float(3*x + 5*z) / Float(side)
            let result = field[x + z*side]
            XCTAssertEqual(result.x, cos(phase), accuracy: 0.0015)
            XCTAssertEqual(result.y, -sin(phase) * 6 * .pi / 35, accuracy: 0.0015)
            XCTAssertEqual(result.z, -sin(phase) * 10 * .pi / 35, accuracy: 0.0015)
        }
    }
}
