import CoastCore
import Foundation
import Metal
import MetalKit
import simd

public struct RenderFailure: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

private struct Frame {
    var vp: simd_float4x4
    var inverseVP: simd_float4x4
    var lightVP: simd_float4x4
    var eyeTime: V4
    var sunClarity: V4
    var weather: V4
    var daylight: V4
    var windDomain = V4(WindExposure.centre.x, WindExposure.centre.y, 1 / WindExposure.span, 0)

    init(_ coast: Coastline, timing: FrameTiming, aspect: Float, skySun: V2, indirect: Bool = false) {
        daylight = V4(skySun.x, skySun.y, indirect ? 1 : 0, 0)
        let camera = coast.camera(at: timing.camera, aspect: aspect)
        let right = simd_normalize(simd_cross(camera.target - camera.eye, V3(0, 1, 0)))
        let offset = right * timing.lateralOffset
        let view = lookAt(camera.eye + offset, camera.target + offset * 0.15)
        vp = perspective(fov: camera.fov, aspect: aspect, near: 0.25, far: 2600) * view
        inverseVP = vp.inverse
        lightVP = sunProjection(direction: coast.sun(at: floor(timing.lighting / 8) * 8))
        eyeTime = V4(camera.eye + offset, Float(timing.motion))
        sunClarity = V4(coast.sun(at: timing.lighting), coast.clarity)
        weather = V4(coast.wind, coast.cloudCover, Float(coast.shaderSeed % 1009) / 137, 0)
    }

    var reflected: Frame {
        var result = self
        let flipY = simd_float4x4(diagonal: V4(1, -1, 1, 1))
        result.vp = vp * flipY
        result.inverseVP = flipY * inverseVP
        result.eyeTime.y = -eyeTime.y
        result.weather.w = 1
        return result
    }
}

public final class RenderedCoast {
    public let coast: Coastline
    fileprivate let vertices: MTLBuffer, indices: MTLBuffer
    fileprivate let indexCount: Int
    fileprivate let noise: MTLTexture, clouds: MTLTexture, shadow: MTLTexture
    fileprivate let bed: MTLTexture, bedDepth: MTLTexture
    fileprivate let waves: WaveSpectrum
    fileprivate let rays: RayScene?
    public var tracesWater: Bool { rays != nil }
    fileprivate var shadowInterval: Double?

    fileprivate init(coast: Coastline, vertices: MTLBuffer, indices: MTLBuffer, count: Int,
                     noise: MTLTexture, clouds: MTLTexture, shadow: MTLTexture, bed: MTLTexture, bedDepth: MTLTexture, waves: WaveSpectrum, rays: RayScene?) {
        self.coast = coast
        self.vertices = vertices
        self.indices = indices
        indexCount = count
        self.noise = noise
        self.clouds = clouds
        self.shadow = shadow
        self.bed = bed
        self.bedDepth = bedDepth
        self.waves = waves
        self.rays = rays
    }
}

private func texture(_ device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat,
                     usage: MTLTextureUsage, label: String, samples: Int = 1, transient: Bool = false) throws -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    if samples > 1 {
        desc.textureType = .type2DMultisample
        desc.sampleCount = samples
    }
    desc.storageMode = transient && device.supportsFamily(.apple1) ? .memoryless : .private
    desc.usage = usage
    guard let result = device.makeTexture(descriptor: desc) else { throw RenderFailure("Metal could not allocate \(label) at \(width) × \(height).") }
    result.label = label
    return result
}

public final class FrameTargets {
    public let width: Int, height: Int
    fileprivate let opaque, depth, mirror, mirrorDepth: MTLTexture
    fileprivate let multisampledCoast: MTLTexture?
    fileprivate weak var backdropScene: RenderedCoast?
    fileprivate var backdropTime: Double?

