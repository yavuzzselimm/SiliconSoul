import CoreGraphics
import CPUArtMetrics
import CPUArtSignals
import Foundation
import ImageIO
import Metal

/// Renders into a texture instead of a window: used for PNG snapshots and tests.
public final class OffscreenRenderer {
    public let renderer: Renderer
    public let width: Int
    public let height: Int

    private let queue: MTLCommandQueue
    private let target: MTLTexture

    public init(topology: CPUTopology, width: Int, height: Int,
                configuration: Renderer.Configuration = Renderer.Configuration()) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw RendererError.noDevice }
        guard let queue = device.makeCommandQueue() else { throw RendererError.resource("command queue") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let target = device.makeTexture(descriptor: descriptor) else {
            throw RendererError.resource("offscreen target")
        }
        self.queue = queue
        self.target = target
        self.width = width
        self.height = height
        renderer = try Renderer(device: device, outputPixelFormat: .bgra8Unorm_srgb,
                                topology: topology, configuration: configuration)
    }

    /// Renders one frame and waits for the GPU to finish.
    public func render(_ frame: SignalFrame) {
        guard let commandBuffer = queue.makeCommandBuffer() else { return }
        renderer.encode(frame: frame, target: target, commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    /// BGRA bytes of the last rendered frame (sRGB encoded).
    public func pixels() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4,
                        from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    /// Mean brightness of the last frame, 0…1.
    public func meanBrightness() -> Double {
        meanBrightness(rows: 0..<height)
    }

    /// Mean brightness of a horizontal band of pixel rows (row 0 is the top), 0…1.
    public func meanBrightness(rows: Range<Int>) -> Double {
        let rows = rows.clamped(to: 0..<height)
        guard !rows.isEmpty else { return 0 }
        let bytes = pixels()
        var sum = 0.0
        for row in rows {
            for index in stride(from: row * width * 4, to: (row + 1) * width * 4, by: 4) {
                sum += (Double(bytes[index]) + Double(bytes[index + 1]) + Double(bytes[index + 2])) / 3
            }
        }
        return sum / Double(width * rows.count) / 255
    }

    /// Pixel rows covering the given cores' strands (from their resting positions).
    public func rows(forCores cores: [Int]) -> Range<Int> {
        let ys = cores.map { renderer.baseY(ofCore: $0) }
        guard let top = ys.max(), let bottom = ys.min() else { return 0..<0 }
        func row(_ y: Float) -> Int { Int((1 - Double(y)) / 2 * Double(height)) }
        return max(0, row(top + 0.05))..<min(height, row(bottom - 0.05))
    }

    public func writePNG(to url: URL) throws {
        var bytes = pixels()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ),
              let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { throw RendererError.resource("PNG at \(url.path)") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RendererError.resource("PNG at \(url.path)") }
    }
}
