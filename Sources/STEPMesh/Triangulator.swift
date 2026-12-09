import Foundation

/// Constrained Delaunay triangulation of polygons with holes.
///
/// Points are inserted one by one (Lawson flips), the rings' edges are then forced into the
/// triangulation by flipping the edges they cross (Sloan), and triangles are kept where they lie
/// inside an odd number of rings.
struct Triangulator {
    private var px: [Double] = []
    private var py: [Double] = []
    private var vertices: [Int] = []  // 3 per triangle, counter-clockwise
    private var neighbours: [Int] = []  // across edge (v[i], v[i+1]); -1 for none
    private var fixed: [Bool] = []
    private var vertexTriangle: [Int] = []
    private var last = 0
    private var superStart = 0
    private(set) var failed = false

    private mutating func fail(_ why: String, line: Int = #line) {
        if !failed && Interpreter.debug { FileHandle.standardError.write("  triangulator: \(why) (line \(line))\n".data(using: .utf8)!) }
        failed = true
    }

    /// Triangulates the inside of the rings. Points closer than a billionth of the extent are
    /// merged. Returns triangles as indices into `points`, counter-clockwise; nil if it failed.
    /// A point the triangulator added: on the segment between two other points (`a`, `b`, which
    /// may themselves be added points) at fraction `t`. Where two ring edges crossed, the point
    /// belongs on that segment; points added for refinement belong on the caller's surface.
    struct Added {
        var a: Int
        var b: Int
        var t: Double
        var refinement: Bool
        var position = Vec2.zero
    }

    private var added: [Added] = []
    private var origin = Vec2.zero
    private var lastRejection = 0
    private var scale = 1.0

    /// Triangulates the inside of the rings. Points closer than a billionth of the extent are
    /// merged. Returns triangles as indices: below `points.count` into `points`, from there on
    /// into `added`, whose entries say where those points lie. Triangles are counter-clockwise.
    ///
    /// `refine`, if given, is asked about the edges of the triangles inside, with their end
    /// points in the caller's coordinates; where it answers with a point, that point is added,
    /// until it is content. Such points appear in `added` with `refinement` set, `t` = 0 and
    /// `position` holding the point in the caller's coordinates.
    static func triangulate(points: [Vec2], rings: [[Int]], refine: ((Vec2, Vec2) -> Vec2?)? = nil) -> (triangles: [Int], added: [Added])? {
        guard points.count >= 3, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var minP = Vec2(repeating: .infinity)
        var maxP = Vec2(repeating: -.infinity)
        for p in points {
            minP = pointwiseMin(minP, p)
            maxP = pointwiseMax(maxP, p)
        }
        let extent = max(maxP.x - minP.x, maxP.y - minP.y)
        guard extent > 0, extent.isFinite else { return nil }
        let scale = 1 / extent

        var t = Triangulator()
        t.origin = minP
        t.scale = scale
        let all = points
        t.px = all.map { ($0.x - minP.x) * scale }
        t.py = all.map { ($0.y - minP.y) * scale }
        let n = all.count
        t.superStart = n
        t.px += [-50, 51, 0.5]
        t.py += [-50, -50, 51]
        t.vertexTriangle = [Int](repeating: -1, count: n + 3)
        t.vertices = [n, n + 1, n + 2]
        t.neighbours = [-1, -1, -1]
        t.fixed = [false, false, false]
        for v in n..<(n + 3) { t.vertexTriangle[v] = 0 }

        // Merge points that coincide.
        var representative = [Int](0..<n)
        var grid: [SIMD2<Int>: [Int]] = [:]
        let q = 1e-9
        for i in 0..<n {
            let key = SIMD2(Int((t.px[i] / q).rounded(.down)), Int((t.py[i] / q).rounded(.down)))
            var found = -1
            search: for dx in -1...1 {
                for dy in -1...1 {
                    for j in grid[key &+ SIMD2(dx, dy)] ?? [] where abs(t.px[j] - t.px[i]) <= q && abs(t.py[j] - t.py[i]) <= q {
                        found = j
                        break search
                    }
                }
            }
            if found >= 0 {
                representative[i] = found
            } else {
                grid[key, default: []].append(i)
            }
        }

        for i in 0..<n where representative[i] == i {
            if let other = t.insert(i), other != i {
                representative[i] = other
            }
            if t.failed { return nil }
        }
        for ring in rings {
            guard ring.count >= 2 else { continue }
            for k in 0..<ring.count {
                let a = representative[ring[k]]
                let b = representative[ring[(k + 1) % ring.count]]
                if a != b { t.insertConstraint(a, b, depth: 0) }
                if t.failed { return nil }
            }
        }
        var inside = t.classify()
        if let refine {
            t.refine(inside: &inside, limit: max(20_000, 4 * n), refine)
            if t.failed { return nil }
            // Refinement may stop part-way through a round: classify the final triangles.
            inside = t.classify()
        }
        var out: [Int] = []
        let triangleCount = t.vertices.count / 3
        // Added points follow the three corners of the enclosing triangle; number them on from n.
        func outside(_ v: Int) -> Int { v < n ? v : v - 3 }
        for tri in 0..<min(triangleCount, inside.count) where inside[tri] {
            let a = t.vertices[3 * tri], b = t.vertices[3 * tri + 1], c = t.vertices[3 * tri + 2]
            if (n..<(n + 3)).contains(a) || (n..<(n + 3)).contains(b) || (n..<(n + 3)).contains(c) { continue }
            out += [outside(a), outside(b), outside(c)]
        }
        return (out, t.added.map { Added(a: outside($0.a), b: outside($0.b), t: $0.t, refinement: $0.refinement, position: $0.position) })
    }