    public init(device: MTLDevice, width: Int, height: Int, tracesWater: Bool = false, quality: RenderQuality = .high) throws {
        self.width = width
        self.height = height
        opaque = try texture(device, width: width, height: height, format: .rgba16Float, usage: [.renderTarget, .shaderRead], label: "Opaque radiance and distance")
        let samples = quality.coverageSamples(on: device)
        multisampledCoast = samples > 1 ? try texture(device, width: width, height: height, format: .rgba16Float,
                                                      usage: .renderTarget, label: "Coast coverage", samples: samples, transient: true) : nil
        depth = try texture(device, width: width, height: height, format: .depth32Float, usage: .renderTarget,
                            label: "Scene depth", samples: samples, transient: true)
        let rw = tracesWater ? 1 : max(1, width / 2), rh = tracesWater ? 1 : max(1, height / 2)
        mirror = try texture(device, width: rw, height: rh, format: .rgba16Float, usage: [.renderTarget, .shaderRead], label: "Planar reflection")
        mirrorDepth = try texture(device, width: rw, height: rh, format: .depth32Float, usage: .renderTarget, label: "Reflection depth")
    }
}

public final class MetalCoast {
    public static let outputFormat = MTLPixelFormat.bgra8Unorm_srgb
    public let device: MTLDevice
    public let quality: RenderQuality
    public let queue: MTLCommandQueue
    private let land, sky, antialiasedLand, antialiasedSky, ocean, shadow: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let noiseKernel, cloudKernel: MTLComputePipelineState
    private let waveKernels: WaveKernels
    private let traceKernel: MTLComputePipelineState?
    private let tracedOcean, tracedLand: MTLRenderPipelineState?
    private let cliff, broadleaf, reef: MTLTexture
    private let daylight: Daylight
    private let scanMaps, jointMaps: [MTLTexture]
    private let tree: MTLTexture

