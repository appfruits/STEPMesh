import Foundation

/// A colour as a STEP file gives it, components from 0 to 1.
public struct Colour: Hashable, Sendable {
    public var red: Float
    public var green: Float
    public var blue: Float
    /// 1 is opaque.
    public var alpha: Float

    public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

/// Triangles that share a colour. Positions are in millimetres; triangles wind counter-clockwise
/// seen from outside the solid.
public struct Mesh: Sendable {
    /// The colour the file gives these faces, or nil where it gives none.
    public var colour: Colour?
    public var positions: [SIMD3<Float>] = []
    public var normals: [SIMD3<Float>] = []
    public var indices: [UInt32] = []

    public init(colour: Colour?) {
        self.colour = colour
    }

    public var triangleCount: Int { indices.count / 3 }
}

/// What happened while meshing: how many faces there were and why some were left out.
public struct Report: Sendable {
    /// Faces found in the solids and shells of the file.
    public var faces = 0
    /// Faces that were turned into triangles.
    public var meshedFaces = 0
    /// Faces left out, counted by reason (for example "surface CONICAL_SURFACE").
    public var skipped: [String: Int] = [:]
    /// Shapes the reader does not know, counted by entity name.
    public var unsupportedShapes: [String: Int] = [:]

    public init() {}

    /// True when every face was meshed.
    public var isComplete: Bool { meshedFaces == faces && unsupportedShapes.isEmpty }

    mutating func skip(_ reason: String) {
        skipped[reason, default: 0] += 1
    }
}

/// How finely curved surfaces are cut into triangles.
public struct MeshOptions: Sendable {
    /// Largest angle, in radians, that one segment of a curve or facet of a curved surface may span.
    public var angularDeflection: Double
    /// Largest distance between a facet and the true surface, as a share of the model's size
    /// (the diagonal of its bounding box).
    public var relativeDeflection: Double
    /// If set, the largest distance in millimetres; it overrides the relative deflection.
    public var absoluteDeflection: Double?

    public init(angularDeflection: Double = 0.3, relativeDeflection: Double = 0.002, absoluteDeflection: Double? = nil) {
        self.angularDeflection = angularDeflection
        self.relativeDeflection = relativeDeflection
        self.absoluteDeflection = absoluteDeflection
    }
}

/// A STEP file turned into triangles.
public struct STEPModel: Sendable {
    /// One mesh per colour.
    public var meshes: [Mesh]
    public var report: Report
    /// The bounding box of all positions, in millimetres; nil when there are none.
    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)?
}

public enum STEPMeshError: Error, Equatable {
    /// The data is not a STEP file in clear text encoding.
    case notAStepFile
    /// The file breaks the syntax of ISO 10303-21 at a byte offset.
    case syntax(offset: Int)
    /// The file holds no shape that could be meshed.
    case noShapes
}

/// Reads STEP files (ISO 10303-21, AP203, AP214, AP242) and turns their B-rep solids into triangles.
public enum STEPReader {
    /// Reads a STEP file and meshes every solid and shell in it.
    public static func read(_ data: Data, options: MeshOptions = MeshOptions()) throws -> STEPModel {
        let file: Part21File
        do {
            file = try Part21Parser.parse(data)
        } catch Part21Error.notAStepFile {
            throw STEPMeshError.notAStepFile
        } catch Part21Error.syntax(let offset) {
            throw STEPMeshError.syntax(offset: offset)
        }
        let model = Interpreter(file: file, options: options).run()
        if model.report.faces == 0 && model.report.unsupportedShapes.isEmpty { throw STEPMeshError.noShapes }
        return model
    }

    /// Reads a STEP file from disk.
    public static func read(contentsOf url: URL, options: MeshOptions = MeshOptions()) throws -> STEPModel {
        try read(Data(contentsOf: url, options: .mappedIfSafe), options: options)
    }
}
