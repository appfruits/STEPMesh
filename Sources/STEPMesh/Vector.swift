import Foundation

typealias Vec3 = SIMD3<Double>
typealias Vec2 = SIMD2<Double>

@inline(__always) func dot(_ a: Vec3, _ b: Vec3) -> Double { (a * b).sum() }
@inline(__always) func dot(_ a: Vec2, _ b: Vec2) -> Double { (a * b).sum() }
@inline(__always) func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
    Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inline(__always) func length(_ a: Vec3) -> Double { dot(a, a).squareRoot() }
@inline(__always) func length(_ a: Vec2) -> Double { dot(a, a).squareRoot() }
@inline(__always) func distance(_ a: Vec3, _ b: Vec3) -> Double { length(a - b) }
@inline(__always) func normalized(_ a: Vec3) -> Vec3 {
    let l = length(a)
    return l > 0 ? a / l : a
}

/// A right-handed frame: origin and three unit axes, as AXIS2_PLACEMENT_3D gives it.
struct Frame: Sendable {
    var origin: Vec3
    var x: Vec3
    var y: Vec3
    var z: Vec3

    static let identity = Frame(origin: .zero, x: Vec3(1, 0, 0), y: Vec3(0, 1, 0), z: Vec3(0, 0, 1))

    /// Builds the frame from an axis and a reference direction, as ISO 10303-42 does.
    init(origin: Vec3, axis: Vec3?, reference: Vec3?) {
        let z = normalized(axis ?? Vec3(0, 0, 1))
        var x = reference ?? Vec3(1, 0, 0)
        x = x - dot(x, z) * z
        if length(x) < 1e-12 {
            // The reference is parallel to the axis: pick any perpendicular direction.
            let other = abs(z.x) < 0.9 ? Vec3(1, 0, 0) : Vec3(0, 1, 0)
            x = other - dot(other, z) * z
        }
        x = normalized(x)
        self.init(origin: origin, x: x, y: cross(z, x), z: z)
    }

    init(origin: Vec3, x: Vec3, y: Vec3, z: Vec3) {
        self.origin = origin
        self.x = x
        self.y = y
        self.z = z
    }

    /// Local coordinates of a point.
    @inline(__always) func local(_ p: Vec3) -> Vec3 {
        let d = p - origin
        return Vec3(dot(d, x), dot(d, y), dot(d, z))
    }

    /// The point at local coordinates.
    @inline(__always) func global(_ l: Vec3) -> Vec3 { origin + l.x * x + l.y * y + l.z * z }

    var transform: Transform { Transform(columns: (x, y, z), translation: origin) }
}

/// An affine map: a 3×3 matrix (given by its columns) and a translation.
struct Transform: Sendable {
    var c0: Vec3
    var c1: Vec3
    var c2: Vec3
    var t: Vec3

    static let identity = Transform(columns: (Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)), translation: .zero)

    init(columns: (Vec3, Vec3, Vec3), translation: Vec3) {
        c0 = columns.0
        c1 = columns.1
        c2 = columns.2
        t = translation
    }

    static func scale(_ s: Double) -> Transform {
        Transform(columns: (Vec3(s, 0, 0), Vec3(0, s, 0), Vec3(0, 0, s)), translation: .zero)
    }

    @inline(__always) func apply(_ p: Vec3) -> Vec3 { c0 * p.x + c1 * p.y + c2 * p.z + t }
    @inline(__always) func applyLinear(_ v: Vec3) -> Vec3 { c0 * v.x + c1 * v.y + c2 * v.z }

    /// self ∘ other: first other, then self.
    func concatenating(_ other: Transform) -> Transform {
        Transform(
            columns: (applyLinear(other.c0), applyLinear(other.c1), applyLinear(other.c2)),
            translation: apply(other.t)
        )
    }

    var determinant: Double { dot(c0, cross(c1, c2)) }

    var inverse: Transform {
        // Rows of the inverse matrix are cross products of the columns over the determinant.
        let det = determinant
        guard abs(det) > 1e-300 else { return .identity }
        let r0 = cross(c1, c2) / det
        let r1 = cross(c2, c0) / det
        let r2 = cross(c0, c1) / det
        let columns = (Vec3(r0.x, r1.x, r2.x), Vec3(r0.y, r1.y, r2.y), Vec3(r0.z, r1.z, r2.z))
        let m = Transform(columns: columns, translation: .zero)
        return Transform(columns: columns, translation: -m.applyLinear(t))
    }

    /// Maps a normal: the inverse transpose of the linear part, normalised.
    func applyNormal(_ n: Vec3) -> Vec3 {
        let det = determinant
        let r0 = cross(c1, c2)
        let r1 = cross(c2, c0)
        let r2 = cross(c0, c1)
        let v = r0 * n.x + r1 * n.y + r2 * n.z
        return normalized(det < 0 ? -v : v)
    }
}
