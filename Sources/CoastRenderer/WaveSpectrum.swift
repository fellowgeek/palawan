import Accelerate
import CoastCore
import Metal

struct WaveKernels {
    let seed, rows, columns: MTLComputePipelineState

    init(device: MTLDevice, library: MTLLibrary) throws {
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw RenderFailure("Missing water kernel \(name).") }
            return try device.makeComputePipelineState(function: function)
        }
        seed = try kernel("seedWaveSpectrum")
        rows = try kernel("transformWaveRows")
        columns = try kernel("transformWaveColumns")
    }
}

/// Three periodically tiled wind spectra. Each transformed texel holds height and both analytic slopes.
final class WaveSpectrum {
    let surface: MTLTexture
    let exposure: MTLTexture
    private let spectrum, intermediate: MTLBuffer
    private var lastPhase: V4?
    private static let side = 256, cascades = 3

    init(device: MTLDevice, command: MTLCommandBuffer, kernels: WaveKernels, coast: Coastline) throws {
        let side = Self.side, size = side * side * Self.cascades * MemoryLayout<V4>.stride
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: side, height: side, mipmapped: true)
        desc.textureType = .type2DArray
        desc.arrayLength = Self.cascades
        desc.storageMode = .private
        desc.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: desc),
              let spectrum = device.makeBuffer(length: size, options: .storageModePrivate),
              let intermediate = device.makeBuffer(length: size, options: .storageModePrivate),
              let encoder = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not allocate the coastal wave spectrum.") }
        let mapSide = WindExposure.side
        let map = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: mapSide, height: mapSide, mipmapped: false)
        map.usage = .shaderRead
        guard let exposure = device.makeTexture(descriptor: map) else { throw RenderFailure("Could not allocate wind exposure.") }
        self.exposure = exposure
        exposure.label = "Wind shelter from the windward islands"
        var samples = coast.makeWindExposure().samples
        let componentsPerRow = mapSide * 4
        let packedRowBytes = componentsPerRow * MemoryLayout<UInt16>.stride
        var packed = [UInt16](repeating: 0, count: componentsPerRow * mapSide)
        try samples.withUnsafeMutableBytes { source in
            try packed.withUnsafeMutableBytes { destination in
                var floats = vImage_Buffer(data: source.baseAddress, height: vImagePixelCount(mapSide),
                                           width: vImagePixelCount(componentsPerRow), rowBytes: mapSide * MemoryLayout<V4>.stride)
                var halves = vImage_Buffer(data: destination.baseAddress, height: floats.height,
                                           width: floats.width, rowBytes: packedRowBytes)
                guard vImageConvert_PlanarFtoPlanar16F(&floats, &halves, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                    throw RenderFailure("Could not format the wind exposure texture.")
                }
                exposure.replace(region: MTLRegionMake2D(0, 0, mapSide, mapSide), mipmapLevel: 0,
                                 withBytes: halves.data, bytesPerRow: packedRowBytes)
            }
        }
        self.surface = texture
        self.spectrum = spectrum
        self.intermediate = intermediate
        surface.label = "Wind-wave height and slopes"
        encoder.setComputePipelineState(kernels.seed)
        var seed = coast.shaderSeed, wind = coast.wind
        var waveVector = -coast.windDirection
        encoder.setBytes(&seed, length: MemoryLayout<UInt32>.size, index: 0)
        encoder.setBytes(&wind, length: MemoryLayout<Float>.size, index: 1)
        encoder.setBuffer(spectrum, offset: 0, index: 2)
        encoder.setBytes(&waveVector, length: MemoryLayout<V2>.stride, index: 3)
        encoder.dispatchThreadgroups(MTLSize(width: side / 8, height: side / 8, depth: Self.cascades),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
    }

    func update(phase: V4, command: MTLCommandBuffer, kernels: WaveKernels) throws {
        guard phase != lastPhase else { return }
        var time = phase
        let groups = MTLSize(width: Self.side, height: Self.cascades, depth: 1)
        let groupSize = MTLSize(width: Self.side, height: 1, depth: 1)
        guard let rows = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not transform the wave rows.") }
        rows.setComputePipelineState(kernels.rows)
        rows.setBytes(&time, length: MemoryLayout<V4>.stride, index: 0)
        rows.setBuffer(spectrum, offset: 0, index: 1)
        rows.setBuffer(intermediate, offset: 0, index: 2)
        rows.dispatchThreadgroups(groups, threadsPerThreadgroup: groupSize)
        rows.endEncoding()
        guard let columns = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not transform the wave columns.") }
        columns.setComputePipelineState(kernels.columns)
        columns.setBuffer(intermediate, offset: 0, index: 0)
        columns.setTexture(surface, index: 0)
        columns.dispatchThreadgroups(groups, threadsPerThreadgroup: groupSize)
        columns.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { throw RenderFailure("Could not filter distant waves.") }
        blit.generateMipmaps(for: surface)
        blit.endEncoding()
        lastPhase = phase
    }
}