    /// Checks every neighbour link (for tests): returns a description of the first broken one.
    nonisolated(unsafe) static var validating = false

    private func brokenLink() -> String? {
        for t in 0..<(vertices.count / 3) {
            for i in 0..<3 {
                let u = n(t, i)
                guard u >= 0 else { continue }
                let a = v(t, i), b = v(t, i + 1)
                guard let j = edgeIndex(u, from: b, to: a) else { return "t\(t) edge \(i) (\(a),\(b)) → u\(u) has no edge back: \(v(u, 0)),\(v(u, 1)),\(v(u, 2))" }
                if n(u, j) != t { return "u\(u) edge \(j) points to \(n(u, j)), not t\(t)" }
                if f(u, j) != f(t, i) { return "fixed flags differ t\(t)/\(i) u\(u)/\(j)" }
                if orient(v(t, 0), v(t, 1), v(t, 2)) <= 0 { return "t\(t) not counter-clockwise" }
            }
        }
        return nil
    }

    private mutating func check(_ what: String) {
        guard Triangulator.validating, !failed, let broken = brokenLink() else { return }
        fail("after \(what): \(broken)")
    }

    // MARK: Predicates

    @inline(__always) private func orient(_ a: Int, _ b: Int, _ c: Int) -> Double {
        (px[b] - px[a]) * (py[c] - py[a]) - (py[b] - py[a]) * (px[c] - px[a])
    }

    @inline(__always) private func orient(_ a: Int, _ b: Int, x: Double, y: Double) -> Double {
        (px[b] - px[a]) * (y - py[a]) - (py[b] - py[a]) * (x - px[a])
    }

