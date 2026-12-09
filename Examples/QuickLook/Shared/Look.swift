import AppKit
import CoreGraphics
import RealityKit
import STEPMesh
import simd

/// How models look: their materials, the light around them and where they are seen from.
enum Look {
    // MARK: Materials

    /// A material for a colour as STEP files give it. Files say nothing about the material, so
    /// it is guessed from the colour, in the way KiCad's models colour their parts: pins and
    /// leads a light, slightly warm grey, gold plating a muted yellow, moulded bodies near black.
    static func material(for colour: Colour?) -> PhysicallyBasedMaterial {
        let rgb = colour.map { SIMD3($0.red, $0.green, $0.blue) } ?? SIMD3(repeating: 0.7)
        let clamped = simd_clamp(rgb, .zero, SIMD3(repeating: 1))
        let brightest = clamped.max()
        let darkest = clamped.min()
        let saturation = brightest > 0 ? (brightest - darkest) / brightest : 0
        let opacity = colour?.alpha ?? 1

        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: NSColor(srgbRed: CGFloat(clamped.x), green: CGFloat(clamped.y), blue: CGFloat(clamped.z), alpha: 1))
        // Some files hold open shells, whose inside can show.
        material.faceCulling = .none

        if opacity < 0.7 {
            material.metallic = 0.0
            material.roughness = 0.05
            material.blending = .transparent(opacity: .init(floatLiteral: max(0.12, opacity)))
        } else if isGolden(clamped, saturation: saturation) {
            material.metallic = 1.0
            material.roughness = 0.28
        } else if saturation < 0.12 && brightest >= 0.62 && brightest <= 0.88 {
            // Tin: pins, leads, shields.
            material.metallic = 1.0
            material.roughness = 0.32
        } else if brightest < 0.22 && saturation < 0.4 {
            // Moulded epoxy: dull and dark.
            material.metallic = 0.0
            material.roughness = 0.62
        } else {
            material.metallic = 0.0
            material.roughness = 0.42
        }
        return material
    }

    /// The warm yellow of gold plating, and not the stronger yellows and oranges of plastic.
    private static func isGolden(_ c: SIMD3<Float>, saturation: Float) -> Bool {
        guard saturation > 0.25, saturation < 0.62, c.max() > 0.45, c.x >= c.y, c.y > c.z else { return false }
        let hue = 60 * (c.y - c.z) / (c.x - c.z)
        return hue > 25 && hue < 58
    }

    // MARK: Light

    /// A photo studio drawn as an equirectangular picture: a light ceiling, a darker floor and
    /// two soft boxes. Metal reflects it, so it has to have some structure.
    static func studioImage(width: Int = 512) -> CGImage? {
        let height = width / 2
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)

        // Row 0 of the picture is the top of the sky; CoreGraphics counts from the bottom.
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                CGColor(srgbRed: 0.20, green: 0.20, blue: 0.21, alpha: 1),  // floor
                CGColor(srgbRed: 0.42, green: 0.42, blue: 0.44, alpha: 1),  // horizon
                CGColor(srgbRed: 0.78, green: 0.79, blue: 0.80, alpha: 1),  // ceiling
            ] as CFArray,
            locations: [0, 0.5, 1]
        )!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [])

        // Soft boxes: one large above and to the left of the camera, one smaller to the right,
        // and a strip behind for a rim.
        func box(_ x: CGFloat, _ y: CGFloat, _ bw: CGFloat, _ bh: CGFloat, _ level: CGFloat) {
            context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
            context.fill(CGRect(x: x * w, y: y * h, width: bw * w, height: bh * h))
        }
        box(0.08, 0.66, 0.20, 0.20, 1.0)
        box(0.62, 0.58, 0.10, 0.16, 0.9)
        box(0.42, 0.70, 0.16, 0.06, 0.8)
        return context.makeImage()
    }

    @MainActor
    static func environment() throws -> EnvironmentResource {
        guard let image = studioImage() else { throw CocoaError(.featureUnsupported) }
        return try EnvironmentResource(equirectangular: image)
    }

    /// The key light, from above and in front, casting shadows inside the model.
    @MainActor
    static func keyLight() -> Entity {
        let light = DirectionalLight()
        light.light.intensity = 2_400
        light.shadow = DirectionalLightComponent.Shadow(maximumDistance: 4, depthBias: 2)
        light.look(at: .zero, from: SIMD3(-0.8, 2.2, 1.6), relativeTo: nil)
        return light
    }

    // MARK: Camera

    /// Field of view of the camera, vertical, in degrees.
    static let fieldOfView: Float = 30

    /// Where the camera stands, looking at the middle of the model with the horizon level.
    /// - Parameters:
    ///   - yaw: Turn around the vertical axis, in radians; 0 looks at the model's front.
    ///   - pitch: How far above the model the camera is, in radians.
    ///   - distance: How far from the middle.
    static func cameraTransform(yaw: Float, pitch: Float, distance: Float) -> Transform {
        let basis = cameraBasis(yaw: yaw, pitch: pitch)
        var transform = Transform(translation: -distance * basis.forward)
        // The camera looks along its -Z.
        transform.rotation = simd_quatf(simd_float3x3(columns: (basis.right, basis.up, -basis.forward)))
        return transform
    }

    /// How far from the middle the camera has to stand to see the whole box, with a margin.
    /// - Parameter halfSize: Half the size of the model's bounding box, which is centred on the origin.
    static func fittingDistance(halfSize: SIMD3<Float>, yaw: Float, pitch: Float, margin: Float = 1.08) -> Float {
        let basis = cameraBasis(yaw: yaw, pitch: pitch)
        let slope = tan(fieldOfView / 2 * .pi / 180) / margin
        var distance: Float = 0.01
        for corner in 0..<8 {
            let p = halfSize * SIMD3(corner & 1 == 0 ? -1 : 1, corner & 2 == 0 ? -1 : 1, corner & 4 == 0 ? -1 : 1)
            // A point at depth d in front of the camera is seen if it is within d·slope of the axis.
            let across = max(abs(simd_dot(p, basis.right)), abs(simd_dot(p, basis.up)))
            distance = max(distance, across / slope - simd_dot(p, basis.forward))
        }
        return distance
    }

    private static func cameraBasis(yaw: Float, pitch: Float) -> (forward: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>) {
        let forward = -SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        let up = simd_cross(right, forward)
        return (forward, right, up)
    }

    /// The angle models are first seen from: from the front, a little to the right and above.
    static let startYaw: Float = 0.6
    static let startPitch: Float = 0.5
}
