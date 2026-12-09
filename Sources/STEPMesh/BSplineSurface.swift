import Foundation

/// A B-spline surface, rational or not, as B_SPLINE_SURFACE_WITH_KNOTS gives it.
///
/// Where the file's u boundary collapses into a point and its v boundary does not, u and v are
/// swapped, so that poles always lie along v; `swapped` records that the parameters then turn
/// the other way.
final class BSplineSurface {
    let uDegree: Int
    let vDegree: Int
    let uCount: Int
    let vCount: Int
    /// Control points, row by row along u: index i * vCount + j.
    let points: [Vec3]
    let weights: [Double]?
    let uKnots: [Double]
    let vKnots: [Double]
    let swapped: Bool
    /// The period of u or v where the surface closes on itself that way.
    private(set) var uPeriod: Double?
    private(set) var vPeriod: Double?
    /// v values where a whole line of u collapses into one point.
    private(set) var poles: [(v: Double, point: Vec3)] = []
    let size: Double
    /// The work left for the whole file, shared by its surfaces: a hostile file could otherwise
    /// make projections and refinement run for a very long time.
    let budget: WorkBudget
    var isExhausted: Bool { budget.remaining <= 0 }

    var uRange: ClosedRange<Double> { uKnots[uDegree]...uKnots[uCount] }
    var vRange: ClosedRange<Double> { vKnots[vDegree]...vKnots[vCount] }

