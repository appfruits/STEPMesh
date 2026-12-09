import Foundation

/// Turns one face into triangles: its loops go into the surface's (u, v) parameters, the region
/// between them is triangulated there, and the triangles are carried back onto the surface.
struct FaceMesher {
    let interpreter: Interpreter

    private struct RingPoint {
        var uv: Vec2
        var p: Vec3
    }

    func mesh(face id: Int) -> Result<FaceMesh, Unsupported> {
        guard let face = interpreter.file.record(id), face.name == "ADVANCED_FACE" || face.name == "FACE_SURFACE" else {
            return .failure(Unsupported("face \(interpreter.file[id]?.name ?? "?")"))
        }
        let surface: Surface
        switch interpreter.surface(face.reference(2)) {
        case .success(let s): surface = s
        case .failure(let reason): return .failure(reason)
        }
        // The face's sense, taken against our parameters (which may run the other way).
        let sameSense = face.bool(3) != surface.reversesOrientation

        // The loops as points in 3D.
        var loops: [[Vec3]] = []
        var outer: Int?
        for bound in face.references(1) {
            guard let b = interpreter.file.record(bound) else { continue }
            guard let loop = interpreter.file.record(b.reference(1)) else { continue }
            switch loop.name {
            case "EDGE_LOOP":
                var points: [Vec3] = []
                for oriented in loop.references(1) {
                    guard let oe = interpreter.file.record(oriented), oe.name == "ORIENTED_EDGE", let edge = oe.reference(3) else {
                        return .failure(Unsupported("loop edge"))
                    }
                    switch interpreter.edgePoints(edge) {
                    case .failure(let reason): return .failure(reason)
                    case .success(var edgePoints):
                        if !oe.bool(4) { edgePoints.reverse() }
                        if let last = points.last, let first = edgePoints.first, last == first {
                            points.removeLast()
                        }
                        points += edgePoints
                    }
                }
                if points.count > 1, points.first == points.last { points.removeLast() }
                // With the bound's orientation applied, the face lies to the left of the loop
                // seen from the side the face's normal points to.
                if !b.bool(2) { points.reverse() }
                if points.count >= 2 {
                    if b.name == "FACE_OUTER_BOUND" { outer = loops.count }
                    loops.append(points)
                }
            case "POLY_LOOP":
                let points = loop.references(1).compactMap { interpreter.point($0) }
                if points.count >= 3 {
                    if b.name == "FACE_OUTER_BOUND" { outer = loops.count }
                    loops.append(points)
                }
            case "VERTEX_LOOP":
                // A loop shrunk to a point, as at the apex of a cone: nothing to bound.
                continue
            default:
                return .failure(Unsupported("loop \(loop.name)"))
            }
        }
        let rings: [[RingPoint]]
        if loops.isEmpty {
            // A face without edges covers the whole of a closed surface.
            guard let whole = wholeSurface(surface) else { return .failure(Unsupported("face without loops")) }
            rings = [whole]
        } else {
            switch assemble(loops: loops, outer: outer, surface: surface, sameSense: sameSense, trace: Interpreter.traceFace == id) {
            case .success(let r): rings = r
            case .failure(let reason): return .failure(reason)
            }
        }

        var points: [Vec2] = []
        var positions: [Vec3] = []
        var uvs: [Vec2] = []
        var ringIndices: [[Int]] = []
        var metric = surface.metric(for: rings.flatMap { $0.map(\.uv) })
        var gridSpacing: Vec2?
        if case .bspline(let b) = surface, let spacing = bsplineSpacing(b, rings: rings, metric: metric) {
            // Triangulate where the spacing the surface needs is the same both ways: a thin
            // wire wants points close around it and far apart along it.
            // Stretched at most so far that the triangulation stays well conditioned.
            var m = Vec2(1 / spacing.x, 1 / spacing.y)
            let ratio = max(m.x, m.y) / min(m.x, m.y)
            let limit = 10_000.0
            if ratio > limit {
                if m.x > m.y { m.x = m.y * limit } else { m.y = m.x * limit }
            }
            gridSpacing = spacing
            metric = m
        }
        for ring in rings {
            var indices: [Int] = []
            for point in ring {
                indices.append(points.count)
                points.append(point.uv * metric)
                uvs.append(point.uv)
                positions.append(point.p)
            }
            ringIndices.append(indices)
        }
        // Points inside the face on a grid as fine as the surface's curvature asks for.
        let grid = gridPoints(rings: rings, surface: surface, metric: metric, spacing: gridSpacing)
        if Interpreter.debug { FileHandle.standardError.write("  face #\(id): \(points.count) boundary points, \(grid.count) grid points\n".data(using: .utf8)!) }
        for uv in grid {
            points.append(uv * metric)
            uvs.append(uv)
            positions.append(surface.point(uv))
        }
        let tolerance = interpreter.tolerance
        // A face narrower than the tolerance (two edges that coincide once sampled) has nothing
        // to show: it is done, with no triangles.
        let isSliver = ringIndices.allSatisfy { ring in
            var area = 0.0, perimeter = 0.0
            for k in 0..<ring.count {
                let a = points[ring[k]], b = points[ring[(k + 1) % ring.count]]
                area += a.x * b.y - b.x * a.y
                perimeter += length(b - a)
            }
            return abs(area) / 2 <= tolerance * perimeter
        }
        let maxAngle = interpreter.options.angularDeflection
        let poleValues = surface.poles.map(\.v)
        let traceRefine = Interpreter.traceFace == id
        let refine: ((Vec2, Vec2) -> Vec2?)? = surface.isFlat ? nil : { a, b in
            // Too long when the middle of the chord is too far from the surface, or the
            // surface turns too much between its ends. Then split it in the middle.
            var ua = a / metric, ub = b / metric
            // A point on a pole stands for the whole pole: take it at the other end's u.
            let aOnPole = poleValues.contains { abs($0 - ua.y) < 1e-9 }
            let bOnPole = poleValues.contains { abs($0 - ub.y) < 1e-9 }
            if aOnPole && bOnPole { return nil }
            if aOnPole { ua.x = ub.x }
            if bOnPole { ub.x = ua.x }
            let pa = surface.point(ua), pb = surface.point(ub)
            let um = (ua + ub) / 2
            let pm = surface.point(um)
            let deviation = distance((pa + pb) / 2, pm)
            let turn = acos(max(-1, min(1, dot(surface.normal(ua), surface.normal(ub)))))
            guard deviation > tolerance || (turn > maxAngle && distance(pa, pb) > tolerance) else { return nil }
            if traceRefine { FileHandle.standardError.write("    split \(ua) \(ub) dev \(deviation) turn \(turn) len \(distance(pa, pb))\n".data(using: .utf8)!) }
            return um * metric
        }
        let result = Triangulator.triangulate(points: points, rings: ringIndices, refine: refine)
        if ProcessInfo.processInfo.environment["STEPMESH_DUMP_FACE"] == String(id), let folder = ProcessInfo.processInfo.environment["STEPMESH_DUMP"] {
            let rings = ringIndices.map { $0.map { [points[$0].x, points[$0].y] } }
            let tris = result?.triangles ?? []
            if let data = try? JSONSerialization.data(withJSONObject: ["rings": rings, "triangles": tris]) {
                try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("face-\(id)-full.json"))
            }
        }
        if isSliver && (result?.triangles.isEmpty ?? true) {
            return .success(FaceMesh(positions: [], normals: [], indices: []))
        }
        guard let result else {
            if let folder = ProcessInfo.processInfo.environment["STEPMESH_DUMP"] {
                let rings = ringIndices.map { $0.map { [points[$0].x, points[$0].y] } }
                if let data = try? JSONSerialization.data(withJSONObject: rings) {
                    try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("face-\(id).json"))
                }
            }
            return .failure(Unsupported("triangulation failed"))
        }
        // Points the triangulator added where ring edges crossed.
        for extra in result.added {
            points.append(points[extra.a] + (points[extra.b] - points[extra.a]) * extra.t)
            let uv = uvs[extra.a] + (uvs[extra.b] - uvs[extra.a]) * extra.t
            uvs.append(uv)
            if extra.refinement {
                let uv = extra.position / metric
                uvs[uvs.count - 1] = uv
                points[points.count - 1] = extra.position
                positions.append(surface.point(uv))
            } else {
                positions.append(positions[extra.a] + (positions[extra.b] - positions[extra.a]) * extra.t)
            }
        }
        let flip = !sameSense
        // Keep only the points the triangles use.
        var remap = [Int](repeating: -1, count: points.count)
        var outPositions: [Vec3] = []
        var outNormals: [Vec3] = []
        var outIndices: [Int] = []
        outIndices.reserveCapacity(result.triangles.count)
        for k in stride(from: 0, to: result.triangles.count, by: 3) {
            var tri = [result.triangles[k], result.triangles[k + 1], result.triangles[k + 2]]
            if flip { tri.swapAt(1, 2) }
            for i in tri {
                if remap[i] < 0 {
                    remap[i] = outPositions.count
                    outPositions.append(positions[i])
                    let n = surface.normal(uvs[i])
                    outNormals.append(flip ? -n : n)
                }
                outIndices.append(remap[i])
            }
        }
        if case .bspline(let b) = surface, b.isExhausted {
            return .failure(Unsupported("B-spline surface too costly"))
        }
        if outIndices.isEmpty && !isSliver { return .failure(Unsupported("face came out empty")) }
        return .success(FaceMesh(positions: outPositions, normals: outNormals, indices: outIndices))
    }

    // MARK: Points inside

    /// The angle a facet may span on a circle of this radius.
    private func step(radius: Double) -> Double {
        var step = maxAngle
        if radius > tolerance { step = min(step, 2 * acos(max(-1, 1 - tolerance / radius))) }
        return max(step, 1e-3)
    }

    /// Grid points strictly inside the rings, away from their edges, on surfaces curved both
    /// ways. Surfaces straight along v (cylinders, cones) need none: refining edges is enough.
    private func gridPoints(rings: [[RingPoint]], surface: Surface, metric: Vec2, spacing: Vec2?) -> [Vec2] {
        let wantedU: Double, wantedV: Double
        switch surface {
        case _ where spacing != nil:
            wantedU = spacing!.x
            wantedV = spacing!.y
        case .sphere(_, let r):
            wantedU = step(radius: r)
            wantedV = wantedU
        case .torus(_, let major, let minor):
            wantedU = step(radius: major + minor)
            wantedV = step(radius: minor)
        default:
            return []
        }
        var low = Vec2(repeating: .infinity), high = Vec2(repeating: -.infinity)
        var segments: [(Vec2, Vec2)] = []
        for ring in rings {
            for k in 0..<ring.count {
                let a = ring[k].uv, b = ring[(k + 1) % ring.count].uv
                segments.append((a, b))
                low = pointwiseMin(low, a)
                high = pointwiseMax(high, a)
            }
        }
        // Counted in floating point and bounded before any conversion: the input is untrusted.
        var c = ((high.x - low.x) / wantedU).rounded(.up), r = ((high.y - low.y) / wantedV).rounded(.up)
        guard c.isFinite, r.isFinite, c >= 2, r >= 2 else { return [] }
        if c * r > 4000 {
            // Coarser than asked: refinement fills in where needed.
            let f = (c * r / 4000).squareRoot()
            c = max(2, (c / f).rounded(.down))
            r = max(2, (r / f).rounded(.down))
        }
        var columns = Int(min(c, 4000)), rows = Int(min(r, 4000))
        columns = max(columns, 2)
        rows = max(rows, 2)
        let du = (high.x - low.x) / Double(columns), dv = (high.y - low.y) / Double(rows)
        // The edge-distance test costs cells × segments: skip the grid where that grows too
        // large; refining edges still follows the surface there.
        guard columns >= 2, rows >= 2, columns * rows < 200_000,
              Double(columns) * Double(rows) * Double(segments.count) < 20_000_000 else { return [] }
        // Keep clear of the edges by a share of the spacing, measured with the metric.
        let margin = 0.45 * min(du * metric.x, dv * metric.y)
        var out: [Vec2] = []
        for j in 1..<rows {
            let v = low.y + (high.y - low.y) * Double(j) / Double(rows)
            // Crossings of this row with the rings: inside between odd and even ones.
            var crossings: [Double] = []
            for (a, b) in segments where (a.y <= v) != (b.y <= v) {
                crossings.append(a.x + (v - a.y) / (b.y - a.y) * (b.x - a.x))
            }
            crossings.sort()
            var k = 0
            while k + 1 < crossings.count {
                let from = crossings[k], to = crossings[k + 1]
                k += 2
                let first = Int(((from - low.x) / du).rounded(.up)), last = Int(((to - low.x) / du).rounded(.down))
                guard first <= last else { continue }
                for i in first...last {
                    let p = Vec2(low.x + Double(i) * du, v)
                    if p.x <= from || p.x >= to { continue }
                    if isNear(p, segments, metric: metric, margin: margin) { continue }
                    out.append(p)
                }
            }
        }
        return out
    }

    /// The spacing in (u, v) a B-spline face needs each way: the arc a facet may span on a
    /// typical radius of curvature along u and along v, found between samples over the face.
    /// Nil where the face is flat both ways.
    private func bsplineSpacing(_ b: BSplineSurface, rings: [[RingPoint]], metric: Vec2) -> Vec2? {
        var low = Vec2(repeating: .infinity), high = Vec2(repeating: -.infinity)
        for ring in rings { for p in ring { low = pointwiseMin(low, p.uv); high = pointwiseMax(high, p.uv) } }
        guard low.x < high.x, low.y < high.y else { return nil }
        // Two samples per knot span at least, so that a long coiled surface is not sampled
        // between its turns.
        let uSpans = Double(b.uCount - b.uDegree) * min(1, (high.x - low.x) / (b.uRange.upperBound - b.uRange.lowerBound))
        let vSpans = Double(b.vCount - b.vDegree) * min(1, (high.y - low.y) / (b.vRange.upperBound - b.vRange.lowerBound))
        let nu = min(64, max(8, Int((uSpans * 2).rounded(.up))))
        let nv = min(64, max(8, Int((vSpans * 2).rounded(.up))))
        var points: [[Vec3]] = []
        var normals: [[Vec3]] = []
        for i in 0...nu {
            var prow: [Vec3] = [], nrow: [Vec3] = []
            for j in 0...nv {
                let uv = low + (high - low) * Vec2(Double(i) / Double(nu), Double(j) / Double(nv))
                prow.append(b.point(uv))
                nrow.append(b.normal(uv))
            }
            points.append(prow)
            normals.append(nrow)
        }
        // Per direction: parameter per length there, and the radius of the bend.
        func typical(_ di: Int, _ dj: Int) -> (radius: Double, parameterPerLength: Double)? {
            var radii: [Double] = []
            var rates: [Double] = []
            let dp = di == 1 ? (high.x - low.x) / Double(nu) : (high.y - low.y) / Double(nv)
            for i in 0...nu {
                for j in 0...nv where i + di <= nu && j + dj <= nv {
                    let d = distance(points[i][j], points[i + di][j + dj])
                    guard d > 0 else { continue }
                    rates.append(dp / d)
                    let angle = acos(max(-1, min(1, dot(normals[i][j], normals[i + di][j + dj]))))
                    if angle > 1e-6 { radii.append(d / angle) }
                }
            }
            guard !rates.isEmpty else { return nil }
            rates.sort()
            radii.sort()
            // A typical bend, not the tightest: refinement adds points where the face bends more.
            let radius = radii.count >= 4 ? max(radii[radii.count / 4], tolerance) : .infinity
            return (radius, rates[rates.count / 2])
        }
        guard let along = typical(1, 0), let across = typical(0, 1) else { return nil }
        if along.radius == .infinity && across.radius == .infinity { return nil }
        func spacing(_ t: (radius: Double, parameterPerLength: Double), extent: Double) -> Double {
            guard t.radius.isFinite else { return extent }
            return min(extent, step(radius: t.radius) * t.radius * t.parameterPerLength)
        }
        let su = spacing(along, extent: high.x - low.x), sv = spacing(across, extent: high.y - low.y)
        guard su > 0, sv > 0, su.isFinite, sv.isFinite else { return nil }
        return Vec2(su, sv)
    }

    private func isNear(_ p: Vec2, _ segments: [(Vec2, Vec2)], metric: Vec2, margin: Double) -> Bool {
        let q = p * metric
        for (a, b) in segments {
            let sa = a * metric, sb = b * metric
            let d = sb - sa
            let l = dot(d, d)
            let t = l > 0 ? max(0, min(1, dot(q - sa, d) / l)) : 0
            let closest = sa + d * t
            if length(q - closest) < margin { return true }
        }
        return false
    }

    // MARK: Loops in (u, v)

    private var tolerance: Double { interpreter.tolerance }
    private var maxAngle: Double { interpreter.options.angularDeflection }

    /// Maps the loops into (u, v). On surfaces that close around, loops are unwrapped; loops
    /// that go once around are cut at a seam and joined with each other or with a pole.
    private func assemble(loops: [[Vec3]], outer: Int?, surface: Surface, sameSense: Bool, trace: Bool = false) -> Result<[[RingPoint]], Unsupported> {
        // Parameters, with points on a pole spread along the pole between their neighbours.
        let poles = surface.poles
        let poleTolerance = max(tolerance * 1e-2, 1e-9)
        var rings: [[RingPoint]] = []
        // Per ring, where the first pole's second point is: there u may jump by a whole turn.
        var poleJumps: [Int?] = []
        for loop in loops {
            let n = loop.count
            // Each point's parameters seed the search for the next one.
            var raw: [Vec2] = []
            raw.reserveCapacity(n)
            for p in loop { raw.append(surface.parameters(p, seed: raw.last)) }
            if trace {
                let residuals = zip(loop, raw).map { distance(surface.point($1), $0) }
                FileHandle.standardError.write("  projection residual max \(residuals.max() ?? 0) at \(residuals.firstIndex(of: residuals.max() ?? 0) ?? -1) of \(n)\n".data(using: .utf8)!)
            }
            let pole: [Int?] = loop.map { p in poles.indices.first { distance(p, poles[$0].point) < poleTolerance } }
            if pole.allSatisfy({ $0 != nil }) { continue }
            var ring: [RingPoint] = []
            var jump: Int?
            for i in 0..<n {
                guard let k = pole[i] else {
                    ring.append(RingPoint(uv: raw[i], p: loop[i]))
                    continue
                }
                if jump == nil { jump = ring.count + 1 }
                var before = (i + n - 1) % n
                while pole[before] != nil { before = (before + n - 1) % n }
                var after = (i + 1) % n
                while pole[after] != nil { after = (after + 1) % n }
                ring.append(RingPoint(uv: Vec2(raw[before].x, poles[k].v), p: loop[i]))
                ring.append(RingPoint(uv: Vec2(raw[after].x, poles[k].v), p: loop[i]))
            }
            rings.append(ring)
            poleJumps.append(jump)
        }
        guard !rings.isEmpty else { return .failure(Unsupported("face without loops")) }

        // Unwrap along each axis that closes around.
        var uTurns = [Double](repeating: 0, count: rings.count)
        var vTurns = [Double](repeating: 0, count: rings.count)
        for i in rings.indices {
            if let period = surface.uPeriod {
                uTurns[i] = unwrap(&rings[i], axis: 0, period: period)
                // A loop that goes around and through a pole goes around along the pole: it is
                // closed in (u, v) once the pole spans the turn.
                if abs(uTurns[i]) > period / 2, let jump = poleJumps[i], jump < rings[i].count {
                    let turn = uTurns[i]
                    for j in jump..<rings[i].count { rings[i][j].uv.x -= turn }
                    uTurns[i] = 0
                }
            }
            if let period = surface.vPeriod { vTurns[i] = unwrap(&rings[i], axis: 1, period: period) }
        }
        if trace {
            if case .bspline(let b) = surface {
                FileHandle.standardError.write("  bspline u \(b.uRange) v \(b.vRange) periods \(String(describing: b.uPeriod)) \(String(describing: b.vPeriod)) poles \(b.poles.map(\.v)) swapped \(b.swapped)\n".data(using: .utf8)!)
                for v in stride(from: b.vRange.lowerBound, through: b.vRange.upperBound, by: (b.vRange.upperBound - b.vRange.lowerBound) / 4) {
                    let row = stride(from: b.uRange.lowerBound, through: b.uRange.upperBound, by: (b.uRange.upperBound - b.uRange.lowerBound) / 4).map { b.point(Vec2($0, v)) }
                    FileHandle.standardError.write("   v \(v): \(row.map { "(\(String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z)))" }.joined(separator: " "))\n".data(using: .utf8)!)
                }
            }
            for (i, ring) in rings.enumerated() {
                let us = ring.map(\.uv.x), vs = ring.map(\.uv.y)
                FileHandle.standardError.write("  loop \(i): \(ring.count) points, u \(us.min()!)…\(us.max()!) v \(vs.min()!)…\(vs.max()!) turns \(uTurns[i]) \(vTurns[i])\n".data(using: .utf8)!)
            }
        }
        let aroundU = surface.uPeriod.map { p in uTurns.contains { abs($0) > p / 2 } } ?? false
        let aroundV = surface.vPeriod.map { p in vTurns.contains { abs($0) > p / 2 } } ?? false
        let reference = outer ?? rings.indices.max { span(rings[$0], 0).width < span(rings[$1], 0).width } ?? 0

        if aroundU && aroundV {
            return .failure(Unsupported("loops around both ways on \(surface.kind)"))
        }
        if aroundU {
            return closeAround(rings, turns: uTurns, period: surface.uPeriod!, otherPeriod: surface.vPeriod,
                               poles: poles.map(\.v), interiorLeft: sameSense, surface: surface, swapped: false)
        }
        if aroundV {
            // Work with u and v swapped, then swap back.
            let swapped = rings.map { ring in ring.map { RingPoint(uv: Vec2($0.uv.y, $0.uv.x), p: $0.p) } }
            return closeAround(swapped, turns: vTurns, period: surface.vPeriod!, otherPeriod: surface.uPeriod,
                               poles: [], interiorLeft: !sameSense, surface: surface, swapped: true)
                .map { rings in rings.map { ring in ring.map { RingPoint(uv: Vec2($0.uv.y, $0.uv.x), p: $0.p) } } }
        }
        // Nothing goes around: bring the other loops next to the reference loop.
        var out: [[RingPoint]] = []
        for (i, ring) in rings.enumerated() {
            var r = ring
            if i != reference {
                for (axis, period) in [(0, surface.uPeriod), (1, surface.vPeriod)] {
                    guard let period else { continue }
                    let centre = span(rings[reference], axis).centre
                    r = shifted(r, axis: axis, by: -((span(r, axis).centre - centre) / period).rounded() * period)
                }
            }
            out.append(r)
        }
        return .success(out)
    }

    /// Makes one parameter continuous along a loop; returns how far it goes in one round.
    private func unwrap(_ ring: inout [RingPoint], axis: Int, period: Double) -> Double {
        for i in 1..<ring.count {
            ring[i].uv[axis] += ((ring[i - 1].uv[axis] - ring[i].uv[axis]) / period).rounded() * period
        }
        let first = ring[0].uv[axis], last = ring[ring.count - 1].uv[axis]
        let closing = first + ((last - first) / period).rounded() * period
        return closing - first
    }

    private func span(_ ring: [RingPoint], _ axis: Int) -> (low: Double, high: Double, width: Double, centre: Double) {
        var low = Double.infinity, high = -Double.infinity
        for p in ring {
            low = min(low, p.uv[axis])
            high = max(high, p.uv[axis])
        }
        return (low, high, high - low, (low + high) / 2)
    }

    private func shifted(_ ring: [RingPoint], axis: Int, by d: Double) -> [RingPoint] {
        guard d != 0 else { return ring }
        return ring.map { var q = $0; q.uv[axis] += d; return q }
    }

    /// Joins loops that go once around along axis 0: two of them are cut at a seam and joined
    /// into one ring; a single one is closed along a pole.
    private func closeAround(_ rings: [[RingPoint]], turns: [Double], period: Double, otherPeriod: Double?, poles: [Double],
                             interiorLeft: Bool, surface: Surface, swapped: Bool) -> Result<[[RingPoint]], Unsupported> {
        let pointAt: (Vec2) -> Vec3 = { uv in surface.point(swapped ? Vec2(uv.y, uv.x) : uv) }
        // On B-spline surfaces, lines through (u, v) start with two pieces per knot span crossed.
        let pieces: (Vec2, Vec2) -> Int = { a, b in
            guard case .bspline(let s) = surface else { return 1 }
            let d = swapped ? Vec2(abs(b.y - a.y), abs(b.x - a.x)) : Vec2(abs(b.x - a.x), abs(b.y - a.y))
            let spanU = (s.uRange.upperBound - s.uRange.lowerBound) / Double(s.uCount - s.uDegree)
            let spanV = (s.vRange.upperBound - s.vRange.lowerBound) / Double(s.vCount - s.vDegree)
            let n = 2 * (d.x / spanU + d.y / spanV)
            return n.isFinite ? max(1, min(512, Int(n.rounded(.up)))) : 1
        }
        let wrapping = turns.indices.filter { abs(turns[$0]) > period / 2 }
        let plain = turns.indices.filter { abs(turns[$0]) <= period / 2 }

        // A seam where no other loop lies.
        let holes = plain.map { span(rings[$0], 0) }
        func isFree(_ s: Double) -> Bool {
            for hole in holes {
                let t = s - ((s - hole.low) / period).rounded(.down) * period
                if t < hole.high + 1e-9 { return false }
            }
            return true
        }
        var seam = rings[wrapping[0]][0].uv.x
        if !isFree(seam) {
            for hole in holes where isFree(hole.high + 1e-6 * period) {
                seam = hole.high + 1e-6 * period
                break
            }
        }
        var chains = wrapping.map { cut(rings[$0], turn: turns[$0], at: seam, period: period) }
        func increasing(_ c: [RingPoint]) -> Bool { c[c.count - 1].uv.x > c[0].uv.x }

        var ring: [RingPoint]
        switch chains.count {
        case 2:
            if increasing(chains[0]) == increasing(chains[1]) {
                chains[1].reverse()
            }
            if let otherPeriod {
                // Keep both chains on the same turn of the other parameter.
                let d = span(chains[1], 1).centre - span(chains[0], 1).centre
                chains[1] = shifted(chains[1], axis: 1, by: -(d / otherPeriod).rounded() * otherPeriod)
            }
            ring = chains[0]
            let a0 = chains[0][chains[0].count - 1].uv, b0 = chains[1][0].uv
            ring += seamPoints(from: a0, to: b0, pointAt: pointAt, pieces: pieces(a0, b0))
            ring += chains[1]
            let a1 = chains[1][chains[1].count - 1].uv, b1 = chains[0][0].uv
            ring += seamPoints(from: a1, to: b1, pointAt: pointAt, pieces: pieces(a1, b1))
        case 1:
            let chain = chains[0]
            let above = increasing(chain) == interiorLeft
            let (low, high, _, _) = span(chain, 1)
            let candidates = above ? poles.filter { $0 >= high - 1e-9 } : poles.filter { $0 <= low + 1e-9 }
            guard let pole = above ? candidates.min() : candidates.max() else {
                return .failure(Unsupported("loop around \(surface.kind) without a pole"))
            }
            let first = chain[0].uv, last = chain[chain.count - 1].uv
            let a = Vec2(last.x, pole), b = Vec2(first.x, pole)
            ring = chain
            ring += seamPoints(from: last, to: a, pointAt: pointAt, pieces: pieces(last, a))
            ring += polePoints(from: a, to: b, pointAt: pointAt)
            ring += seamPoints(from: b, to: first, pointAt: pointAt, pieces: pieces(b, first))
        default:
            return .failure(Unsupported("\(chains.count) loops around \(surface.kind)"))
        }
        var out = [ring]
        let centre = span(ring, 1).centre
        for i in plain {
            var r = shifted(rings[i], axis: 0, by: -((span(rings[i], 0).low - seam) / period).rounded(.down) * period)
            if let otherPeriod {
                r = shifted(r, axis: 1, by: -((span(r, 1).centre - centre) / otherPeriod).rounded() * otherPeriod)
            }
            out.append(r)
        }
        return .success(out)
    }

    /// Opens a loop that goes once around at the seam: the result runs from the seam to the
    /// seam one period further, lying in [seam, seam + period].
    private func cut(_ loop: [RingPoint], turn: Double, at seam: Double, period: Double) -> [RingPoint] {
        let n = loop.count
        var extended = loop
        extended.append(RingPoint(uv: Vec2(loop[0].uv.x + turn, loop[0].uv.y), p: loop[0].p))
        var crossing = 0
        var target = seam
        var fraction = 0.0
        for j in 0..<n {
            let ua = extended[j].uv.x, ub = extended[j + 1].uv.x
            let low = min(ua, ub), high = max(ua, ub)
            let t = seam + ((low - seam) / period).rounded(.up) * period
            if t <= high {
                crossing = j
                target = t
                fraction = ub == ua ? 0 : (t - ua) / (ub - ua)
                break
            }
        }
        let a = extended[crossing], b = extended[crossing + 1]
        let x = RingPoint(uv: Vec2(target, a.uv.y + (b.uv.y - a.uv.y) * fraction), p: a.p + (b.p - a.p) * fraction)
        var chain: [RingPoint] = [x]
        for i in (crossing + 1)..<n { chain.append(loop[i]) }
        for i in 0...crossing { chain.append(RingPoint(uv: Vec2(loop[i].uv.x + turn, loop[i].uv.y), p: loop[i].p)) }
        chain.append(RingPoint(uv: Vec2(x.uv.x + turn, x.uv.y), p: x.p))
        var cleaned: [RingPoint] = []
        for p in chain {
            if let last = cleaned.last, abs(last.uv.x - p.uv.x) < 1e-12, abs(last.uv.y - p.uv.y) < 1e-12 { continue }
            cleaned.append(p)
        }
        let start = turn > 0 ? seam : seam + period
        return cleaned.map { RingPoint(uv: Vec2($0.uv.x + start - target, $0.uv.y), p: $0.p) }
    }

    /// Points strictly between a and b along a straight line in (u, v), as many as the surface
    /// needs there to stay within tolerance.
    private func seamPoints(from a: Vec2, to b: Vec2, pointAt: (Vec2) -> Vec3, pieces: Int = 1) -> [RingPoint] {
        if pieces > 1 {
            // Cut into pieces first: a long line on a coiled surface can have its middle on
            // the chord between its ends, and would never be split.
            var out: [RingPoint] = []
            for k in 0..<pieces {
                let pa = a + (b - a) * (Double(k) / Double(pieces))
                let pb = a + (b - a) * (Double(k + 1) / Double(pieces))
                if k > 0 { out.append(RingPoint(uv: pa, p: pointAt(pa))) }
                out += seamPoints(from: pa, to: pb, pointAt: pointAt)
            }
            return out
        }
        var out: [RingPoint] = []
        func split(_ ua: Vec2, _ pa: Vec3, _ ub: Vec2, _ pb: Vec3, _ depth: Int) {
            guard depth < 10 else { return }
            let um = (ua + ub) / 2
            let pm = pointAt(um)
            let deviation = distance((pa + pb) / 2, pm)
            let turn = acos(max(-1, min(1, dot(normalized(pm - pa), normalized(pb - pm))))) * 2
            if deviation > tolerance || (turn > maxAngle && distance(pa, pb) > tolerance) {
                split(ua, pa, um, pm, depth + 1)
                out.append(RingPoint(uv: um, p: pm))
                split(um, pm, ub, pb, depth + 1)
            }
        }
        split(a, pointAt(a), b, pointAt(b), 0)
        return out
    }

    /// Points from a to b inclusive along a pole, where every point is the same in 3D: spaced
    /// by the angle limit, so that the facets fan out around the pole.
    private func polePoints(from a: Vec2, to b: Vec2, pointAt: (Vec2) -> Vec3) -> [RingPoint] {
        let n = max(1, min(4096, Int((abs(b.x - a.x) / max(maxAngle, 1e-3)).rounded(.up))))
        let p = pointAt(a)
        return (0...n).map { k in RingPoint(uv: a + (b - a) * (Double(k) / Double(n)), p: p) }
    }

    /// The whole parameter range of a closed surface, for a face without edges.
    private func wholeSurface(_ surface: Surface) -> [RingPoint]? {
        let pointAt: (Vec2) -> Vec3 = { surface.point($0) }
        let corners: [Vec2]
        switch surface {
        case .sphere: corners = [Vec2(0, -.pi / 2), Vec2(2 * .pi, -.pi / 2), Vec2(2 * .pi, .pi / 2), Vec2(0, .pi / 2)]
        case .torus: corners = [Vec2(0, 0), Vec2(2 * .pi, 0), Vec2(2 * .pi, 2 * .pi), Vec2(0, 2 * .pi)]
        case .bspline(let b):
            let u = b.uRange, v = b.vRange
            corners = [Vec2(u.lowerBound, v.lowerBound), Vec2(u.upperBound, v.lowerBound), Vec2(u.upperBound, v.upperBound), Vec2(u.lowerBound, v.upperBound)]
        default: return nil
        }
        var ring: [RingPoint] = []
        for k in 0..<4 {
            let a = corners[k], b = corners[(k + 1) % 4]
            if a.y == b.y, surface.poles.contains(where: { $0.v == a.y }) {
                ring += polePoints(from: a, to: b, pointAt: pointAt).dropLast()
            } else {
                ring.append(RingPoint(uv: a, p: pointAt(a)))
                ring += seamPoints(from: a, to: b, pointAt: pointAt)
            }
        }
        return ring
    }
}
