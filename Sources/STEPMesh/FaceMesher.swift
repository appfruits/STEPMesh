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
        let sameSense = face.bool(3)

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
        guard !loops.isEmpty else { return .failure(Unsupported("face without loops")) }

        let rings: [[RingPoint]]
        switch assemble(loops: loops, outer: outer, surface: surface) {
        case .success(let r): rings = r
        case .failure(let reason): return .failure(reason)
        }

        var points: [Vec2] = []
        var positions: [Vec3] = []
        var uvs: [Vec2] = []
        var ringIndices: [[Int]] = []
        let metric = surface.metric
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
        let refine: ((Vec2, Vec2) -> Bool)? = surface.isFlat ? nil : { a, b in
            // Too long when the middle of the chord is too far from the surface, or the
            // surface turns too much between its ends.
            let ua = a / metric, ub = b / metric
            let pa = surface.point(ua), pb = surface.point(ub)
            let pm = surface.point((ua + ub) / 2)
            if distance((pa + pb) / 2, pm) > tolerance { return true }
            let turn = acos(max(-1, min(1, dot(surface.normal(ua), surface.normal(ub)))))
            return turn > maxAngle && distance(pa, pb) > tolerance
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
        if outIndices.isEmpty && !isSliver { return .failure(Unsupported("face came out empty")) }
        return .success(FaceMesh(positions: outPositions, normals: outNormals, indices: outIndices))
    }

    // MARK: Loops in (u, v)

    /// Maps the loops into (u, v). On a surface that closes around, loops are unwrapped, and
    /// loops that go once around the surface are cut at a seam and joined into one ring.
    private func assemble(loops: [[Vec3]], outer: Int?, surface: Surface) -> Result<[[RingPoint]], Unsupported> {
        guard let period = surface.uPeriod else {
            return .success(loops.map { loop in loop.map { RingPoint(uv: surface.parameters($0), p: $0) } })
        }
        // Unwrap each loop and see how far around it goes.
        var unwrapped: [[RingPoint]] = []
        var turns: [Double] = []
        for loop in loops {
            var ring: [RingPoint] = []
            ring.reserveCapacity(loop.count)
            var previous: Double?
            for p in loop {
                var uv = surface.parameters(p)
                if let previous {
                    uv.x += ((previous - uv.x) / period).rounded() * period
                }
                previous = uv.x
                ring.append(RingPoint(uv: uv, p: p))
            }
            var closing = ring[0].uv.x
            closing += ((ring[ring.count - 1].uv.x - closing) / period).rounded() * period
            turns.append(closing - ring[0].uv.x)
            unwrapped.append(ring)
        }
        let wrapping = turns.indices.filter { abs(turns[$0]) > period / 2 }
        let plain = turns.indices.filter { abs(turns[$0]) <= period / 2 }

        func span(_ ring: [RingPoint]) -> (Double, Double) {
            var low = Double.infinity, high = -Double.infinity
            for p in ring {
                low = min(low, p.uv.x)
                high = max(high, p.uv.x)
            }
            return (low, high)
        }
        func shifted(_ ring: [RingPoint], by d: Double) -> [RingPoint] {
            d == 0 ? ring : ring.map { RingPoint(uv: Vec2($0.uv.x + d, $0.uv.y), p: $0.p) }
        }

        if wrapping.isEmpty {
            // Bring the holes next to the outer loop.
            let reference = outer ?? plain.max { a, b in
                let sa = span(unwrapped[a]), sb = span(unwrapped[b])
                return sa.1 - sa.0 < sb.1 - sb.0
            } ?? 0
            let (low, high) = span(unwrapped[reference])
            let centre = (low + high) / 2
            var rings: [[RingPoint]] = []
            for (i, ring) in unwrapped.enumerated() {
                if i == reference {
                    rings.append(ring)
                } else {
                    let (a, b) = span(ring)
                    let k = (((a + b) / 2 - centre) / period).rounded()
                    rings.append(shifted(ring, by: -k * period))
                }
            }
            return .success(rings)
        }
        guard wrapping.count == 2 else {
            return .failure(Unsupported("\(wrapping.count) loops around \(surface.kind)"))
        }

        // A seam where no other loop lies.
        let holes = plain.map { span(unwrapped[$0]) }
        func isFree(_ s: Double) -> Bool {
            for (a, b) in holes {
                let k = ((s - a) / period).rounded(.down)
                let t = s - k * period  // t in [a, a + period)
                if t < b + 1e-9 { return false }
            }
            return true
        }
        var seam = unwrapped[wrapping[0]][0].uv.x
        if !isFree(seam) {
            for (_, b) in holes where isFree(b + 1e-6 * period) {
                seam = b + 1e-6 * period
                break
            }
        }

        var chains: [[RingPoint]] = []
        for w in wrapping {
            chains.append(cut(unwrapped[w], turn: turns[w], at: seam, period: period))
        }
        func increasing(_ c: [RingPoint]) -> Bool { c[c.count - 1].uv.x > c[0].uv.x }
        if increasing(chains[0]) == increasing(chains[1]) {
            chains[1] = chains[1].reversed().map { RingPoint(uv: Vec2($0.uv.x, $0.uv.y), p: $0.p) }
            // A reversed chain runs from seam + period to seam or back; move it onto the same span.
            let (low, _) = span(chains[1])
            chains[1] = shifted(chains[1], by: seam - low)
        }
        var rings: [[RingPoint]] = [chains[0] + chains[1]]
        for i in plain {
            let (a, _) = span(unwrapped[i])
            let k = ((a - seam) / period).rounded(.down)
            rings.append(shifted(unwrapped[i], by: -k * period))
        }
        return .success(rings)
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
            let k = ((low - seam) / period).rounded(.up)
            let t = seam + k * period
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
        // Drop repeated points where the cut fell on a vertex.
        var cleaned: [RingPoint] = []
        for p in chain {
            if let last = cleaned.last, abs(last.uv.x - p.uv.x) < 1e-12, abs(last.uv.y - p.uv.y) < 1e-12 { continue }
            cleaned.append(p)
        }
        let start = turn > 0 ? seam : seam + period
        return cleaned.map { RingPoint(uv: Vec2($0.uv.x + start - target, $0.uv.y), p: $0.p) }
    }
}

extension Surface {
    var kind: String {
        switch self {
        case .plane: "PLANE"
        case .cylinder: "CYLINDRICAL_SURFACE"
        }
    }
}