    /// Positive when d lies inside the circle through the counter-clockwise a, b, c.
    private func inCircle(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Double {
        let adx = px[a] - px[d], ady = py[a] - py[d]
        let bdx = px[b] - px[d], bdy = py[b] - py[d]
        let cdx = px[c] - px[d], cdy = py[c] - py[d]
        let ad = adx * adx + ady * ady
        let bd = bdx * bdx + bdy * bdy
        let cd = cdx * cdx + cdy * cdy
        return adx * (bdy * cd - bd * cdy) - ady * (bdx * cd - bd * cdx) + ad * (bdx * cdy - bdy * cdx)
    }

    @inline(__always) private func v(_ t: Int, _ i: Int) -> Int { vertices[3 * t + (i % 3)] }
    @inline(__always) private func n(_ t: Int, _ i: Int) -> Int { neighbours[3 * t + (i % 3)] }
    @inline(__always) private func f(_ t: Int, _ i: Int) -> Bool { fixed[3 * t + (i % 3)] }

    private mutating func set(_ t: Int, _ vs: (Int, Int, Int), _ ns: (Int, Int, Int), _ fs: (Bool, Bool, Bool)) {
        if 3 * t == vertices.count {
            vertices += [vs.0, vs.1, vs.2]
            neighbours += [ns.0, ns.1, ns.2]
            fixed += [fs.0, fs.1, fs.2]
        } else {
            vertices[3 * t] = vs.0; vertices[3 * t + 1] = vs.1; vertices[3 * t + 2] = vs.2
            neighbours[3 * t] = ns.0; neighbours[3 * t + 1] = ns.1; neighbours[3 * t + 2] = ns.2
            fixed[3 * t] = fs.0; fixed[3 * t + 1] = fs.1; fixed[3 * t + 2] = fs.2
        }
        vertexTriangle[vs.0] = t
        vertexTriangle[vs.1] = t
        vertexTriangle[vs.2] = t
    }

    private mutating func replaceNeighbour(_ t: Int, _ old: Int, _ new: Int) {
        guard t >= 0 else { return }
        for i in 0..<3 where neighbours[3 * t + i] == old {
            neighbours[3 * t + i] = new
            return
        }
    }

    private func edgeIndex(_ t: Int, from a: Int, to b: Int) -> Int? {
        for i in 0..<3 where v(t, i) == a && v(t, i + 1) == b { return i }
        return nil
    }

    // MARK: Insertion

    /// Adds points in the middle of inside edges the caller finds too long, round by round.
    private mutating func refine(inside: inout [Bool], limit: Int, _ splitPoint: (Vec2, Vec2) -> Vec2?) {
        let corners = superStart..<(superStart + 3)
        var budget = limit
        for _ in 0..<8 {
            var seen = Set<SIMD2<Int>>()
            var splits: [(Int, Int, Vec2)] = []
            for tri in 0..<(vertices.count / 3) where inside[tri] {
                for i in 0..<3 where !f(tri, i) {
                    let a = v(tri, i), b = v(tri, i + 1)
                    if corners.contains(a) || corners.contains(b) { continue }
                    let key = SIMD2(min(a, b), max(a, b))
                    if seen.contains(key) { continue }
                    seen.insert(key)
                    let pa = Vec2(px[a], py[a]) / scale + origin
                    let pb = Vec2(px[b], py[b]) / scale + origin
                    if let m = splitPoint(pa, pb) { splits.append((a, b, m)) }
                }
            }
            if Interpreter.debug { FileHandle.standardError.write("  refine round: \(splits.count) splits, \(vertices.count / 3) triangles\n".data(using: .utf8)!) }
            if splits.isEmpty { return }
            var insertedAny = false
            var outsideCount = 0, onFixed = 0, coincident = 0, inserted = 0
            defer { if Interpreter.debug { FileHandle.standardError.write("    inserted \(inserted), outside \(outsideCount), on border \(onFixed), coincident \(coincident)\n".data(using: .utf8)!) } }
            for (a, b, m) in splits {
                guard budget > 0 else { return }
                let p = px.count
                let local = (m - origin) * scale
                guard local.x.isFinite, local.y.isFinite else { continue }
                px.append(local.x)
                py.append(local.y)
                vertexTriangle.append(-1)
                // Points that would land outside the region, or on its border, are left out.
                let result = insert(p, avoidFixed: true, inside: inside)
                if result == nil, vertexTriangle[p] >= 0 {
                    insertedAny = true
                    budget -= 1
                    inserted += 1
                } else if result != nil {
                    coincident += 1
                } else if lastRejection == 1 {
                    outsideCount += 1
                } else {
                    onFixed += 1
                }
                // Inserted or not, the point keeps its number.
                added.append(Added(a: a, b: b, t: 0, refinement: true, position: m))
                if failed { return }
            }
            if !insertedAny { return }
            inside = classify()
        }
    }

    /// Inserts point p; returns the vertex it coincides with if it lands on one.
    /// With `avoidFixed`, a point that falls on a fixed edge is left out.
    private mutating func insert(_ p: Int, avoidFixed: Bool = false, inside: [Bool]? = nil) -> Int? {
        let x = px[p], y = py[p]
        var t = last
        var steps = 0
        let limit = vertices.count + 100
        walk: while true {
            steps += 1
            if steps > limit {
                // Walking went in circles (degenerate input): search all triangles.
                t = -1
                for c in 0..<(vertices.count / 3) {
                    if orient(v(c, 0), v(c, 1), x: x, y: y) >= -1e-15 && orient(v(c, 1), v(c, 2), x: x, y: y) >= -1e-15
                        && orient(v(c, 2), v(c, 0), x: x, y: y) >= -1e-15 {
                        t = c
                        break
                    }
                }
                if t < 0 { fail("step 1"); return nil }
                break walk
            }
            let start = steps % 3
            for k in 0..<3 {
                let i = (start + k) % 3
                if orient(v(t, i), v(t, i + 1), x: x, y: y) < 0 {
                    let next = n(t, i)
                    if next < 0 { fail("step 2"); return nil }
                    t = next
                    continue walk
                }
            }
            break
        }
        if let inside, t < inside.count, !inside[t] { lastRejection = 1; return nil }
        lastRejection = 2
        // Coincides with a vertex?
        for i in 0..<3 {
            let w = v(t, i)
            if abs(px[w] - x) < 1e-12 && abs(py[w] - y) < 1e-12 { return w }
        }
        // On an edge?
        for i in 0..<3 {
            let a = v(t, i), b = v(t, i + 1)
            let len = hypot(px[b] - px[a], py[b] - py[a])
            if abs(orient(a, b, x: x, y: y)) <= 1e-13 * len {
                if avoidFixed && f(t, i) { return nil }
                splitEdge(t, i, p)
                return nil
            }
        }
        splitTriangle(t, p)
        return nil
    }

    private mutating func splitTriangle(_ t: Int, _ p: Int) {
        let a = v(t, 0), b = v(t, 1), c = v(t, 2)
        let nab = n(t, 0), nbc = n(t, 1), nca = n(t, 2)
        let fab = f(t, 0), fbc = f(t, 1), fca = f(t, 2)
        let t1 = vertices.count / 3
        let t2 = t1 + 1
        set(t, (a, b, p), (nab, t1, t2), (fab, false, false))
        set(t1, (b, c, p), (nbc, t2, t), (fbc, false, false))
        set(t2, (c, a, p), (nca, t, t1), (fca, false, false))
        replaceNeighbour(nbc, t, t1)
        replaceNeighbour(nca, t, t2)
        last = t
        legalize([(t, 0), (t1, 0), (t2, 0)])
        check("split triangle")
    }

    private mutating func splitEdge(_ t: Int, _ k: Int, _ p: Int) {
        let a = v(t, k), b = v(t, k + 1), c = v(t, k + 2)
        let u = n(t, k)
        let nbc = n(t, k + 1), nca = n(t, k + 2)
        let fe = f(t, k), fbc = f(t, k + 1), fca = f(t, k + 2)
        guard u >= 0, let j = edgeIndex(u, from: b, to: a) else {
            splitTriangle(t, p)
            return
        }
        let d = v(u, j + 2)
        let nad = n(u, j + 1), ndb = n(u, j + 2)
        let fad = f(u, j + 1), fdb = f(u, j + 2)
        let t1 = vertices.count / 3
        let u1 = t1 + 1
        set(t, (c, a, p), (nca, u, t1), (fca, fe, false))
        set(t1, (b, c, p), (nbc, t, u1), (fbc, false, fe))
        set(u, (a, d, p), (nad, u1, t), (fad, false, fe))
        set(u1, (d, b, p), (ndb, t1, u), (fdb, fe, false))
        replaceNeighbour(nbc, t, t1)
        replaceNeighbour(ndb, u, u1)
        last = t
        legalize([(t, 0), (t1, 0), (u, 0), (u1, 0)])
        check("split edge")
    }

    /// Flips the edge i of t with its neighbour. Returns the two new triangles: t is (c, a, d),
    /// the neighbour (d, b, c), where (a, b) was the edge and c the vertex of t opposite it.
    @discardableResult
    private mutating func flip(_ t: Int, _ i: Int) -> (Int, Int)? {
        let a = v(t, i), b = v(t, i + 1), c = v(t, i + 2)
        let u = n(t, i)
        guard u >= 0, let j = edgeIndex(u, from: b, to: a) else { return nil }
        let d = v(u, j + 2)
        let nbc = n(t, i + 1), nca = n(t, i + 2)
        let fbc = f(t, i + 1), fca = f(t, i + 2)
        let nad = n(u, j + 1), ndb = n(u, j + 2)
        let fad = f(u, j + 1), fdb = f(u, j + 2)
        set(t, (c, a, d), (nca, nad, u), (fca, fad, false))
        set(u, (d, b, c), (ndb, nbc, t), (fdb, fbc, false))
        replaceNeighbour(nad, u, t)
        replaceNeighbour(nbc, t, u)
        return (t, u)
    }

    /// Restores the Delaunay property around a new point; each entry names an edge whose
    /// opposite vertex in its triangle is the new point.
    private mutating func legalize(_ start: [(Int, Int)]) {
        var stack = start
        var guardCount = 0
        while let (t, i) = stack.popLast() {
            guardCount += 1
            if guardCount > 1_000_000 { fail("step 3"); return }
            defer { check("legalize flip") }
            let u = n(t, i)
            if u < 0 || f(t, i) { continue }
            let a = v(t, i), b = v(t, i + 1), c = v(t, i + 2)
            guard let j = edgeIndex(u, from: b, to: a) else { continue }
            let d = v(u, j + 2)
            // Flip only where both new triangles keep their turn: near-collinear points can make
            // the circle test say yes for a quadrilateral that is not convex.
            if inCircle(a, b, c, d) > 1e-18 && orient(c, a, d) > 0 && orient(d, b, c) > 0 {
                flip(t, i)
                stack.append((t, 1))
                stack.append((u, 0))
            }
        }
    }

    // MARK: Constraints

    /// The triangles around vertex p, in turn.
    private func around(_ p: Int) -> [Int] {
        var out: [Int] = []
        let start = vertexTriangle[p]
        guard start >= 0 else { return out }
        var t = start
        // Turn one way until back at the start or at the hull, then the other way.
        repeat {
            out.append(t)
            guard let k = (0..<3).first(where: { v(t, $0) == p }) else { return out }
            t = n(t, k + 2)
            if out.count > 10_000 { return out }
        } while t >= 0 && t != start
        if t < 0 {
            t = start
            while true {
                guard let k = (0..<3).first(where: { v(t, $0) == p }) else { break }
                t = n(t, k)
                if t < 0 || t == start || out.contains(t) { break }
                out.append(t)
            }
        }
        return out
    }

    private func findEdge(_ p: Int, _ q: Int) -> (Int, Int)? {
        for t in around(p) {
            for i in 0..<3 {
                let a = v(t, i), b = v(t, i + 1)
                if (a == p && b == q) || (a == q && b == p) { return (t, i) }
            }
        }
        return nil
    }

    private mutating func setFixed(_ t: Int, _ i: Int) {
        fixed[3 * t + i] = true
        let a = v(t, i), b = v(t, i + 1)
        let u = n(t, i)
        if u >= 0, let j = edgeIndex(u, from: b, to: a) { fixed[3 * u + j] = true }
    }

    private func isOnSegment(_ a: Int, _ b: Int, _ w: Int) -> Bool {
        let len = hypot(px[b] - px[a], py[b] - py[a])
        guard abs(orient(a, b, w)) <= 1e-12 * len else { return false }
        let along = (px[w] - px[a]) * (px[b] - px[a]) + (py[w] - py[a]) * (py[b] - py[a])
        return along > 0 && along < len * len
    }

    private func crosses(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Bool {
        let o1 = orient(a, b, c), o2 = orient(a, b, d)
        let o3 = orient(c, d, a), o4 = orient(c, d, b)
        return ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) && ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0))
    }

    private mutating func insertConstraint(_ a: Int, _ b: Int, depth: Int) {
        guard a != b, depth < 64 else { return }
        if let (t, i) = findEdge(a, b) {
            setFixed(t, i)
            return
        }
        // Find the triangle at a whose far edge the segment crosses.
        var crossing: [(Int, Int)] = []
        var current = -1
        var left = -1, right = -1
        for t in around(a) {
            guard let k = (0..<3).first(where: { v(t, $0) == a }) else { continue }
            let v1 = v(t, k + 1), v2 = v(t, k + 2)
            if isOnSegment(a, b, v1) {
                insertConstraint(a, v1, depth: depth + 1)
                insertConstraint(v1, b, depth: depth + 1)
                return
            }
            if isOnSegment(a, b, v2) {
                insertConstraint(a, v2, depth: depth + 1)
                insertConstraint(v2, b, depth: depth + 1)
                return
            }
            if orient(a, b, v1) < 0 && orient(a, b, v2) > 0 {
                current = t
                right = v1
                left = v2
                crossing.append((v1, v2))
                break
            }
        }
        guard current >= 0 else { fail("step 4"); return }
        // Walk along the segment collecting the edges it crosses.
        var steps = 0
        while true {
            steps += 1
            if steps > 100_000 { fail("step 5"); return }
            guard let i = edgeIndex(current, from: right, to: left) ?? edgeIndex(current, from: left, to: right) else { fail("step 6"); return }
            if f(current, i) {
                // Another ring edge crosses this one: meet it at a new point.
                splitAtCrossing(current, i, a, b, depth: depth)
                return
            }
            let next = n(current, i)
            guard next >= 0 else { fail("step 7"); return }
            guard let j = edgeIndex(next, from: left, to: right) ?? edgeIndex(next, from: right, to: left) else { fail("step 8"); return }
            let w = v(next, j + 2)
            if w == b { break }
            if isOnSegment(a, b, w) {
                // The segment passes through a vertex: finish up to it, then go on from it.
                forceEdges(crossing, a, w)
                insertConstraint(a, w, depth: depth + 1)
                insertConstraint(w, b, depth: depth + 1)
                return
            }
            if orient(a, b, w) > 0 { left = w } else { right = w }
            crossing.append((right, left))
            current = next
        }
        forceEdges(crossing, a, b)
        if let (t, i) = findEdge(a, b) {
            setFixed(t, i)
        } else {
            fail("step 9")
        }
    }

    /// Puts a point where a–b crosses the fixed edge i of t, then forces a–x and x–b.
    private mutating func splitAtCrossing(_ t: Int, _ i: Int, _ a: Int, _ b: Int, depth: Int) {
        let p = v(t, i), q = v(t, i + 1)
        let d1 = orient(a, b, p), d2 = orient(a, b, q)
        let s = d1 / (d1 - d2)  // fraction along p–q
        guard s.isFinite else { fail("step 10"); return }
        let x = px[p] + (px[q] - px[p]) * s
        let y = py[p] + (py[q] - py[p]) * s
        let close = 1e-10
        let meeting: Int
        if s <= 0 || hypot(x - px[p], y - py[p]) < close {
            meeting = p
        } else if s >= 1 || hypot(x - px[q], y - py[q]) < close {
            meeting = q
        } else {
            meeting = px.count
            px.append(x)
            py.append(y)
            vertexTriangle.append(-1)
            added.append(Added(a: p, b: q, t: s, refinement: false))
            splitEdge(t, i, meeting)
        }
        if meeting != a { insertConstraint(a, meeting, depth: depth + 1) }
        if meeting != b { insertConstraint(meeting, b, depth: depth + 1) }
    }

    /// Flips the crossing edges away until a–b is an edge (Sloan's method).
    private mutating func forceEdges(_ crossing: [(Int, Int)], _ a: Int, _ b: Int) {
        var queue = crossing
        var head = 0
        var stalls = 0
        while head < queue.count {
            let (p, q) = queue[head]
            head += 1
            guard let (t, i) = findEdge(p, q) else { continue }
            if f(t, i) {
                // Two constraints cross: keep the older one.
                continue
            }
            let u = n(t, i)
            guard u >= 0 else { continue }
            let ea = v(t, i), eb = v(t, i + 1), c = v(t, i + 2)
            guard let j = edgeIndex(u, from: eb, to: ea) else { continue }
            let d = v(u, j + 2)
            // The quadrilateral must be convex for the flip.
            if orient(c, ea, d) > 0 && orient(d, eb, c) > 0 {
                flip(t, i)
                check("force flip")
                stalls = 0
                if c != a && c != b && d != a && d != b && crosses(a, b, c, d) {
                    queue.append((c, d))
                }
            } else {
                queue.append((p, q))
                stalls += 1
                if stalls > queue.count - head + 10 { fail("step 11"); return }
            }
            if queue.count > 1_000_000 { fail("step 12"); return }
        }
    }

    // MARK: Inside and outside

    /// Marks triangles inside an odd number of rings.
    private func classify() -> [Bool] {
        let count = vertices.count / 3
        var depth = [Int](repeating: -1, count: count)
        var deque: [Int] = []
        var front: [Int] = []
        let corners = superStart..<(superStart + 3)
        for t in 0..<count where corners.contains(v(t, 0)) || corners.contains(v(t, 1)) || corners.contains(v(t, 2)) {
            depth[t] = 0
            deque.append(t)
        }
        // 0-1 breadth-first search: crossing a ring edge adds one.
        var head = 0
        while head < deque.count || !front.isEmpty {
            let t: Int
            if let next = front.popLast() { t = next } else { t = deque[head]; head += 1 }
            for i in 0..<3 {
                let u = n(t, i)
                guard u >= 0 else { continue }
                let d = depth[t] + (f(t, i) ? 1 : 0)
                if depth[u] < 0 || d < depth[u] {
                    depth[u] = d
                    if f(t, i) { deque.append(u) } else { front.append(u) }
                }
            }
        }
        return depth.map { $0 > 0 && $0 % 2 == 1 }
    }
}