    /// Builds the surface after checking everything about it: the input comes from files of
    /// unknown origin. Returns nil for anything inconsistent.
    init?(uDegree: Int, vDegree: Int, grid: [[Vec3]], weights: [[Double]]?,
          uMultiplicities: [Int], vMultiplicities: [Int], uKnots: [Double], vKnots: [Double], budget: WorkBudget) {
        self.budget = budget
        let nu = grid.count
        guard nu > uDegree, let nv = grid.first?.count, nv > vDegree, uDegree >= 1, vDegree >= 1,
              uDegree <= 16, vDegree <= 16, nu * nv <= 1_000_000, grid.allSatisfy({ $0.count == nv }) else { return nil }
        guard let uExpanded = BSplineSurface.expand(uMultiplicities, uKnots, count: nu, degree: uDegree),
              let vExpanded = BSplineSurface.expand(vMultiplicities, vKnots, count: nv, degree: vDegree) else { return nil }
        var flat: [Vec3] = []
        flat.reserveCapacity(nu * nv)
        for row in grid { flat += row }
        guard flat.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        var flatWeights: [Double]?
        if let weights {
            guard weights.count == nu, weights.allSatisfy({ $0.count == nv }) else { return nil }
            let w = weights.flatMap { $0 }
            guard w.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            flatWeights = w
        }
        var low = Vec3(repeating: .infinity), high = Vec3(repeating: -.infinity)
        for p in flat {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let size = max(length(high - low), 1e-12)

        // Swap when the u boundary collapses and the v boundary does not.
        func collapses(_ indices: [Int]) -> Bool {
            indices.allSatisfy { distance(flat[$0], flat[indices[0]]) < size * 1e-9 }
        }
        let uFirst = (0..<nv).map { $0 }, uLast = (0..<nv).map { (nu - 1) * nv + $0 }
        let vFirst = (0..<nu).map { $0 * nv }, vLast = (0..<nu).map { $0 * nv + nv - 1 }
        let uCollapses = collapses(uFirst) || collapses(uLast)
        let vCollapses = collapses(vFirst) || collapses(vLast)
        if uCollapses && !vCollapses {
            var t: [Vec3] = []
            var tw: [Double]? = flatWeights == nil ? nil : []
            for j in 0..<nv {
                for i in 0..<nu {
                    t.append(flat[i * nv + j])
                    tw?.append(flatWeights![i * nv + j])
                }
            }
            self.uDegree = vDegree; self.vDegree = uDegree
            self.uCount = nv; self.vCount = nu
            self.points = t; self.weights = tw
            self.uKnots = vExpanded; self.vKnots = uExpanded
            self.swapped = true
        } else {
            self.uDegree = uDegree; self.vDegree = vDegree
            self.uCount = nu; self.vCount = nv
            self.points = flat; self.weights = flatWeights
            self.uKnots = uExpanded; self.vKnots = vExpanded
            self.swapped = false
        }
        self.size = size

        // Closed ways and poles, found by looking rather than by trusting the file's flags.
        let samples = 7
        let u = uRange, v = vRange
        let closeEnough = size * 1e-7
        var uClosed = true, vClosed = true
        for k in 0...samples {
            let s = Double(k) / Double(samples)
            let vs = v.lowerBound + (v.upperBound - v.lowerBound) * s
            let us = u.lowerBound + (u.upperBound - u.lowerBound) * s
            if distance(point(Vec2(u.lowerBound, vs)), point(Vec2(u.upperBound, vs))) > closeEnough { uClosed = false }
            if distance(point(Vec2(us, v.lowerBound)), point(Vec2(us, v.upperBound))) > closeEnough { vClosed = false }
        }
        if uClosed { uPeriod = u.upperBound - u.lowerBound }
        if vClosed { vPeriod = v.upperBound - v.lowerBound }
        for vv in [v.lowerBound, v.upperBound] {
            let first = point(Vec2(u.lowerBound, vv))
            if (0...samples).allSatisfy({ distance(point(Vec2(u.lowerBound + (u.upperBound - u.lowerBound) * Double($0) / Double(samples), vv)), first) < closeEnough }) {
                poles.append((vv, first))
            }
        }
    }

    private static func expand(_ multiplicities: [Int], _ knots: [Double], count: Int, degree: Int) -> [Double]? {
        guard multiplicities.count == knots.count, knots.allSatisfy(\.isFinite),
              zip(knots, knots.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        let expected = count + degree + 1
        var total = 0
        for m in multiplicities {
            guard m >= 1, m <= degree + 1 else { return nil }
            total += m
            if total > expected { return nil }
        }
        guard total == expected else { return nil }
        var out: [Double] = []
        out.reserveCapacity(expected)
        for (m, k) in zip(multiplicities, knots) { out.append(contentsOf: repeatElement(k, count: m)) }
        guard out[degree] < out[count] else { return nil }
        return out
    }

    // MARK: Evaluation

    private static func span(_ t: Double, _ knots: [Double], _ degree: Int, _ count: Int) -> Int {
        if t >= knots[count] { return count - 1 }
        if t <= knots[degree] { return degree }
        var low = degree, high = count
        while high - low > 1 {
            let mid = (low + high) / 2
            if t < knots[mid] { high = mid } else { low = mid }
        }
        return low
    }

    /// The non-zero basis functions at t (Cox–de Boor), written into `n`.
    private static func basis(_ span: Int, _ t: Double, _ degree: Int, _ knots: [Double], _ n: UnsafeMutableBufferPointer<Double>,
                              _ left: UnsafeMutableBufferPointer<Double>, _ right: UnsafeMutableBufferPointer<Double>) {
        n[0] = 1
        guard degree > 0 else { return }
        for j in 1...degree {
            left[j] = t - knots[span + 1 - j]
            right[j] = knots[span + j] - t
            var saved = 0.0
            for r in 0..<j {
                let denominator = right[r + 1] + left[j - r]
                let temp = denominator != 0 ? n[r] / denominator : 0
                n[r] = saved + right[r + 1] * temp
                saved = left[j - r] * temp
            }
            n[j] = saved
        }
    }

    /// Brings a parameter into the domain: around on closed ways, clamped on open ones.
    @inline(__always) private func wrap(_ t: Double, _ range: ClosedRange<Double>, _ period: Double?) -> Double {
        if let period, period > 0 {
            var x = (t - range.lowerBound).truncatingRemainder(dividingBy: period)
            if x < 0 { x += period }
            return range.lowerBound + x
        }
        return min(max(t, range.lowerBound), range.upperBound)
    }

    func point(_ uv: Vec2) -> Vec3 {
        let u = wrap(uv.x, uRange, uPeriod), v = wrap(uv.y, vRange, vPeriod)
        let p = uDegree, q = vDegree
        budget.remaining -= (p + 1) * (q + 1)
        if budget.remaining <= 0 { return points[0] }
        let su = BSplineSurface.span(u, uKnots, p, uCount)
        let sv = BSplineSurface.span(v, vKnots, q, vCount)
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: 4 * (max(p, q) + 2)) { buffer in
            let stride = max(p, q) + 2
            let nu = UnsafeMutableBufferPointer(rebasing: buffer[0..<stride])
            let nv = UnsafeMutableBufferPointer(rebasing: buffer[stride..<(2 * stride)])
            let left = UnsafeMutableBufferPointer(rebasing: buffer[(2 * stride)..<(3 * stride)])
            let right = UnsafeMutableBufferPointer(rebasing: buffer[(3 * stride)..<(4 * stride)])
            BSplineSurface.basis(su, u, p, uKnots, nu, left, right)
            BSplineSurface.basis(sv, v, q, vKnots, nv, left, right)
            var sum = Vec3.zero
            var weight = 0.0
            for a in 0...p {
                let row = (su - p + a) * vCount
                for b in 0...q {
                    let index = row + sv - q + b
                    let w = nu[a] * nv[b] * (weights?[index] ?? 1)
                    sum += w * points[index]
                    weight += w
                }
            }
            return weight != 0 ? sum / weight : sum
        }
    }

    /// First derivatives by central differences, one-sided at the borders of open ways.
    func derivatives(_ uv: Vec2) -> (du: Vec3, dv: Vec3) {
        let hu = (uRange.upperBound - uRange.lowerBound) * 1e-6
        let hv = (vRange.upperBound - vRange.lowerBound) * 1e-6
        func along(_ t: Double, _ h: Double, _ range: ClosedRange<Double>, _ period: Double?, _ at: (Double) -> Vec3) -> Vec3 {
            var a = t - h, b = t + h
            if period == nil {
                a = max(a, range.lowerBound)
                b = min(b, range.upperBound)
            }
            return b > a ? (at(b) - at(a)) / (b - a) : .zero
        }
        let du = along(uv.x, hu, uRange, uPeriod) { self.point(Vec2($0, uv.y)) }
        let dv = along(uv.y, hv, vRange, vPeriod) { self.point(Vec2(uv.x, $0)) }
        return (du, dv)
    }

    /// The unit normal along ∂P/∂u × ∂P/∂v; at a degenerate point, taken just inside.
    func normal(_ uv: Vec2) -> Vec3 {
        var (du, dv) = derivatives(uv)
        var n = cross(du, dv)
        if length(n) < 1e-14 * max(1, size * size) {
            // On a pole or a collapsed edge: step towards the middle of the domain.
            let centre = Vec2((uRange.lowerBound + uRange.upperBound) / 2, (vRange.lowerBound + vRange.upperBound) / 2)
            let inside = uv + (centre - uv) * 1e-4
            (du, dv) = derivatives(inside)
            n = cross(du, dv)
        }
        return normalized(n)
    }

    // MARK: Projection

    /// The parameters of the surface point nearest to p, starting from `seed` if given.
    func parameters(_ p: Vec3, seed: Vec2? = nil) -> Vec2 {
        if isExhausted { return seed ?? Vec2(uRange.lowerBound, vRange.lowerBound) }
        let tolerance = size * 1e-9
        if let seed {
            let result = newton(p, from: Vec2(wrap(seed.x, uRange, uPeriod), wrap(seed.y, vRange, vPeriod)))
            if distance(point(result), p) <= max(tolerance * 1e3, size * 1e-6) { return result }
        }
        // Search a grid of samples, a few per knot span, then polish the best.
        // Three samples per span at least, so that a long coiled surface is not mistaken for
        // its neighbouring turn; the product is capped.
        var uSamples = max(8, (uCount - uDegree) * 3 + 1)
        var vSamples = max(8, (vCount - vDegree) * 3 + 1)
        while uSamples * vSamples > 10_000 {
            if uSamples >= vSamples { uSamples = uSamples * 3 / 4 } else { vSamples = vSamples * 3 / 4 }
        }
        var best = Vec2(uRange.lowerBound, vRange.lowerBound)
        var bestDistance = Double.infinity
        for i in 0...uSamples {
            let u = uRange.lowerBound + (uRange.upperBound - uRange.lowerBound) * Double(i) / Double(uSamples)
            for j in 0...vSamples {
                let v = vRange.lowerBound + (vRange.upperBound - vRange.lowerBound) * Double(j) / Double(vSamples)
                let d = distance(point(Vec2(u, v)), p)
                if d < bestDistance {
                    bestDistance = d
                    best = Vec2(u, v)
                }
            }
        }
        return newton(p, from: best)
    }

    /// Gauss–Newton steps towards the nearest point, kept inside the domain.
    private func newton(_ p: Vec3, from start: Vec2) -> Vec2 {
        var uv = start
        var current = distance(point(uv), p)
        for _ in 0..<24 {
            let s = point(uv)
            let r = p - s
            let (du, dv) = derivatives(uv)
            let a = dot(du, du), b = dot(du, dv), c = dot(dv, dv)
            let det = a * c - b * b
            guard abs(det) > 1e-300 else { break }
            let ru = dot(du, r), rv = dot(dv, r)
            var step = Vec2((c * ru - b * rv) / det, (a * rv - b * ru) / det)
            guard step.x.isFinite, step.y.isFinite else { break }
            // Halve the step until it gets closer.
            var next = uv
            var nextDistance = current
            for _ in 0..<8 {
                let candidate = Vec2(wrap(uv.x + step.x, uRange, uPeriod), wrap(uv.y + step.y, vRange, vPeriod))
                let d = distance(point(candidate), p)
                if d < current {
                    next = candidate
                    nextDistance = d
                    break
                }
                step *= 0.5
            }
            if nextDistance >= current { break }
            let moved = abs(next.x - uv.x) + abs(next.y - uv.y)
            uv = next
            current = nextDistance
            if moved < 1e-14 * (1 + abs(uv.x) + abs(uv.y)) || current < size * 1e-12 { break }
        }
        return uv
    }
}

/// Work a file may cause, counted in basis-function products.
final class WorkBudget {
    var remaining: Int
    init(_ amount: Int) { remaining = amount }
}
