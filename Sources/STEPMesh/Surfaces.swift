import Foundation

/// A surface a face lies on, with its (u, v) parameters as ISO 10303-42 defines them.
enum Surface {
    case plane(Frame)
    /// u is the angle around the axis, v the height along it.
    case cylinder(Frame, radius: Double)
    /// u is the angle around the axis, v the height along it; the radius at v is
    /// `radius + v * tan(semi-angle)`.
    case cone(Frame, radius: Double, tanAngle: Double)
    /// u is the longitude, v the latitude from -π/2 to π/2.
    case sphere(Frame, radius: Double)
    /// u goes around the axis, v around the tube.
    case torus(Frame, major: Double, minor: Double)

    var kind: String {
        switch self {
        case .plane: "PLANE"
        case .cylinder: "CYLINDRICAL_SURFACE"
        case .cone: "CONICAL_SURFACE"
        case .sphere: "SPHERICAL_SURFACE"
        case .torus: "TOROIDAL_SURFACE"
        }
    }

    func point(_ uv: Vec2) -> Vec3 {
        switch self {
        case .plane(let f):
            return f.origin + uv.x * f.x + uv.y * f.y
        case .cylinder(let f, let r):
            return f.origin + r * (cos(uv.x) * f.x + sin(uv.x) * f.y) + uv.y * f.z
        case .cone(let f, let r, let t):
            return f.origin + (r + uv.y * t) * (cos(uv.x) * f.x + sin(uv.x) * f.y) + uv.y * f.z
        case .sphere(let f, let r):
            return f.origin + r * cos(uv.y) * (cos(uv.x) * f.x + sin(uv.x) * f.y) + r * sin(uv.y) * f.z
        case .torus(let f, let major, let minor):
            return f.origin + (major + minor * cos(uv.y)) * (cos(uv.x) * f.x + sin(uv.x) * f.y) + minor * sin(uv.y) * f.z
        }
    }

    /// The unit normal along ∂P/∂u × ∂P/∂v, the side triangles counter-clockwise in (u, v) face.
    func normal(_ uv: Vec2) -> Vec3 {
        switch self {
        case .plane(let f):
            return f.z
        case .cylinder(let f, _):
            return cos(uv.x) * f.x + sin(uv.x) * f.y
        case .cone(let f, let r, let t):
            let n = normalized(cos(uv.x) * f.x + sin(uv.x) * f.y - t * f.z)
            return r + uv.y * t < 0 ? -n : n
        case .sphere(let f, _):
            return cos(uv.y) * (cos(uv.x) * f.x + sin(uv.x) * f.y) + sin(uv.y) * f.z
        case .torus(let f, let major, let minor):
            let n = cos(uv.y) * (cos(uv.x) * f.x + sin(uv.x) * f.y) + sin(uv.y) * f.z
            return major + minor * cos(uv.y) < 0 ? -n : n
        }
    }

    /// The parameters of a point on (or near) the surface. Angles come out in (-π, π].
    func parameters(_ p: Vec3) -> Vec2 {
        switch self {
        case .plane(let f):
            let l = f.local(p)
            return Vec2(l.x, l.y)
        case .cylinder(let f, _), .cone(let f, _, _):
            let l = f.local(p)
            return Vec2(atan2(l.y, l.x), l.z)
        case .sphere(let f, _):
            let l = f.local(p)
            return Vec2(atan2(l.y, l.x), atan2(l.z, (l.x * l.x + l.y * l.y).squareRoot()))
        case .torus(let f, let major, _):
            let l = f.local(p)
            let rho = (l.x * l.x + l.y * l.y).squareRoot()
            return Vec2(atan2(l.y, l.x), atan2(l.z, rho - major))
        }
    }

    var uPeriod: Double? {
        switch self {
        case .plane: nil
        case .cylinder, .cone, .sphere, .torus: 2 * .pi
        }
    }

    var vPeriod: Double? {
        switch self {
        case .torus: 2 * .pi
        default: nil
        }
    }

    /// Values of v where the whole line of u collapses into one point: the poles of a sphere,
    /// the apex of a cone.
    var poles: [(v: Double, point: Vec3)] {
        switch self {
        case .sphere(let f, let r):
            return [(-.pi / 2, f.origin - r * f.z), (.pi / 2, f.origin + r * f.z)]
        case .cone(let f, let r, let t):
            guard abs(t) > 1e-12 else { return [] }
            let v = -r / t
            return [(v, f.origin + v * f.z)]
        default:
            return []
        }
    }

    /// Factors that turn (u, v) into lengths around v, so that the triangulation sees roughly
    /// true proportions.
    func metric(at v: Double) -> Vec2 {
        switch self {
        case .plane: Vec2(1, 1)
        case .cylinder(_, let r): Vec2(r, 1)
        case .cone(_, let r, let t): Vec2(max(abs(r + v * t), 1e-6), (1 + t * t).squareRoot())
        case .sphere(_, let r): Vec2(max(r * cos(v), r * 1e-3), r)
        case .torus(_, let major, let minor): Vec2(max(abs(major + minor * cos(v)), minor * 1e-3), minor)
        }
    }

    /// Flat surfaces need no points inside their faces.
    var isFlat: Bool {
        if case .plane = self { return true }
        return false
    }
}
