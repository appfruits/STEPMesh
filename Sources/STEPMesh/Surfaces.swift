import Foundation

/// A surface a face lies on, with its (u, v) parameters.
enum Surface {
    case plane(Frame)
    /// u is the angle around the axis, v the height along it.
    case cylinder(Frame, radius: Double)

    func point(_ uv: Vec2) -> Vec3 {
        switch self {
        case .plane(let f):
            return f.origin + uv.x * f.x + uv.y * f.y
        case .cylinder(let f, let r):
            return f.origin + r * (cos(uv.x) * f.x + sin(uv.x) * f.y) + uv.y * f.z
        }
    }

    /// The unit normal along ∂P/∂u × ∂P/∂v, the side triangles counter-clockwise in (u, v) face.
    func normal(_ uv: Vec2) -> Vec3 {
        switch self {
        case .plane(let f):
            return f.z
        case .cylinder(let f, _):
            return cos(uv.x) * f.x + sin(uv.x) * f.y
        }
    }

    /// The parameters of a point on (or near) the surface. Angles come out in (-π, π].
    func parameters(_ p: Vec3) -> Vec2 {
        switch self {
        case .plane(let f):
            let l = f.local(p)
            return Vec2(l.x, l.y)
        case .cylinder(let f, _):
            let l = f.local(p)
            return Vec2(atan2(l.y, l.x), l.z)
        }
    }

    /// The period of u, for surfaces that close around.
    var uPeriod: Double? {
        switch self {
        case .plane: nil
        case .cylinder: 2 * .pi
        }
    }

    /// Factors that turn (u, v) into lengths, so that the triangulation sees true proportions.
    var metric: Vec2 {
        switch self {
        case .plane: Vec2(1, 1)
        case .cylinder(_, let r): Vec2(r, 1)
        }
    }

    /// Flat surfaces need no points inside their faces.
    var isFlat: Bool {
        switch self {
        case .plane: true
        case .cylinder: false
        }
    }
}
