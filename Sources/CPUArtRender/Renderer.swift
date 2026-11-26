import CPUArtMetrics
import CPUArtSignals
import Foundation
import Metal

public enum RendererError: Error, CustomStringConvertible {
    case noDevice
    case resource(String)

    public var description: String {
        switch self {
        case .noDevice: "no Metal device available"
        case .resource(let what): "could not create \(what)"
        }
    }
}

/// Draws one SignalFrame per call. Each frame:
///   1. compute: move particles
///   2. canvas (HDR, persistent): fade a little, then add links, core strands, particles
///   3. bloom: downsample the canvas to half size, then a separable Gaussian blur
///   4. composite: tone-map canvas + bloom into the target
public final class Renderer {
    public struct Configuration: Sendable {
        public var strandsPerCore = 5
        public var segments = 640
        public var maxParticles = 65_536
        public var lineWidthPixels: Float = 1.6
        public var exposure: Float = 1.3

        public init() {}
    }

    public let device: MTLDevice
    public let configuration: Configuration

    private let canvasFormat = MTLPixelFormat.rgba16Float
    private let fadePipeline: MTLRenderPipelineState
    private let strandPipeline: MTLRenderPipelineState
    private let linkPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let downsamplePipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState
    private let updatePipeline: MTLComputePipelineState
    private let particles: MTLBuffer
    private let sampler: MTLSamplerState

    private let layout: CoreLayout
    private let pairs: [SIMD2<UInt32>]
    private var canvas: MTLTexture?
    private var bloomSmall: MTLTexture?
    private var bloomTemp: MTLTexture?
    private var bloomBlurred: MTLTexture?
    private var canvasNeedsClear = true
    private var phases: [Double]
    private var seed: UInt64?
    private var drift = 0.0

