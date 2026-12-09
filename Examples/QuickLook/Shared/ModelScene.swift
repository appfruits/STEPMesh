import CoreGraphics
import Foundation
import RealityKit
import STEPMesh
import simd

/// A STEP file read and made ready to show: its meshes, centred on the origin, turned so that
/// the file's Z axis points up, and scaled so that the model is one unit across.
struct ModelScene: Sendable {
    /// One mesh per colour, already moved, turned and scaled.
    var meshes: [Mesh]
    /// How large the model is, in millimetres: the size of its bounding box.
    var size: SIMD3<Float>
    /// Half the size of the bounding box as shown, centred on the origin.
    var halfSize: SIMD3<Float>
    /// What the reader left out, if anything.
    var report: Report

    /// How finely the preview cuts curved surfaces. The thumbnail needs less.
    static let previewOptions = MeshOptions(angularDeflection: 0.3, relativeDeflection: 0.002)
    static let thumbnailOptions = MeshOptions(angularDeflection: 0.5, relativeDeflection: 0.004)

    /// Reads and meshes a file. This is the slow part; call it off the main thread.
    init(contentsOf url: URL, options: MeshOptions) throws {
        let model = try STEPReader.read(contentsOf: url, options: options)
        guard let bounds = model.bounds else { throw STEPMeshError.noShapes }
        let centre = (bounds.min + bounds.max) / 2
        let extent = bounds.max - bounds.min
        let diagonal = max(simd_length(extent), .ulpOfOne)
        let scale = 1 / diagonal
        // STEP files, KiCad's among them, have Z up; RealityKit has Y up.
        func upright(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.z, -v.y) }

        meshes = model.meshes.map { mesh in
            var moved = mesh
            moved.positions = mesh.positions.map { upright(($0 - centre) * scale) }
            moved.normals = mesh.normals.map(upright)
            return moved
        }
        size = extent
        halfSize = abs(upright(extent * scale / 2))
        report = model.report
    }

    /// Builds the model as an entity. Each colour becomes one child.
    @MainActor
    func makeEntity() throws -> Entity {
        let root = Entity()
        root.name = "model"
        for (index, mesh) in meshes.enumerated() where !mesh.indices.isEmpty {
            var descriptor = MeshDescriptor(name: "mesh\(index)")
            descriptor.positions = MeshBuffers.Positions(mesh.positions)
            descriptor.normals = MeshBuffers.Normals(mesh.normals)
            descriptor.primitives = .triangles(mesh.indices)
            let resource = try MeshResource.generate(from: [descriptor])
            root.addChild(ModelEntity(mesh: resource, materials: [Look.material(for: mesh.colour)]))
        }
        return root
    }

    /// How far the camera stands at first, to see the whole model from the start angle.
    var startDistance: Float {
        Look.fittingDistance(halfSize: halfSize, yaw: Look.startYaw, pitch: Look.startPitch)
    }

    /// The model's size as people read it, for example "12.5 × 6.4 × 3.2 mm".
    var sizeDescription: String {
        let format = FloatingPointFormatStyle<Float>.number.precision(.fractionLength(0...2))
        return "\(size.x.formatted(format)) × \(size.y.formatted(format)) × \(size.z.formatted(format)) mm"
    }
}
