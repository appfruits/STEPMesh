import CoreGraphics
import Foundation
import Metal
import RealityKit

/// Draws a model off screen into a picture, for Finder's icons.
@MainActor
enum Snapshot {
    enum Failure: Error {
        case noGraphics
        case noPicture
    }

    /// A square picture of the model, seen from the start angle, on a clear background.
    static func picture(of scene: ModelScene, size: Int) async throws -> CGImage {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.noGraphics }
        let size = max(16, min(size, 2048))

        let model = try scene.makeEntity()
        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = Look.fieldOfView
        camera.camera.near = 0.01
        camera.camera.far = 100
        camera.transform = Look.cameraTransform(yaw: Look.startYaw, pitch: Look.startPitch, distance: scene.startDistance)

        let renderer = try RealityRenderer()
        renderer.entities.append(contentsOf: [model, camera, Look.keyLight()])
        renderer.activeCamera = camera
        renderer.lighting.resource = try Look.environment()
        renderer.lighting.intensityExponent = 0.4
        renderer.cameraSettings.colorBackground = .color(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0))
        renderer.cameraSettings.antialiasing = .multisample4X

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: size, height: size, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw Failure.noGraphics }
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            do {
                try renderer.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in continuation.resume() })
            } catch {
                continuation.resume(throwing: error)
            }
        }
        return try image(from: texture)
    }

    /// Copies a BGRA texture into a picture.
    private static func image(from texture: any MTLTexture) throws -> CGImage {
        let width = texture.width, height = texture.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        else { throw Failure.noPicture }
        return image
    }
}