    static func shaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        if let url = Bundle.module.url(forResource: "Coast", withExtension: "metallib") {
            return try device.makeLibrary(URL: url)
        }
        let bundle = Bundle.module
        guard let source = bundle.url(forResource: "Coast", withExtension: "metal") else {
            throw RenderFailure("The bundled coastal shader is missing.")
        }
        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        return try device.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: options)
    }

    public static func supportsCoastRayTracing(on device: MTLDevice) -> Bool {
        device.supportsFamily(.apple9) && device.supportsRaytracing && device.supportsRaytracingFromRender
    }

    public init(device: MTLDevice, enableRayTracing: Bool = true, quality: RenderQuality = .high) throws {
        self.quality = quality
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw RenderFailure("Could not create a Metal command queue.") }
        self.queue = queue
        let loader = MTKTextureLoader(device: device)
        func resource(_ name: String, _ ext: String) throws -> URL {
            let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Materials")
            guard let url else { throw RenderFailure("The bundled \(name) material is missing.") }
            return url
        }
        func material(_ name: String, _ ext: String = "jpg", sRGB: Bool = true) throws -> MTLTexture {
            try loader.newTexture(URL: resource(name, ext), options: [.SRGB: sRGB, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft])
        }
        cliff = try material("CliffColor")
        broadleaf = try material("Broadleaf", "png")
        reef = try material("Reef")
        daylight = try Daylight(url: resource("Daylight", "sky"), device: device, queue: queue)
        tree = try material("IslandTree", "png")
        scanMaps = try [material("CliffNormal", sRGB: false), material("CliffARM", sRGB: false),
                        material("ShoreColor"), material("ShoreNormal", sRGB: false),
                        material("SandColor"), material("SandNormal", sRGB: false), tree,
                        material("IslandTreeNormals", "png", sRGB: false), material("OutcropColor"), material("OutcropNormal", sRGB: false)]
        jointMaps = try [material("JointColor"), material("JointDetail", "png", sRGB: false),
                         material("FluteDetail", "png", sRGB: false)]
        let library = try Self.shaderLibrary(device: device)
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw RenderFailure("Missing Metal function \(name).") }
            return f
        }
        func pipeline(_ name: String, vertex: String, fragment: String?, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int = 1) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.label = name
            desc.rasterSampleCount = samples
            desc.vertexFunction = try function(vertex)
            if let fragment { desc.fragmentFunction = try function(fragment) }
            desc.colorAttachments[0].pixelFormat = color
            desc.depthAttachmentPixelFormat = depth
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        land = try pipeline("Coastal geometry", vertex: "landVertex", fragment: "landFragment", color: .rgba16Float, depth: .depth32Float)
        sky = try pipeline("Daylight sky", vertex: "screenVertex", fragment: "skyFragment", color: .rgba16Float, depth: .depth32Float)
        let samples = quality.coverageSamples(on: device)
        antialiasedLand = samples == 1 ? land : try pipeline("Coast coverage", vertex: "landVertex", fragment: "landFragment",
                                                              color: .rgba16Float, depth: .depth32Float, samples: samples)
        antialiasedSky = samples == 1 ? sky : try pipeline("Sky behind foliage", vertex: "screenVertex", fragment: "skyFragment",
                                                           color: .rgba16Float, depth: .depth32Float, samples: samples)
        ocean = try pipeline("Ocean optics", vertex: "screenVertex", fragment: "oceanFragment", color: Self.outputFormat, depth: .invalid)
        shadow = try pipeline("Sun visibility", vertex: "shadowVertex", fragment: "shadowCutout", color: .invalid, depth: .depth32Float)
        waveKernels = try WaveKernels(device: device, library: library)
        noiseKernel = try device.makeComputePipelineState(function: function("seedNoise"))
        cloudKernel = try device.makeComputePipelineState(function: function("bakeClouds"))
        // Older Apple GPUs expose the ray-tracing API through software traversal.
        // The coast's ray workload requires the hardware acceleration introduced in Apple GPU family 9.
        if quality != .low && enableRayTracing && Self.supportsCoastRayTracing(on: device) {
            traceKernel = try device.makeComputePipelineState(function: function("bakeIrradiance"))
            tracedLand = try pipeline("Indirectly lit coast", vertex: "litLandVertex", fragment: "landFragment", color: .rgba16Float, depth: .depth32Float, samples: samples)
            tracedOcean = try pipeline("Dielectric water rays", vertex: "screenVertex", fragment: "tracedWaterFragment", color: Self.outputFormat, depth: .invalid)
        } else {
            traceKernel = nil
            tracedLand = nil
            tracedOcean = nil
        }
        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .less
        depthDesc.isDepthWriteEnabled = true
        guard let state = device.makeDepthStencilState(descriptor: depthDesc) else { throw RenderFailure("Could not configure the Metal depth test.") }
        depthState = state
    }

    public func prepare(coast: Coastline, mesh: CoastMesh) throws -> RenderedCoast {
        let vb = mesh.vertices.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        }
        let ib = mesh.indices.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        }
        guard let vb, let ib else { throw RenderFailure("Metal could not upload the coast geometry.") }
        vb.label = "Coast vertices"
        ib.label = "Coast triangles"
        let volume = MTLTextureDescriptor()
        volume.textureType = .type3D
        volume.pixelFormat = .rgba8Unorm
        volume.width = 64
        volume.height = 64
        volume.depth = 64
        volume.storageMode = .private
        volume.usage = [.shaderRead, .shaderWrite]
        guard let noise = device.makeTexture(descriptor: volume) else { throw RenderFailure("Could not allocate the procedural noise volume.") }
        noise.label = "Seeded material noise"
        let clouds = try texture(device, width: 1536, height: 384, format: .rg16Float, usage: [.shaderRead, .shaderWrite], label: "Cloud scattering")
        let shadows = try texture(device, width: quality.shadowSize, height: quality.shadowSize, format: .depth32Float, usage: [.renderTarget, .shaderRead], label: "Sun shadow map")
        let chartSize = traceKernel == nil ? 2048 : 1
        let bed = try texture(device, width: chartSize, height: chartSize, format: .rgba16Float, usage: [.renderTarget, .shaderRead], label: "Submerged radiance and elevation")
        let bedDepth = try texture(device, width: bed.width, height: bed.height, format: .depth32Float, usage: .renderTarget, label: "Seabed depth")
        guard let command = queue.makeCommandBuffer(), let gen = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not start procedural texture generation.") }
        command.label = "Generate seed textures"
        var seed = coast.shaderSeed
        gen.setComputePipelineState(noiseKernel)
        gen.setTexture(noise, index: 0)
        gen.setBytes(&seed, length: MemoryLayout<UInt32>.size, index: 0)
        gen.dispatchThreadgroups(MTLSize(width: 16, height: 16, depth: 16), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        gen.endEncoding()
        guard let bake = command.makeComputeCommandEncoder() else { throw RenderFailure("Could not start the sky bake.") }
        bake.setComputePipelineState(cloudKernel)
        bake.setTexture(noise, index: 0)
        bake.setTexture(clouds, index: 1)
        var frame = Frame(coast, timing: FrameTiming(seconds: 0), aspect: 1, skySun: daylight.sun)
        bake.setBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
        bake.dispatchThreadgroups(MTLSize(width: clouds.width / 8, height: clouds.height / 8, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        bake.endEncoding()
        let waves = try WaveSpectrum(device: device, command: command, kernels: waveKernels, coast: coast)
        let rays = try traceKernel.map { kernel in
            try RayScene(device: device, command: command, kernel: kernel, vertices: vb, indices: ib,
                         vertexCount: mesh.vertices.count, indexCount: mesh.indices.count, sun: coast.sun(at: 0), foliage: broadleaf, tree: tree, sky: daylight)
        }
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        return RenderedCoast(coast: coast, vertices: vb, indices: ib, count: mesh.indices.count, noise: noise, clouds: clouds,
                             shadow: shadows, bed: bed, bedDepth: bedDepth, waves: waves, rays: rays)
    }

    public func encode(_ scene: RenderedCoast, seconds: Double, cameraSeconds: Double? = nil, targets: FrameTargets,
                       output: MTLTexture, command: MTLCommandBuffer) throws {
        try encode(scene, timing: FrameTiming(seconds: seconds, cameraSeconds: cameraSeconds),
                   targets: targets, output: output, command: command)
    }

    /// The ambient camera moves on a ten-minute orbit. Sample its land and reflection
    /// together at 2 Hz and animate the waves against that same projection every frame.
    public func encodeAmbient(_ scene: RenderedCoast, seconds: Double, targets: FrameTargets,
                              output: MTLTexture, command: MTLCommandBuffer) throws {
        let backdropTime = floor(seconds * 2) / 2
        try encode(scene, timing: FrameTiming(seconds: seconds), targets: targets,
                   output: output, command: command, backdropTime: backdropTime)
    }

    func encode(_ scene: RenderedCoast, timing: FrameTiming, targets: FrameTargets,
                output: MTLTexture, command: MTLCommandBuffer, backdropTime: Double? = nil) throws {
        let backdrop = backdropTime.map { FrameTiming(seconds: $0) } ?? timing
        var frame = Frame(scene.coast, timing: backdrop, aspect: Float(targets.width) / Float(targets.height),
                          skySun: daylight.sun, indirect: scene.rays != nil)
        try scene.waves.update(phase: timing.wavePhase, command: command, kernels: waveKernels)
        let interval = floor(backdrop.lighting / 8)
        if scene.shadowInterval != interval {
            let desc = MTLRenderPassDescriptor()
            desc.depthAttachment.texture = scene.shadow
            desc.depthAttachment.loadAction = .clear
            desc.depthAttachment.storeAction = .store
            desc.depthAttachment.clearDepth = 1
            guard let encoder = command.makeRenderCommandEncoder(descriptor: desc) else { throw RenderFailure("Could not start the shadow pass.") }
            encoder.label = "Sun shadow"
            encoder.setRenderPipelineState(shadow)
            encoder.setDepthStencilState(depthState)
            encoder.setDepthBias(0.65, slopeScale: 1.0, clamp: 0.002)
            encoder.setFragmentTexture(broadleaf, index: 7)
            encoder.setFragmentTexture(tree, index: 16)
            drawMesh(encoder, scene, frame: &frame)
            encoder.endEncoding()
            if scene.rays == nil {
                var chart = frame
                // Orthographic chart spans 208 m. Increasing map V corresponds to world +Z.
                chart.vp = simd_float4x4(columns: (V4(1 / 104.0, 0, 0, 0), V4(0, 0, -0.01, 0),
                                                  V4(0, -1 / 104.0, 0, 0), V4(0, -10 / 104.0, 0.6, 1)))
                chart.weather.w = -1
                try drawLand(scene, frame: &chart, color: scene.bed, depth: scene.bedDepth, command: command)
            }
        }
        if backdropTime == nil || targets.backdropTime != backdropTime || targets.backdropScene !== scene {
            if scene.rays == nil {
                var reflected = frame.reflected
                try drawLand(scene, frame: &reflected, color: targets.mirror, depth: targets.mirrorDepth, command: command)
            }
            try drawLand(scene, frame: &frame, color: targets.opaque, depth: targets.depth,
                         multisample: targets.multisampledCoast, command: command)
        }
        frame.eyeTime.w = Float(timing.motion)
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = output
        desc.colorAttachments[0].loadAction = .dontCare
        desc.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: desc) else { throw RenderFailure("Could not start the water pass.") }
        encoder.label = "Refraction, scattering and reflection"
        if let rays = scene.rays, let tracedOcean {
            encoder.setRenderPipelineState(tracedOcean)
            encoder.setFragmentAccelerationStructure(rays.geometry, bufferIndex: 3)
            encoder.setFragmentBuffer(scene.vertices, offset: 0, index: 4)
            encoder.setFragmentBuffer(scene.indices, offset: 0, index: 5)
            encoder.setFragmentBuffer(rays.irradiance, offset: 0, index: 6)
            encoder.setFragmentTexture(cliff, index: 5)
            encoder.setFragmentTexture(broadleaf, index: 7)
            encoder.setFragmentTextures(scanMaps, range: 10..<20)
            encoder.setFragmentTextures(jointMaps, range: 22..<25)
        } else { encoder.setRenderPipelineState(ocean) }
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        encoder.setFragmentTextures([scene.noise, scene.shadow, scene.clouds, targets.opaque, targets.mirror], range: 0..<5)
        encoder.setFragmentTexture(daylight.texture, index: 9)
        encoder.setFragmentTexture(scene.waves.surface, index: 20)
        encoder.setFragmentTexture(scene.waves.exposure, index: 21)
        encoder.setFragmentTexture(scene.bed, index: 6)
        encoder.setFragmentTexture(reef, index: 8)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        targets.backdropScene = scene
        targets.backdropTime = backdropTime
        scene.shadowInterval = interval
    }

    private func drawLand(_ scene: RenderedCoast, frame: inout Frame, color: MTLTexture, depth: MTLTexture,
                          multisample: MTLTexture? = nil, command: MTLCommandBuffer) throws {
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = multisample ?? color
        desc.colorAttachments[0].resolveTexture = multisample == nil ? nil : color
        frame.daylight.w = Float(multisample?.sampleCount ?? 1)
        let chart = frame.weather.w < -0.5
        desc.colorAttachments[0].loadAction = chart ? .clear : .dontCare
        desc.colorAttachments[0].clearColor = MTLClearColorMake(0.48, 0.40, 0.25, 0.04)
        desc.colorAttachments[0].storeAction = multisample == nil ? .store : .multisampleResolve
        desc.depthAttachment.texture = depth
        desc.depthAttachment.loadAction = .clear
        desc.depthAttachment.storeAction = .dontCare
        desc.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: desc) else { throw RenderFailure("Could not render the coast.") }
        encoder.label = chart ? "Submerged terrain chart" : (frame.weather.w > 0.5 ? "Reflected shore" : "Opaque coast and seabed")
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        encoder.setFragmentTextures([scene.noise, scene.shadow, scene.clouds], range: 0..<3)
        encoder.setFragmentTexture(cliff, index: 5)
        encoder.setFragmentTexture(broadleaf, index: 7)
        encoder.setFragmentTexture(reef, index: 8)
        encoder.setFragmentTexture(daylight.texture, index: 9)
        encoder.setFragmentTextures(scanMaps, range: 10..<20)
        encoder.setFragmentTextures(jointMaps, range: 22..<25)
        if !chart {
            encoder.setRenderPipelineState(multisample == nil ? sky : antialiasedSky)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let rays = scene.rays, let tracedLand {
            encoder.setRenderPipelineState(tracedLand)
            encoder.setVertexBuffer(rays.irradiance, offset: 0, index: 2)
        } else { encoder.setRenderPipelineState(multisample == nil ? land : antialiasedLand) }
        encoder.setDepthStencilState(depthState)
        drawMesh(encoder, scene, frame: &frame)
        encoder.endEncoding()
    }

    private func drawMesh(_ encoder: MTLRenderCommandEncoder, _ scene: RenderedCoast, frame: inout Frame) {
        encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        encoder.setVertexBuffer(scene.vertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: scene.indexCount, indexType: .uint32, indexBuffer: scene.indices, indexBufferOffset: 0)
    }
}
