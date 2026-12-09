import Foundation

/// A 3D curve an edge runs along.
enum Curve {
    case line(origin: Vec3, direction: Vec3)
    case circle(Frame, radius: Double)
    case ellipse(Frame, a: Double, b: Double)
    case bspline(BSplineCurve)
    /// a·cosh t along x, b·sinh t along y.
    case hyperbola(Frame, a: Double, b: Double)
    /// focal·t² along x, 2·focal·t along y.
    case parabola(Frame, focal: Double)

    /// Points along the curve from one vertex to the other, both included and exact.
    /// `forward` says whether the edge runs with the curve's own direction.
    func sample(from start: Vec3, to end: Vec3, closed: Bool, forward: Bool, tolerance: Double, angle maxAngle: Double) -> [Vec3] {
        switch self {
        case .line:
            return [start, end]
        case .circle(let frame, let radius):
            return sampleConic(frame: frame, a: radius, b: radius, start: start, end: end, closed: closed, forward: forward, tolerance: tolerance, maxAngle: maxAngle)
        case .ellipse(let frame, let a, let b):
            return sampleConic(frame: frame, a: a, b: b, start: start, end: end, closed: closed, forward: forward, tolerance: tolerance, maxAngle: maxAngle)
        case .bspline(let curve):
            return curve.sample(from: start, to: end, closed: closed, forward: forward, tolerance: tolerance, maxAngle: maxAngle)
        case .hyperbola(let f, let a, let b):
            let parameter = { (p: Vec3) in asinh(f.local(p).y / b) }
            return sampleOpen(from: start, to: end, t0: parameter(start), t1: parameter(end), tolerance: tolerance, maxAngle: maxAngle) {
                f.global(Vec3(a * cosh($0), b * sinh($0), 0))
            }
        case .parabola(let f, let focal):
            let parameter = { (p: Vec3) in f.local(p).y / (2 * focal) }
            return sampleOpen(from: start, to: end, t0: parameter(start), t1: parameter(end), tolerance: tolerance, maxAngle: maxAngle) {
                f.global(Vec3(focal * $0 * $0, 2 * focal * $0, 0))
            }
        }
    }

    /// Samples an open curve between two parameters, splitting until within tolerance.
    private func sampleOpen(from start: Vec3, to end: Vec3, t0: Double, t1: Double, tolerance: Double, maxAngle: Double,
                            point: (Double) -> Vec3) -> [Vec3] {
        guard t0.isFinite, t1.isFinite else { return [start, end] }
        var out: [Vec3] = [start]
        func split(_ ta: Double, _ pa: Vec3, _ tb: Double, _ pb: Vec3, _ depth: Int) {
            let tm = (ta + tb) / 2
            let pm = point(tm)
            let chord = pb - pa
            let l = length(chord)
            let deviation = l > 0 ? length(pm - pa - dot(pm - pa, chord) / (l * l) * chord) : distance(pm, pa)
            let turn = acos(max(-1, min(1, dot(normalized(pm - pa), normalized(pb - pm))))) * 2
            if depth < 12 && (depth < 3 || deviation > tolerance || (turn > maxAngle && l > tolerance)) {
                split(ta, pa, tm, pm, depth + 1)
                out.append(pm)
                split(tm, pm, tb, pb, depth + 1)
            }
        }
        split(t0, start, t1, end, 0)
        out.append(end)
        return out
    }

    private func sampleConic(frame: Frame, a: Double, b: Double, start: Vec3, end: Vec3, closed: Bool, forward: Bool, tolerance: Double, maxAngle: Double) -> [Vec3] {
        func parameter(_ p: Vec3) -> Double {
            let l = frame.local(p)
            return atan2(l.y / b, l.x / a)
        }
        let t0 = parameter(start)
        let t1 = parameter(end)
        var sweep = forward ? t1 - t0 : t0 - t1
        sweep = sweep.truncatingRemainder(dividingBy: 2 * .pi)
        if sweep < 0 { sweep += 2 * .pi }
        if closed || sweep < 1e-9 { sweep = 2 * .pi }
        let n = conicSegments(sweep: sweep, radius: max(a, b), tolerance: tolerance, maxAngle: maxAngle, closed: closed || sweep > 2 * .pi - 1e-9)
        var points: [Vec3] = [start]
        points.reserveCapacity(n + 1)
        let sign: Double = forward ? 1 : -1
        for k in 1..<n {
            let t = t0 + sign * sweep * Double(k) / Double(n)
            points.append(frame.global(Vec3(a * cos(t), b * sin(t), 0)))
        }
        points.append(end)
        return points
    }
}

