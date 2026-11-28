import CoastCore
import Metal

struct RayScene {
    let geometry: MTLAccelerationStructure
    let irradiance: MTLBuffer

    init(device: MTLDevice, command: MTLCommandBuffer, kernel: MTLComputePipelineState,
         vertices: MTLBuffer, indices: MTLBuffer, vertexCount: Int, indexCount: Int,
         sun: V3, foliage: MTLTexture, tree: MTLTexture, sky: Daylight) throws {
        let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
        triangles.vertexBuffer = vertices
        triangles.vertexFormat = .float3
        triangles.vertexStride = MemoryLayout<CoastVertex>.stride
        triangles.indexBuffer = indices
        triangles.indexType = .uint32
        triangles.triangleCount = indexCount / 3
        triangles.opaque = true
        let desc = MTLPrimitiveAccelerationStructureDescriptor()
        desc.geometryDescriptors = [triangles]
        let sizes = device.accelerationStructureSizes(descriptor: desc)
        guard let geometry = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let scratch = device.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate),
              let irradiance = device.makeBuffer(length: vertexCount * MemoryLayout<SIMD4<UInt16>>.stride, options: .storageModePrivate),
              let build = command.makeAccelerationStructureCommandEncoder() else {
            throw RenderFailure("Metal could not allocate the coastal ray-tracing scene.")
        }
        self.geometry = geometry
        self.irradiance = irradiance
        geometry.label = "Coastal triangle acceleration structure"
        irradiance.label = "Diffuse sky visibility and bounced radiance"
        build.build(accelerationStructure: geometry, descriptor: desc, scratchBuffer: scratch, scratchBufferOffset: 0)
        build.endEncoding()
        guard let bake = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not start the diffuse transport bake.") }
        bake.label = "Integrate indirect light over the surface hemisphere"
        bake.setComputePipelineState(kernel)
        bake.setBuffer(vertices, offset: 0, index: 0)
        bake.setBuffer(indices, offset: 0, index: 1)
        bake.setBuffer(irradiance, offset: 0, index: 2)
        bake.setAccelerationStructure(geometry, bufferIndex: 3)
        var count = UInt32(vertexCount), light = V4(sun, 0)
        bake.setBytes(&count, length: MemoryLayout<UInt32>.size, index: 4)
        bake.setBytes(&light, length: MemoryLayout<V4>.size, index: 5)
        var photographedSun = sky.sun
        bake.setBytes(&photographedSun, length: MemoryLayout<V2>.size, index: 6)
        bake.setTexture(foliage, index: 0)
        bake.setTexture(sky.texture, index: 1)
        bake.setTexture(tree, index: 2)
        bake.dispatchThreadgroups(MTLSize(width: (vertexCount + 63) / 64, height: 1, depth: 1),
                                  threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        bake.endEncoding()
    }
}
