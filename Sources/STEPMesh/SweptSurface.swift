import Foundation

/// A surface that is only known by evaluating it: B-spline surfaces and swept surfaces. The face
/// mesher treats them alike, sampling them to learn their curvature.
protocol ParametricSurface: AnyObject {
    func point(_ uv: Vec2) -> Vec3
    func derivatives(_ uv: Vec2) -> (du: Vec3, dv: Vec3)
    func normal(_ uv: Vec2) -> Vec3
    func parameters(_ p: Vec3, seed: Vec2?) -> Vec2
    var uPeriod: Double? { get }
    var vPeriod: Double? { get }
    var poles: [(v: Double, point: Vec3)] { get }
    /// A stretch of each parameter over which the surface does not bend much.
    var spanLength: Vec2 { get }
    /// The whole parameter range, where the surface is bounded.
    var domain: (u: ClosedRange<Double>, v: ClosedRange<Double>)? { get }
    /// True once the file's budget for evaluating surfaces is spent.
    var isExhausted: Bool { get }
}

extension BSplineSurface: ParametricSurface {
    var spanLength: Vec2 {
        Vec2((uRange.upperBound - uRange.lowerBound) / Double(uCount - uDegree),
             (vRange.upperBound - vRange.lowerBound) / Double(vCount - vDegree))
    }

    var domain: (u: ClosedRange<Double>, v: ClosedRange<Double>)? { (uRange, vRange) }
}

/// A curve swept along a straight line (SURFACE_OF_LINEAR_EXTRUSION: u runs along the curve, v
/// along the direction) or turned about an axis (SURFACE_OF_REVOLUTION: u is the angle, v runs
/// along the curve).
final class SweptSurface: ParametricSurface {
    enum Sweep {
        case extrusion(direction: Vec3)
        case revolution(origin: Vec3, axis: Vec3)
    }

    let curve: Curve
    let sweep: Sweep
    let budget: WorkBudget
    private(set) var poles: [(v: Double, point: Vec3)] = []
    /// A size for tolerances: the curve's extent.
    private let size: Double