/// Segments for an arc of a circle, so that neither the angle nor the chord's distance from
/// the arc exceeds its limit.
func conicSegments(sweep: Double, radius: Double, tolerance: Double, maxAngle: Double, closed: Bool) -> Int {
    var step = maxAngle
    if radius > tolerance {
        step = min(step, 2 * acos(max(-1, 1 - tolerance / radius)))
    }
    let count = (sweep / max(step, 1e-3)).rounded(.up)
    guard count.isFinite else { return closed ? 3 : 1 }
    return min(max(Int(min(count, 4096)), closed ? 3 : 1), 4096)
}

/// A B-spline curve, rational or not.
struct BSplineCurve {
    var degree: Int
    var points: [Vec3]
    var weights: [Double]?
    /// Knots, each repeated by its multiplicity.
    var knots: [Double]

    init?(degree: Int, points: [Vec3], weights: [Double]?, multiplicities: [Int], knots: [Double]) {
        // Check everything before expanding: the input comes from files of unknown origin.
        guard degree >= 1, degree <= 32, points.count > degree, multiplicities.count == knots.count else { return nil }
        let expected = points.count + degree + 1
        var total = 0
        for m in multiplicities {
            guard m >= 1, m <= degree + 1 else { return nil }
            total += m
            if total > expected { return nil }
        }
        guard total == expected else { return nil }
        guard knots.allSatisfy(\.isFinite), zip(knots, knots.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        if let weights, weights.count != points.count || !weights.allSatisfy({ $0.isFinite && $0 > 0 }) { return nil }
        var expanded: [Double] = []
        expanded.reserveCapacity(expected)
        for (m, k) in zip(multiplicities, knots) {
            expanded.append(contentsOf: repeatElement(k, count: m))
        }
        guard expanded[degree] < expanded[points.count] else { return nil }
        self.degree = degree
        self.points = points
        self.weights = weights
        self.knots = expanded
    }

    var range: ClosedRange<Double> { knots[degree]...knots[points.count] }

    /// The knot span containing t.
    private func span(_ t: Double) -> Int {
        let n = points.count
        if t >= knots[n] { return n - 1 }
        if t <= knots[degree] { return degree }
        var low = degree
        var high = n
        while high - low > 1 {
            let mid = (low + high) / 2
            if t < knots[mid] { high = mid } else { low = mid }
        }
        return low
    }

    func point(_ t: Double) -> Vec3 {
        let k = span(t)
        let p = degree
        // de Boor in homogeneous coordinates.
        var d = [SIMD4<Double>](repeating: .zero, count: p + 1)
        for j in 0...p {
            let cp = points[k - p + j]
            let w = weights?[k - p + j] ?? 1
            d[j] = SIMD4(cp.x * w, cp.y * w, cp.z * w, w)
        }
        if p >= 1 {
            for r in 1...p {
                for j in stride(from: p, through: r, by: -1) {
                    let i = k - p + j
                    let denominator = knots[i + p - r + 1] - knots[i]
                    let alpha = denominator > 0 ? (t - knots[i]) / denominator : 0
                    d[j] = (1 - alpha) * d[j - 1] + alpha * d[j]
                }
            }
        }
        let h = d[p]
        return h.w != 0 ? Vec3(h.x, h.y, h.z) / h.w : Vec3(h.x, h.y, h.z)
    }

    /// The parameter of the curve point nearest to p.
    func parameter(of p: Vec3) -> Double {
        let r = range
        if distance(point(r.lowerBound), p) < 1e-9 { return r.lowerBound }
        if distance(point(r.upperBound), p) < 1e-9 { return r.upperBound }
        let breaks = distinctKnots
        var best = r.lowerBound
        var bestDistance = Double.infinity
        let perSpan = max(4, degree * 4)
        for s in 0..<(breaks.count - 1) {
            for i in 0...perSpan {
                let t = breaks[s] + (breaks[s + 1] - breaks[s]) * Double(i) / Double(perSpan)
                let d = distance(point(t), p)
                if d < bestDistance {
                    bestDistance = d
                    best = t
                }
            }
        }
        // Golden section search around the best sample.
        let step = (r.upperBound - r.lowerBound) / Double(max(1, (breaks.count - 1) * perSpan))
        var a = max(r.lowerBound, best - step)
        var b = min(r.upperBound, best + step)
        let g = (5.0.squareRoot() - 1) / 2
        for _ in 0..<60 {
            let c = b - g * (b - a)
            let e = a + g * (b - a)
            if distance(point(c), p) < distance(point(e), p) { b = e } else { a = c }
            if b - a < 1e-14 * max(1, abs(a)) { break }
        }
        return (a + b) / 2
    }

    var distinctKnots: [Double] {
        var out: [Double] = []
        for k in knots[degree...points.count] where out.last.map({ k > $0 }) ?? true {
            out.append(k)
        }
        return out
    }

    var isClosed: Bool { distance(points.first!, points.last!) < 1e-9 }

    func sample(from start: Vec3, to end: Vec3, closed: Bool, forward: Bool, tolerance: Double, maxAngle: Double) -> [Vec3] {
        let r = range
        var t0: Double
        var t1: Double
        if closed {
            t0 = parameter(of: start)
            if abs(t0 - r.lowerBound) < 1e-12 || abs(t0 - r.upperBound) < 1e-12 {
                t0 = forward ? r.lowerBound : r.upperBound
            }
            t1 = t0 + (forward ? 1 : -1) * (r.upperBound - r.lowerBound)
        } else {
            t0 = parameter(of: start)
            t1 = parameter(of: end)
            if isClosed {
                // A periodic curve: the edge may pass the curve's own start.
                if forward && t1 <= t0 { t1 += r.upperBound - r.lowerBound }
                if !forward && t1 >= t0 { t1 -= r.upperBound - r.lowerBound }
            }
        }
        let wrapped = { (t: Double) -> Double in
            let length = r.upperBound - r.lowerBound
            if t > r.upperBound { return t - length }
            if t < r.lowerBound { return t + length }
            return t
        }
        // Start with the knot breaks between t0 and t1, then split until flat enough.
        let low = min(t0, t1)
        let high = max(t0, t1)
        var ts: [Double] = [low]
        let length = r.upperBound - r.lowerBound
        for base in [-length, 0, length] {
            for k in distinctKnots {
                let t = k + base
                if t > low + 1e-12 && t < high - 1e-12 { ts.append(t) }
            }
        }
        ts.append(high)
        ts.sort()
        if degree > 1 && ts.count > 33 {
            // Many short spans: start from about 32 of them and let the tolerance decide the rest.
            let step = Double(ts.count - 1) / 32
            ts = (0...32).map { ts[min(ts.count - 1, Int((Double($0) * step).rounded()))] }
        }
        var params: [Double] = [ts[0]]
        var pts: [Vec3] = [point(wrapped(ts[0]))]
        for i in 1..<ts.count {
            let a = ts[i - 1]
            let b = ts[i]
            let pa = pts[pts.count - 1]
            let pb = point(wrapped(b))
            let initial = degree == 1 ? 1 : (ts.count > 8 ? 2 : max(2, degree))
            var prevT = a
            var prevP = pa
            for j in 1...initial {
                let t = a + (b - a) * Double(j) / Double(initial)
                let p = j == initial ? pb : point(wrapped(t))
                refine(prevT, prevP, t, p, depth: 0, tolerance: tolerance, maxAngle: maxAngle, wrapped: wrapped, params: &params, points: &pts)
                prevT = t
                prevP = p
            }
        }
        if t0 > t1 {
            pts.reverse()
            params.reverse()
        }
        pts[0] = start
        pts[pts.count - 1] = end
        return pts
    }

    private func refine(_ ta: Double, _ pa: Vec3, _ tb: Double, _ pb: Vec3, depth: Int, tolerance: Double, maxAngle: Double,
                        wrapped: (Double) -> Double, params: inout [Double], points: inout [Vec3]) {
        if depth < 12 && degree > 1 {
            let tm = (ta + tb) / 2
            let pm = point(wrapped(tm))
            let chord = pb - pa
            let chordLength = length(chord)
            var deviation: Double
            if chordLength > 0 {
                let along = dot(pm - pa, chord) / chordLength
                deviation = length(pm - pa - along / chordLength * chord)
            } else {
                deviation = distance(pm, pa)
            }
            // The angle between the two halves tells how much the curve turns here.
            let d1 = normalized(pm - pa)
            let d2 = normalized(pb - pm)
            let turn = acos(max(-1, min(1, dot(d1, d2)))) * 2
            if deviation > tolerance || (turn > maxAngle && chordLength > tolerance) {
                refine(ta, pa, tm, pm, depth: depth + 1, tolerance: tolerance, maxAngle: maxAngle, wrapped: wrapped, params: &params, points: &points)
                refine(tm, pm, tb, pb, depth: depth + 1, tolerance: tolerance, maxAngle: maxAngle, wrapped: wrapped, params: &params, points: &points)
                return
            }
        }
        params.append(tb)
        points.append(pb)
    }
}

// MARK: Curves by parameter, for swept surfaces

extension Curve {
    /// The point at parameter t. Lines run by length, conics by angle, B-splines by their knots.
    func point(at t: Double) -> Vec3 {
        switch self {
        case .line(let origin, let direction): origin + t * direction
        case .circle(let f, let r): f.global(Vec3(r * cos(t), r * sin(t), 0))
        case .ellipse(let f, let a, let b): f.global(Vec3(a * cos(t), b * sin(t), 0))
        case .bspline(let c): c.point(c.isClosed ? c.wrap(t) : min(max(t, c.range.lowerBound), c.range.upperBound))
        case .hyperbola(let f, let a, let b): f.global(Vec3(a * cosh(t), b * sinh(t), 0))
        case .parabola(let f, let focal): f.global(Vec3(focal * t * t, 2 * focal * t, 0))
        }
    }