    public init(device: MTLDevice, outputPixelFormat: MTLPixelFormat, topology: CPUTopology,
                configuration: Configuration = Configuration()) throws {
        self.device = device
        self.configuration = configuration
        layout = CoreLayout(topology: topology)
        phases = Array(repeating: 0, count: topology.cores.count)

        let n = topology.cores.count
        var pairs: [SIMD2<UInt32>] = []
        for i in 0..<n {
            for j in (i + 1)..<n { pairs.append(SIMD2(UInt32(i), UInt32(j))) }
        }
        self.pairs = pairs

        let library = try device.makeLibrary(source: shaderSource, options: nil)
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw RendererError.resource("shader function \(name)") }
            return function
        }
        func pipeline(_ vertex: String, _ fragment: String, format: MTLPixelFormat,
                      blending: ((MTLRenderPipelineColorAttachmentDescriptor) -> Void)?) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try function(vertex)
            descriptor.fragmentFunction = try function(fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            blending?(descriptor.colorAttachments[0])
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        let additive: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { attachment in
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
        }
        let darken: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { attachment in
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .sourceAlpha
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .zero
            attachment.destinationAlphaBlendFactor = .one
        }

        fadePipeline = try pipeline("fullscreenVertex", "fadeFragment", format: canvasFormat, blending: darken)
        strandPipeline = try pipeline("strandVertex", "lineFragment", format: canvasFormat, blending: additive)
        linkPipeline = try pipeline("linkVertex", "lineFragment", format: canvasFormat, blending: additive)
        particlePipeline = try pipeline("particleVertex", "particleFragment", format: canvasFormat, blending: additive)
        compositePipeline = try pipeline("fullscreenVertex", "compositeFragment", format: outputPixelFormat, blending: nil)
        downsamplePipeline = try pipeline("fullscreenVertex", "downsampleFragment", format: canvasFormat, blending: nil)
        blurPipeline = try pipeline("fullscreenVertex", "blurFragment", format: canvasFormat, blending: nil)
        updatePipeline = try device.makeComputePipelineState(function: try function("updateParticles"))

        // 32 bytes per particle, matching `struct Particle`. Zeroed = "expired", so all respawn on the first frame.
        guard let particles = device.makeBuffer(length: max(configuration.maxParticles, 1) * 32, options: .storageModePrivate) else {
            throw RendererError.resource("particle buffer")
        }
        self.particles = particles

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw RendererError.resource("sampler")
        }
        self.sampler = sampler
    }

    /// Resting vertical position of a core's strands, in clip space (-1 bottom … 1 top).
    public func baseY(ofCore core: Int) -> Float {
        layout.baseY[core]
    }

    /// Encodes everything for one frame into `commandBuffer`, ending with a draw into `target`.
    public func encode(frame: SignalFrame, target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        guard prepareTextures(width: target.width, height: target.height),
              let canvas, let bloomSmall, let bloomTemp, let bloomBlurred
        else { return }

        advancePhases(frame)
        var globals = makeGlobals(frame, width: target.width, height: target.height)
        let cores = packCores(frame, layout: layout, phases: phases)
        // setBytes refuses empty data; a single-core machine has no links.
        let links = frame.links.isEmpty ? [Float(0)] : frame.links
        let pairs = self.pairs.isEmpty ? [SIMD2<UInt32>(0, 0)] : self.pairs

        // 1. particles
        if configuration.maxParticles > 0, let compute = commandBuffer.makeComputeCommandEncoder() {
            compute.setComputePipelineState(updatePipeline)
            compute.setBuffer(particles, offset: 0, index: 0)
            compute.setBytes(&globals, length: MemoryLayout<GlobalUniforms>.stride, index: 1)
            cores.withUnsafeBytes { compute.setBytes($0.baseAddress!, length: $0.count, index: 2) }
            let width = min(updatePipeline.maxTotalThreadsPerThreadgroup, 256)
            compute.dispatchThreads(MTLSize(width: configuration.maxParticles, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
            compute.endEncoding()
        }

        // 2. canvas
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = canvas
        pass.colorAttachments[0].loadAction = canvasNeedsClear ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        canvasNeedsClear = false
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.setRenderPipelineState(fadePipeline)
            encoder.setFragmentBytes(&globals, length: MemoryLayout<GlobalUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            encoder.setVertexBytes(&globals, length: MemoryLayout<GlobalUniforms>.stride, index: 0)
            cores.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }

            if !self.pairs.isEmpty {
                encoder.setRenderPipelineState(linkPipeline)
                links.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
                pairs.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 128, instanceCount: self.pairs.count)
            }

            encoder.setRenderPipelineState(strandPipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: configuration.segments * 2,
                                   instanceCount: frame.cores.count * configuration.strandsPerCore)

            if configuration.maxParticles > 0 {
                encoder.setRenderPipelineState(particlePipeline)
                encoder.setVertexBuffer(particles, offset: 0, index: 2)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: configuration.maxParticles)
            }
            encoder.endEncoding()
        }

        // 3. bloom. Hand-written passes into textures allocated once: MPS's blur
        //    allocated temporary textures every frame and was 40 % of our CPU time.
        fullscreenPass(commandBuffer, pipeline: downsamplePipeline, source: canvas, target: bloomSmall, direction: nil)
        fullscreenPass(commandBuffer, pipeline: blurPipeline, source: bloomSmall, target: bloomTemp, direction: SIMD2(1, 0))
        fullscreenPass(commandBuffer, pipeline: blurPipeline, source: bloomTemp, target: bloomBlurred, direction: SIMD2(0, 1))

        // 4. composite
        let output = MTLRenderPassDescriptor()
        output.colorAttachments[0].texture = target
        output.colorAttachments[0].loadAction = .dontCare
        output.colorAttachments[0].storeAction = .store
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: output) {
            encoder.setRenderPipelineState(compositePipeline)
            encoder.setFragmentTexture(canvas, index: 0)
            encoder.setFragmentTexture(bloomBlurred, index: 1)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.setFragmentBytes(&globals, length: MemoryLayout<GlobalUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
    }

    private func fullscreenPass(_ commandBuffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState,
                                source: MTLTexture, target: MTLTexture, direction: SIMD2<Float>?) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        if var direction { encoder.setFragmentBytes(&direction, length: MemoryLayout<SIMD2<Float>>.stride, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Phases are integrated here (not computed as time × speed) so a change
    /// in frequency changes the speed smoothly instead of jumping the curve.
    private func advancePhases(_ frame: SignalFrame) {
        if seed != frame.seed {
            seed = frame.seed
            // Starting phases come from the session seed: same activity, different composition.
            phases = phases.indices.map { index in
                var x = frame.seed &+ UInt64(index) &* 0x9e37_79b9_7f4a_7c15
                x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
                x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
                return Double(x >> 11) / Double(1 << 53) * 2 * .pi
            }
        }
        for (index, core) in frame.cores.enumerated() where index < phases.count {
            let speed = 0.15 + 0.6 * Double(core.frequency)
            phases[index] = (phases[index] + frame.dt * speed).truncatingRemainder(dividingBy: 2 * .pi)
        }
        drift = (drift + frame.dt * 0.13).truncatingRemainder(dividingBy: 2 * .pi)
    }

    private func makeGlobals(_ frame: SignalFrame, width: Int, height: Int) -> GlobalUniforms {
        // Trails last longer when the machine has been busy: denser image under load, quick clearing at idle.
        let trailHalfLife = 0.05 + 0.2 * Double(frame.energy) + 0.06 * min(Double(frame.loadPerCore), 1)
        let fade = frame.dt > 0 ? 1 - exp(-M_LN2 * frame.dt / trailHalfLife) : 0
        let memory = frame.availability.memory ? Double(frame.memoryUsed) : 0.5
        let activeShare = 0.1 + 0.6 * pow(memory, 1.5)

        var g = GlobalUniforms()
        g.time = Float(frame.time.truncatingRemainder(dividingBy: 1000))
        g.dt = Float(frame.dt)
        g.aspect = Float(width) / Float(max(height, 1))
        g.pixelSize = 2 / Float(max(height, 1))
        g.totalLoad = frame.totalLoad
        g.energy = frame.energy
        g.coherence = frame.coherence
        g.spike = frame.spike
        g.memoryUsed = frame.memoryUsed
        g.memoryTraffic = frame.memoryTraffic
        g.loadPerCore = frame.loadPerCore
        g.thermal = frame.thermal
        g.contextSwitches = frame.contextSwitches
        g.fade = Float(fade)
        g.deposit = Float(fade)
        g.lineWidth = configuration.lineWidthPixels * Float(height) / 1200 + 0.6
        g.exposure = configuration.exposure
        g.coreCount = UInt32(frame.cores.count)
        g.strands = UInt32(configuration.strandsPerCore)
        g.segments = UInt32(configuration.segments)
        g.particleCount = UInt32(configuration.maxParticles)
        g.activeParticles = UInt32(Double(configuration.maxParticles) * activeShare)
        g.linkCount = UInt32(pairs.count)
        g.seed = UInt32(truncatingIfNeeded: frame.seed ^ (frame.seed >> 32))
        g.drift = Float(drift)
        return g
    }

    private func prepareTextures(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        if let canvas, canvas.width == width, canvas.height == height { return true }

        func texture(_ w: Int, _ h: Int, usage: MTLTextureUsage) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: canvasFormat, width: w, height: h, mipmapped: false
            )
            descriptor.usage = usage
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        canvas = texture(width, height, usage: [.renderTarget, .shaderRead])
        let halfWidth = max(width / 2, 1), halfHeight = max(height / 2, 1)
        bloomSmall = texture(halfWidth, halfHeight, usage: [.renderTarget, .shaderRead])
        bloomTemp = texture(halfWidth, halfHeight, usage: [.renderTarget, .shaderRead])
        bloomBlurred = texture(halfWidth, halfHeight, usage: [.renderTarget, .shaderRead])
        canvasNeedsClear = true
        return canvas != nil && bloomSmall != nil && bloomTemp != nil && bloomBlurred != nil
    }
}