    init?(curve: Curve, sweep: Sweep, budget: WorkBudget) {
        self.curve = curve
        self.sweep = sweep
        self.budget = budget
        // The curve's extent, from samples over its range (or around its origin).
        var low = Vec3(repeating: .infinity), high = Vec3(repeating: -.infinity)
        let range = curve.range ?? -1...1
        for k in 0...16 {
            let p = curve.point(at: range.lowerBound + (range.upperBound - range.lowerBound) * Double(k) / 16)
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        size = max(length(high - low), 1e-9)
        guard size.isFinite else { return nil }
        if case .revolution(let origin, let axis) = sweep {
            // Where the curve meets the axis, the whole circle of u is one point.
            if let range = curve.range, curve.period == nil {
                for v in [range.lowerBound, range.upperBound] {
                    let p = curve.point(at: v)
                    let d = p - origin
                    if length(d - dot(d, axis) * axis) < size * 1e-7 { poles.append((v, p)) }
                }
            }
        }
    }

    var uPeriod: Double? {
        switch sweep {
        case .extrusion: curve.period
        case .revolution: 2 * .pi
        }
    }

    var vPeriod: Double? {
        switch sweep {
        case .extrusion: nil
        case .revolution: curve.period
        }
    }

    var spanLength: Vec2 {
        switch sweep {
        case .extrusion: Vec2(curve.spanLength, .infinity)
        case .revolution: Vec2(.pi / 4, curve.spanLength)
        }
    }

    var domain: (u: ClosedRange<Double>, v: ClosedRange<Double>)? {
        switch sweep {
        case .extrusion: nil
        case .revolution: curve.range.map { (0...(2 * .pi), $0) }
        }
    }

    var isExhausted: Bool { budget.remaining <= 0 }

    func point(_ uv: Vec2) -> Vec3 {
        budget.remaining -= 8
        switch sweep {
        case .extrusion(let direction):
            return curve.point(at: uv.x) + uv.y * direction
        case .revolution(let origin, let axis):
            return rotate(curve.point(at: uv.y), by: uv.x, origin: origin, axis: axis)
        }
    }

    /// Rodrigues' rotation of p about the axis through origin.
    private func rotate(_ p: Vec3, by angle: Double, origin: Vec3, axis: Vec3) -> Vec3 {
        let d = p - origin
        let c = cos(angle), s = sin(angle)
        return origin + d * c + cross(axis, d) * s + axis * dot(axis, d) * (1 - c)
    }

    func derivatives(_ uv: Vec2) -> (du: Vec3, dv: Vec3) {
        let h = 1e-6
        let hu = h * max(1, abs(uv.x)), hv = h * max(1, abs(uv.y))
        let du = (point(Vec2(uv.x + hu, uv.y)) - point(Vec2(uv.x - hu, uv.y))) / (2 * hu)
        let dv = (point(Vec2(uv.x, uv.y + hv)) - point(Vec2(uv.x, uv.y - hv))) / (2 * hv)
        return (du, dv)
    }

    func normal(_ uv: Vec2) -> Vec3 {
        var (du, dv) = derivatives(uv)
        var n = cross(du, dv)
        if length(n) < 1e-14 * max(1, size * size) {
            // On the axis: step a little along v, away from the pole.
            for step in [1e-4, -1e-4] {
                (du, dv) = derivatives(Vec2(uv.x, uv.y + step * max(1, spanLength.y.isFinite ? spanLength.y : 1)))
                n = cross(du, dv)
                if length(n) > 1e-14 * max(1, size * size) { break }
            }
        }
        return normalized(n)
    }

    /// The parameters of p: a first guess from the sweep's geometry, then Gauss–Newton steps.
    func parameters(_ p: Vec3, seed: Vec2?) -> Vec2 {
        var guess: Vec2
        switch sweep {
        case .extrusion(let direction):
            // Slide p back along the direction onto the curve's plane, find it on the curve.
            let unit = normalized(direction)
            let scale = length(direction)
            let reference = curve.point(at: curve.range?.lowerBound ?? 0)
            let along = dot(p - reference, unit)
            let u = curve.parameter(of: p - along * unit)
            let v = dot(p - curve.point(at: u), unit) / scale
            guess = Vec2(u, v)
        case .revolution(let origin, let axis):
            // Turn p back into the half plane of a curve point, find it on the curve there, and
            // measure the angle between the two. The half plane comes from the previous point's
            // curve point where there is one; both sides of the axis are tried, as a curve may
            // cross it.
            let d = p - origin
            let axial = dot(d, axis)
            let radial = d - axial * axis
            var references: [Vec3] = []
            for v in [seed?.y, curve.range.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0].compactMap({ $0 }) {
                let c = curve.point(at: v) - origin
                let r = c - dot(c, axis) * axis
                if length(r) > 1e-12 { references.append(normalized(r)) }
            }
            if references.isEmpty {
                references.append(normalized(abs(axis.x) < 0.9 ? cross(axis, Vec3(1, 0, 0)) : cross(axis, Vec3(0, 1, 0))))
            }
            references += references.map { -$0 }
            var best = Vec2.zero
            var bestDistance = Double.infinity
            for reference in references {
                let inPlane = origin + axial * axis + length(radial) * reference
                let v = curve.parameter(of: inPlane)
                let c = curve.point(at: v) - origin
                let cr = c - dot(c, axis) * axis
                var u = seed?.x ?? 0
                if length(cr) > 1e-12 && length(radial) > 1e-12 {
                    u = atan2(dot(cross(cr, radial), axis), dot(cr, radial))
                }
                var candidate = Vec2(u, v)
                guard candidate.x.isFinite, candidate.y.isFinite else { continue }
                if let seed { candidate.x += ((seed.x - candidate.x) / (2 * .pi)).rounded() * 2 * .pi }
                candidate = newton(p, from: candidate)
                let distance = distance(point(candidate), p)
                if distance < bestDistance {
                    bestDistance = distance
                    best = candidate
                }
                if distance < size * 1e-9 { break }
            }
            return best
        }
        guard guess.x.isFinite, guess.y.isFinite else { return seed ?? .zero }
        if let seed, let period = uPeriod {
            guess.x += ((seed.x - guess.x) / period).rounded() * period
        }
        return newton(p, from: guess)
    }

    private func newton(_ p: Vec3, from start: Vec2) -> Vec2 {
        var uv = start
        var current = distance(point(uv), p)
        for _ in 0..<12 where current > size * 1e-12 && !isExhausted {
            let (du, dv) = derivatives(uv)
            let r = p - point(uv)
            let a = dot(du, du), b = dot(du, dv), c = dot(dv, dv)
            let det = a * c - b * b
            guard abs(det) > 1e-300 else { break }
            let ru = dot(du, r), rv = dot(dv, r)
            var step = Vec2((c * ru - b * rv) / det, (a * rv - b * ru) / det)
            guard step.x.isFinite, step.y.isFinite else { break }
            var improved = false
            for _ in 0..<6 {
                let candidate = uv + step
                let d = distance(point(candidate), p)
                if d < current {
                    uv = candidate
                    current = d
                    improved = true
                    break
                }
                step *= 0.5
            }
            if !improved { break }
        }
        return uv
    }
}