    /// The parameter of the curve point nearest to p (exact for points on the curve).
    func parameter(of p: Vec3) -> Double {
        switch self {
        case .line(let origin, let direction): return dot(p - origin, direction)
        case .circle(let f, _):
            let l = f.local(p)
            return atan2(l.y, l.x)
        case .ellipse(let f, let a, let b):
            let l = f.local(p)
            return atan2(l.y / b, l.x / a)
        case .bspline(let c): return c.parameter(of: p)
        case .hyperbola(let f, _, let b): return asinh(f.local(p).y / b)
        case .parabola(let f, let focal): return f.local(p).y / (2 * focal)
        }
    }

    /// The period of a closed curve.
    var period: Double? {
        switch self {
        case .circle, .ellipse: 2 * .pi
        case .bspline(let c): c.isClosed ? c.range.upperBound - c.range.lowerBound : nil
        default: nil
        }
    }

    /// The parameter range of a bounded curve.
    var range: ClosedRange<Double>? {
        switch self {
        case .circle, .ellipse: 0...(2 * .pi)
        case .bspline(let c): c.range
        default: nil
        }
    }

    /// A stretch of parameter over which the curve does not bend much, for sampling it.
    var spanLength: Double {
        switch self {
        case .circle, .ellipse: .pi / 4
        case .bspline(let c): (c.range.upperBound - c.range.lowerBound) / Double(max(1, c.distinctKnots.count - 1)) / Double(max(1, c.degree / 2))
        default: .infinity
        }
    }
}

extension BSplineCurve {
    func wrap(_ t: Double) -> Double {
        let r = range
        let length = r.upperBound - r.lowerBound
        guard length > 0 else { return r.lowerBound }
        var x = (t - r.lowerBound).truncatingRemainder(dividingBy: length)
        if x < 0 { x += length }
        return r.lowerBound + x
    }
}
