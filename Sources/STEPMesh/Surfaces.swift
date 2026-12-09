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
    /// B-spline and swept surfaces, known only by evaluating them.
    case general(ParametricSurface)

    /// True when our (u, v) turn the other way than the file's, so that the file's sense of a
    /// face has to be taken the other way round.
    var reversesOrientation: Bool {
        if case .general(let g) = self, let b = g as? BSplineSurface { return b.swapped }
        return false
    }

    var kind: String {
        switch self {
        case .plane: "PLANE"
        case .cylinder: "CYLINDRICAL_SURFACE"
        case .cone: "CONICAL_SURFACE"
        case .sphere: "SPHERICAL_SURFACE"
        case .torus: "TOROIDAL_SURFACE"
        case .general(let g): g is BSplineSurface ? "B_SPLINE_SURFACE" : "SWEPT_SURFACE"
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
        case .general(let b):
            return b.point(uv)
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
        case .general(let b):
            return b.normal(uv)
        }
    }

    /// The parameters of a point on (or near) the surface. Angles come out in (-π, π].
    /// `seed`, the parameters of a point nearby, speeds up the search on B-spline surfaces.
    func parameters(_ p: Vec3, seed: Vec2? = nil) -> Vec2 {
        switch self {
        case .general(let b):
            return b.parameters(p, seed: seed)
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
        case .general(let b): b.uPeriod
        }
    }

    var vPeriod: Double? {
        switch self {
        case .torus: 2 * .pi
        case .general(let b): b.vPeriod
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
        case .general(let b):
            return b.poles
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
        case .general: Vec2(1, 1)
        }
    }

    /// The metric for a face whose boundary passes these parameters: on B-spline surfaces the
    /// average lengths of the derivatives there.
    func metric(for uvs: [Vec2]) -> Vec2 {
        guard case .general(let b) = self else {
            let v = uvs.isEmpty ? 0 : uvs.reduce(0) { $0 + $1.y } / Double(uvs.count)
            return metric(at: v)
        }
        var su = 0.0, sv = 0.0, count = 0.0
        let stride = max(1, uvs.count / 32)
        for k in Swift.stride(from: 0, to: uvs.count, by: stride) {
            let (du, dv) = b.derivatives(uvs[k])
            su += length(du)
            sv += length(dv)
            count += 1
        }
        guard count > 0, su > 0, sv > 0 else { return Vec2(1, 1) }
        return Vec2(su / count, sv / count)
    }

    /// Flat surfaces need no points inside their faces.
    var isFlat: Bool {
        if case .plane = self { return true }
        return false
    }
}
