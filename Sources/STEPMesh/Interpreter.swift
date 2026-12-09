import Foundation

/// Walks a parsed STEP file: units, assemblies, colours, solids and faces.
final class Interpreter {
    let file: Part21File
    let options: MeshOptions
    var report = Report()

    /// Millimetres per file length unit.
    private(set) var lengthScale = 1.0
    /// The diagonal of the model's box, in file units.
    private(set) var modelSize = 0.0
    /// Radians per file plane angle unit.
    private(set) var angleScale = 1.0
    /// Chordal tolerance in file units.
    private(set) var tolerance = 0.01

    private var colours: [Int: Colour] = [:]
    private var pointCache: [Int: Vec3] = [:]
    private var edgeCache: [Int: [Vec3]?] = [:]
    private var edgeFailures: [Int: String] = [:]
    private var faceCache: [Int: FaceMesh] = [:]
    private var faceFailures: [Int: String] = [:]

    /// Set STEPMESH_DEBUG=1 to have faces that fail named on standard error.
    static let debug = ProcessInfo.processInfo.environment["STEPMESH_DEBUG"] != nil
    /// Limits against files that would make the work explode.
    static let maximumPlacements = 100_000
    static let maximumFaces = 5_000_000
    /// STEPMESH_TRACE_FACE=<id> traces how one face is meshed.
    static let traceFace = ProcessInfo.processInfo.environment["STEPMESH_TRACE_FACE"].flatMap { Int($0) }
    static let debugAreas = ProcessInfo.processInfo.environment["STEPMESH_AREAS"] != nil

    init(file: Part21File, options: MeshOptions) {
        self.file = file
        self.options = options
    }

    // MARK: Running

    private struct Job {
        var face: Int
        var transform: Transform
        var colour: Colour?
        var reversed: Bool
    }

    func run() -> STEPModel {
        lengthScale = findLengthScale()
        angleScale = findAngleScale()
        findColours()
        tolerance = findTolerance()

        var jobs: [Job] = []
        for (rep, transform) in placedRepresentations() {
            for item in file.record(rep).map({ $0.references(1) }) ?? [] {
                collect(item: item, transform: transform, inherited: colours[rep], jobs: &jobs, depth: 0)
            }
        }

        var meshes: [Colour?: Mesh] = [:]
        var order: [Colour?] = []
        var low = Vec3(repeating: .infinity)
        var high = Vec3(repeating: -.infinity)
        for job in jobs {
            report.faces += 1
            guard let face = mesh(face: job.face) else { continue }
            report.meshedFaces += 1
            let t = Transform.scale(lengthScale).concatenating(job.transform)
            let flip = job.reversed != (t.determinant < 0)
            if meshes[job.colour] == nil {
                meshes[job.colour] = Mesh(colour: job.colour)
                order.append(job.colour)
            }
            var target = meshes[job.colour]!
            let base = UInt32(target.positions.count)
            for (p, n) in zip(face.positions, face.normals) {
                let q = t.apply(p)
                low = pointwiseMin(low, q)
                high = pointwiseMax(high, q)
                target.positions.append(SIMD3<Float>(q))
                let m = t.applyNormal(job.reversed ? -n : n)
                target.normals.append(SIMD3<Float>(m))
            }
            var k = 0
            while k + 2 < face.indices.count {
                let a = UInt32(face.indices[k]) + base
                let b = UInt32(face.indices[k + 1]) + base
                let c = UInt32(face.indices[k + 2]) + base
                if flip { target.indices += [a, c, b] } else { target.indices += [a, b, c] }
                k += 3
            }
            meshes[job.colour] = target
        }
        let bounds = low.x <= high.x ? (SIMD3<Float>(low), SIMD3<Float>(high)) : nil
        return STEPModel(meshes: order.compactMap { meshes[$0] }.filter { !$0.indices.isEmpty }, report: report, bounds: bounds)
    }

    // MARK: Units and size

    private func findLengthScale() -> Double {
        for (_, instance) in file.instances where instance.isComplex && instance.has("GLOBAL_UNIT_ASSIGNED_CONTEXT") {
            guard let units = instance.record("GLOBAL_UNIT_ASSIGNED_CONTEXT")?.references(0) else { continue }
            for unit in units {
                if let scale = millimetres(lengthUnit: unit) { return scale }
            }
        }
        return 1
    }

    private func findAngleScale() -> Double {
        for (_, instance) in file.instances where instance.isComplex && instance.has("GLOBAL_UNIT_ASSIGNED_CONTEXT") {
            for unit in instance.record("GLOBAL_UNIT_ASSIGNED_CONTEXT")?.references(0) ?? [] {
                guard let u = file[unit], u.has("PLANE_ANGLE_UNIT") else { continue }
                if let conversion = u.record("CONVERSION_BASED_UNIT"), let measure = file.record(conversion.reference(1)),
                   let factor = measure.number(0), factor.isFinite, factor > 0 {
                    return factor
                }
                return 1
            }
        }
        return 1
    }

    /// Millimetres in one of the given length unit, or nil if it is not a length unit.
    private func millimetres(lengthUnit id: Int, depth: Int = 0) -> Double? {
        guard depth < 4, let instance = file[id] else { return nil }
        let isLength = instance.has("LENGTH_UNIT") || instance.name == "LENGTH_UNIT"
        if let si = instance.record("SI_UNIT"), isLength || instance.records.count == 1 {
            guard isLength || si.enumeration(1) == "METRE" else { return nil }
            let prefix: Double = switch si.enumeration(0) {
            case "MILLI": 1
            case "CENTI": 10
            case "DECI": 100
            case "MICRO": 0.001
            case "NANO": 1e-6
            case "KILO": 1e6
            default: 1000
            }
            return prefix
        }
        if isLength, let conversion = instance.record("CONVERSION_BASED_UNIT"),
           let measure = file.record(conversion.reference(1)),
           let factor = measure.number(0) {
            let base = measure.reference(1).flatMap { millimetres(lengthUnit: $0, depth: depth + 1) } ?? 1
            return factor * base
        }
        return nil
    }

    private func findTolerance() -> Double {
        var low = Vec3(repeating: .infinity)
        var high = Vec3(repeating: -.infinity)
        // The model's size from its vertices, as other meshers measure it; where those give no
        // size (a sphere or torus without edges), from all its points, with radii widening the
        // box around their centres.
        var vertexLow = Vec3(repeating: .infinity)
        var vertexHigh = Vec3(repeating: -.infinity)
        for (id, instance) in file.instances where !instance.isComplex {
            let r = instance.records[0]
            switch r.name {
            case "VERTEX_POINT":
                if let p = point(id) {
                    vertexLow = pointwiseMin(vertexLow, p)
                    vertexHigh = pointwiseMax(vertexHigh, p)
                }
            case "CARTESIAN_POINT":
                if let p = point(id) {
                    low = pointwiseMin(low, p)
                    high = pointwiseMax(high, p)
                }
            case "CIRCLE", "CYLINDRICAL_SURFACE", "SPHERICAL_SURFACE", "CONICAL_SURFACE", "TOROIDAL_SURFACE":
                if let centre = placement(r.reference(1))?.origin, let radius = r.number(2), radius.isFinite, radius > 0 {
                    let extra = r.name == "TOROIDAL_SURFACE" ? (r.number(3) ?? 0) : 0
                    let reach = Vec3(repeating: radius + (extra.isFinite ? abs(extra) : 0))
                    low = pointwiseMin(low, centre - reach)
                    high = pointwiseMax(high, centre + reach)
                }
            default:
                break
            }
        }
        if let absolute = options.absoluteDeflection, absolute > 0 { return absolute / lengthScale }
        guard low.x <= high.x else { return 0.01 / lengthScale }
        // Never finer than a micrometre: a tolerance of nothing would cut curves without end.
        let vertexDiagonal = vertexLow.x <= vertexHigh.x ? length(vertexHigh - vertexLow) : 0
        let diagonal = vertexDiagonal > 0 ? vertexDiagonal : length(high - low)
        modelSize = diagonal
        return max(diagonal * options.relativeDeflection, 0.001 / lengthScale)
    }

    // MARK: Colours

    private func findColours() {
        var overriding: [(Int, Colour)] = []
        for (_, instance) in file.instances where !instance.isComplex {
            let r = instance.records[0]
            guard r.name == "STYLED_ITEM" || r.name == "OVER_RIDING_STYLED_ITEM" else { continue }
            guard let item = r.reference(2), let colour = surfaceColour(styles: r.list(1)) else { continue }
            if r.name == "OVER_RIDING_STYLED_ITEM" {
                overriding.append((item, colour))
            } else if colours[item] == nil {
                colours[item] = colour
            }
        }
        for (item, colour) in overriding { colours[item] = colour }
    }

    /// The surface colour among presentation styles, with transparency if given.
    private func surfaceColour(styles: [Parameter]) -> Colour? {
        var colour: Colour?
        var transparency: Double?
        var fallback: Colour?
        func visit(_ parameter: Parameter, depth: Int, surface: Bool) {
            guard depth < 12 else { return }
            switch parameter {
            case .reference(let id):
                guard let instance = file[id] else { return }
                for record in instance.records {
                    switch record.name {
                    case "COLOUR_RGB":
                        if let r = record.number(1), let g = record.number(2), let b = record.number(3) {
                            let c = Colour(red: Float(r), green: Float(g), blue: Float(b))
                            if surface { if colour == nil { colour = c } } else if fallback == nil { fallback = c }
                        }
                    case "DRAUGHTING_PRE_DEFINED_COLOUR", "PRE_DEFINED_COLOUR":
                        if case .string(let name) = record[0], let c = predefined(name) {
                            if surface { if colour == nil { colour = c } } else if fallback == nil { fallback = c }
                        }
                    case "SURFACE_STYLE_TRANSPARENT":
                        transparency = record.number(0)
                    case "CURVE_STYLE":
                        for p in record.parameters { visit(p, depth: depth + 1, surface: false) }
                    case "SURFACE_STYLE_USAGE", "SURFACE_SIDE_STYLE", "SURFACE_STYLE_FILL_AREA", "FILL_AREA_STYLE",
                         "FILL_AREA_STYLE_COLOUR", "SURFACE_STYLE_RENDERING", "SURFACE_STYLE_RENDERING_WITH_PROPERTIES":
                        for p in record.parameters { visit(p, depth: depth + 1, surface: true) }
                    default:
                        for p in record.parameters { visit(p, depth: depth + 1, surface: surface) }
                    }
                }
            case .list(let items):
                for item in items { visit(item, depth: depth + 1, surface: surface) }
            default:
                break
            }
        }
        for style in styles { visit(style, depth: 0, surface: false) }
        guard var result = colour ?? fallback else { return nil }
        if let transparency { result.alpha = Float(max(0, min(1, 1 - transparency))) }
        return result
    }

    private func predefined(_ name: String) -> Colour? {
        switch name.lowercased() {
        case "black": Colour(red: 0, green: 0, blue: 0)
        case "white": Colour(red: 1, green: 1, blue: 1)
        case "red": Colour(red: 1, green: 0, blue: 0)
        case "green": Colour(red: 0, green: 1, blue: 0)
        case "blue": Colour(red: 0, green: 0, blue: 1)
        case "yellow": Colour(red: 1, green: 1, blue: 0)
        case "magenta": Colour(red: 1, green: 0, blue: 1)
        case "cyan": Colour(red: 0, green: 1, blue: 1)
        default: nil
        }
    }

    // MARK: Assemblies

    /// Every shape representation to draw, with its placement in the whole model.
    private func placedRepresentations() -> [(Int, Transform)] {
        var isRepresentation: Set<Int> = []
        for (id, instance) in file.instances {
            if instance.records.contains(where: { $0.name.hasSuffix("SHAPE_REPRESENTATION") }) {
                isRepresentation.insert(id)
            }
        }
        // Representations joined without a transformation share one frame.
        var parent: [Int: Int] = [:]
        func find(_ x: Int) -> Int {
            var x = x
            while let p = parent[x], p != x { x = p }
            return x
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }
        // Product definitions and their representations, for the direction of assembly links.
        var representationsOfDefinition: [Int: [Int]] = [:]
        var parentDefinitionOfRelation: [Int: Int] = [:]
        var transformed: [(relation: Int, rep1: Int, rep2: Int, item1: Int?, item2: Int?)] = []
        for (id, instance) in file.instances {
            if instance.isComplex {
                if let rr = instance.record("REPRESENTATION_RELATIONSHIP"), let rep1 = rr.reference(2), let rep2 = rr.reference(3) {
                    if let wt = instance.record("REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION"),
                       let idt = file.record(wt.reference(0)), idt.name == "ITEM_DEFINED_TRANSFORMATION" {
                        transformed.append((id, rep1, rep2, idt.reference(2), idt.reference(3)))
                    } else {
                        union(rep1, rep2)
                    }
                }
                continue
            }
            let r = instance.records[0]
            switch r.name {
            case "SHAPE_REPRESENTATION_RELATIONSHIP", "REPRESENTATION_RELATIONSHIP":
                if let a = r.reference(2), let b = r.reference(3) { union(a, b) }
            case "SHAPE_DEFINITION_REPRESENTATION":
                if let pds = file.record(r.reference(0)), let definition = pds.reference(2), let rep = r.reference(1) {
                    representationsOfDefinition[definition, default: []].append(rep)
                }
            case "CONTEXT_DEPENDENT_SHAPE_REPRESENTATION":
                if let relation = r.reference(0), let pds = file.record(r.reference(1)),
                   let nauo = file.record(pds.reference(2)), let relating = nauo.reference(3) {
                    parentDefinitionOfRelation[relation] = relating
                }
            default:
                break
            }
        }
        var children: [Int: [(Int, Transform)]] = [:]
        var isChild: Set<Int> = []
        for link in transformed {
            var parentRep = link.rep2
            var childRep = link.rep1
            var childItem = link.item1
            var parentItem = link.item2
            if let definition = parentDefinitionOfRelation[link.relation],
               let reps = representationsOfDefinition[definition],
               reps.contains(where: { find($0) == find(link.rep1) }),
               !reps.contains(where: { find($0) == find(link.rep2) }) {
                // Written the other way round.
                swap(&parentRep, &childRep)
                swap(&childItem, &parentItem)
            }
            let from = placement(childItem)?.transform ?? .identity
            let to = placement(parentItem)?.transform ?? .identity
            let t = to.concatenating(from.inverse)
            guard isRepresentation.contains(parentRep), isRepresentation.contains(childRep) else { continue }
            children[find(parentRep), default: []].append((find(childRep), t))
            isChild.insert(find(childRep))
        }
        var members: [Int: [Int]] = [:]
        for rep in isRepresentation.sorted() { members[find(rep), default: []].append(rep) }

        var out: [(Int, Transform)] = []
        // Instancing multiplies: count every visit against a budget, so a hostile file cannot
        // make the walk explode even where it places nothing.
        var visits = 0
        func visit(_ group: Int, _ transform: Transform, _ path: Set<Int>) {
            visits += 1
            guard visits <= Interpreter.maximumPlacements, !path.contains(group), path.count < 32,
                  out.count < Interpreter.maximumPlacements else { return }
            for rep in members[group] ?? [] { out.append((rep, transform)) }
            for (child, t) in children[group] ?? [] {
                visit(child, transform.concatenating(t), path.union([group]))
            }
        }
        for group in members.keys.sorted() where !isChild.contains(group) {
            visit(group, .identity, [])
        }
        return out
    }

    // MARK: Shapes

    /// Calls of collect and addShell left before the walk over shapes gives up.
    private var shapeBudget = Interpreter.maximumPlacements * 4
    /// Mapped representations on the current path, to break cycles.
    private var mappedPath: Set<Int> = []

    private func collect(item: Int, transform: Transform, inherited: Colour?, jobs: inout [Job], depth: Int) {
        shapeBudget -= 1
        guard shapeBudget > 0, depth < 16, jobs.count < Interpreter.maximumFaces, let instance = file[item], !instance.isComplex else { return }
        let r = instance.records[0]
        let colour = colours[item] ?? inherited
        switch r.name {
        case "MANIFOLD_SOLID_BREP":
            addShell(r.reference(1), transform: transform, colour: colour, reversed: false, jobs: &jobs)
        case "BREP_WITH_VOIDS":
            addShell(r.reference(1), transform: transform, colour: colour, reversed: false, jobs: &jobs)
            for void in r.references(2) {
                addShell(void, transform: transform, colour: colour, reversed: false, jobs: &jobs)
            }
        case "SHELL_BASED_SURFACE_MODEL":
            for shell in r.references(1) {
                addShell(shell, transform: transform, colour: colour, reversed: false, jobs: &jobs)
            }
        case "MAPPED_ITEM":
            guard let map = file.record(r.reference(1)), let mapped = map.reference(1) else { return }
            let from = placement(map.reference(0))?.transform ?? .identity
            let to = placement(r.reference(2))?.transform ?? .identity
            let t = transform.concatenating(to).concatenating(from.inverse)
            guard !mappedPath.contains(mapped) else { return }
            mappedPath.insert(mapped)
            defer { mappedPath.remove(mapped) }
            for sub in file.record(mapped)?.references(1) ?? [] {
                collect(item: sub, transform: t, inherited: colour ?? colours[mapped], jobs: &jobs, depth: depth + 1)
            }
        case "FACETED_BREP", "GEOMETRIC_SET", "TESSELLATED_SHAPE_REPRESENTATION", "TRIANGULATED_FACE_SET",
             "COMPLEX_TRIANGULATED_FACE_SET", "TESSELLATED_SOLID", "TESSELLATED_SHELL":
            report.unsupportedShapes[r.name, default: 0] += 1
        default:
            break
        }
    }

    private func addShell(_ id: Int?, transform: Transform, colour: Colour?, reversed: Bool, jobs: inout [Job], depth: Int = 0) {
        shapeBudget -= 1
        guard shapeBudget > 0, depth < 8, jobs.count < Interpreter.maximumFaces, let id, let r = file.record(id) else { return }
        let colour = colours[id] ?? colour
        switch r.name {
        case "CLOSED_SHELL", "OPEN_SHELL", "CONNECTED_FACE_SET":
            for face in r.references(1) where jobs.count < Interpreter.maximumFaces {
                jobs.append(Job(face: face, transform: transform, colour: colours[face] ?? colour, reversed: reversed))
            }
        case "ORIENTED_CLOSED_SHELL", "ORIENTED_OPEN_SHELL":
            let forward = r.bool(3)
            addShell(r.reference(2), transform: transform, colour: colour, reversed: reversed != !forward, jobs: &jobs, depth: depth + 1)
        default:
            report.unsupportedShapes[r.name, default: 0] += 1
        }
    }

    // MARK: Geometry

    func point(_ id: Int?) -> Vec3? {
        guard let id else { return nil }
        if let cached = pointCache[id] { return cached }
        guard let r = file.record(id) else { return nil }
        let p: Vec3
        switch r.name {
        case "CARTESIAN_POINT":
            let c = r.numbers(1)
            guard c.count >= 2 else { return nil }
            p = Vec3(c[0], c[1], c.count > 2 ? c[2] : 0)
        case "VERTEX_POINT":
            guard let inner = file.record(r.reference(1)), inner.name == "CARTESIAN_POINT" else { return nil }
            let c = inner.numbers(1)
            guard c.count >= 2 else { return nil }
            p = Vec3(c[0], c[1], c.count > 2 ? c[2] : 0)
        default:
            return nil
        }
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return nil }
        pointCache[id] = p
        return p
    }

    func direction(_ id: Int?) -> Vec3? {
        guard let r = file.record(id), r.name == "DIRECTION" else { return nil }
        let c = r.numbers(1)
        guard c.count >= 2 else { return nil }
        let d = Vec3(c[0], c[1], c.count > 2 ? c[2] : 0)
        guard d.x.isFinite, d.y.isFinite, d.z.isFinite, length(d) > 0 else { return nil }
        return normalized(d)
    }

    func placement(_ id: Int?) -> Frame? {
        guard let r = file.record(id) else { return nil }
        switch r.name {
        case "AXIS2_PLACEMENT_3D":
            guard let origin = point(r.reference(1)) else { return nil }
            return Frame(origin: origin, axis: direction(r.reference(2)), reference: direction(r.reference(3)))
        case "AXIS1_PLACEMENT":
            guard let origin = point(r.reference(1)) else { return nil }
            return Frame(origin: origin, axis: direction(r.reference(2)), reference: nil)
        default:
            return nil
        }
    }

    /// The curve of an edge, or the reason it cannot be had.
    func curve(_ id: Int?, depth: Int = 0) -> Result<Curve, Unsupported> {
        guard depth < 8 else { return .failure(Unsupported("curve nested too deeply")) }
        guard let id, let instance = file[id] else { return .failure(Unsupported("missing curve")) }
        if instance.isComplex {
            guard instance.has("B_SPLINE_CURVE_WITH_KNOTS"), let b = instance.record("B_SPLINE_CURVE"),
                  let k = instance.record("B_SPLINE_CURVE_WITH_KNOTS") else {
                return .failure(Unsupported("curve " + instance.records.map(\.name).joined(separator: "+")))
            }
            let weights = instance.record("RATIONAL_B_SPLINE_CURVE")?.numbers(0)
            return bspline(degree: b.integer(0), points: b.references(1), weights: weights, multiplicities: k.integers(0), knots: k.numbers(1))
        }
        let r = instance.records[0]
        switch r.name {
        case "LINE":
            guard let origin = point(r.reference(1)), let vector = file.record(r.reference(2)),
                  let d = direction(vector.reference(1)) else { return .failure(Unsupported("bad LINE")) }
            return .success(.line(origin: origin, direction: d))
        case "CIRCLE":
            guard let frame = placement(r.reference(1)), let radius = r.number(2), radius.isFinite, radius > 0 else { return .failure(Unsupported("bad CIRCLE")) }
            return .success(.circle(frame, radius: radius))
        case "ELLIPSE":
            guard let frame = placement(r.reference(1)), let a = r.number(2), let b = r.number(3), a.isFinite, b.isFinite, a > 0, b > 0 else { return .failure(Unsupported("bad ELLIPSE")) }
            return .success(.ellipse(frame, a: a, b: b))
        case "HYPERBOLA":
            guard let frame = placement(r.reference(1)), let a = r.number(2), let b = r.number(3), a.isFinite, b.isFinite, a > 0, b > 0 else {
                return .failure(Unsupported("bad HYPERBOLA"))
            }
            return .success(.hyperbola(frame, a: a, b: b))
        case "PARABOLA":
            guard let frame = placement(r.reference(1)), let focal = r.number(2), focal.isFinite, focal != 0 else {
                return .failure(Unsupported("bad PARABOLA"))
            }
            return .success(.parabola(frame, focal: focal))
        case "B_SPLINE_CURVE_WITH_KNOTS":
            return bspline(degree: r.integer(1), points: r.references(2), weights: nil, multiplicities: r.integers(6), knots: r.numbers(7))
        case "SURFACE_CURVE", "SEAM_CURVE", "INTERSECTION_CURVE", "BOUNDED_SURFACE_CURVE", "TRIMMED_CURVE":
            return curve(r.reference(1), depth: depth + 1)
        default:
            return .failure(Unsupported("curve \(r.name)"))
        }
    }

    private func bspline(degree: Int?, points ids: [Int], weights: [Double]?, multiplicities: [Int]?, knots: [Double]) -> Result<Curve, Unsupported> {
        let points = ids.compactMap { point($0) }
        guard let degree, let multiplicities, points.count == ids.count,
              let curve = BSplineCurve(degree: degree, points: points, weights: weights, multiplicities: multiplicities, knots: knots)
        else { return .failure(Unsupported("bad B-spline curve")) }
        return .success(.bspline(curve))
    }

    private var surfaceCache: [Int: Result<Surface, Unsupported>] = [:]
    /// About a few seconds of B-spline evaluation per file at most.
    private let work = WorkBudget(3_000_000_000)

    func surface(_ id: Int?) -> Result<Surface, Unsupported> {
        guard let id else { return .failure(Unsupported("missing surface")) }
        if let cached = surfaceCache[id] { return cached }
        let result = makeSurface(id)
        surfaceCache[id] = result
        return result
    }

    private func makeSurface(_ id: Int) -> Result<Surface, Unsupported> {
        guard let instance = file[id] else { return .failure(Unsupported("missing surface")) }
        if instance.isComplex {
            guard let b = instance.record("B_SPLINE_SURFACE"), let k = instance.record("B_SPLINE_SURFACE_WITH_KNOTS") else {
                return .failure(Unsupported("surface " + instance.records.map(\.name).joined(separator: "+")))
            }
            let weights = instance.record("RATIONAL_B_SPLINE_SURFACE").map { r in r.list(0).map { item -> [Double] in
                if case .list(let row) = item { return row.compactMap(\.number) }
                return []
            } }
            return bsplineSurface(uDegree: b.integer(0), vDegree: b.integer(1), grid: b.list(2), weights: weights,
                                  uMultiplicities: k.integers(0), vMultiplicities: k.integers(1), uKnots: k.numbers(2), vKnots: k.numbers(3))
        }
        let r = instance.records[0]
        switch r.name {
        case "SURFACE_OF_LINEAR_EXTRUSION":
            guard case .success(let curve) = curve(r.reference(1)), let vector = file.record(r.reference(2)),
                  let d = direction(vector.reference(1)), let magnitude = vector.number(2), magnitude.isFinite, magnitude > 0,
                  let swept = SweptSurface(curve: curve, sweep: .extrusion(direction: d * magnitude), budget: work) else {
                return .failure(Unsupported("bad SURFACE_OF_LINEAR_EXTRUSION"))
            }
            return .success(.general(swept))
        case "SURFACE_OF_REVOLUTION":
            guard case .success(let curve) = curve(r.reference(1)), let axis = placement(r.reference(2)),
                  let swept = SweptSurface(curve: curve, sweep: .revolution(origin: axis.origin, axis: axis.z), budget: work) else {
                return .failure(Unsupported("bad SURFACE_OF_REVOLUTION"))
            }
            return .success(.general(swept))
        case "B_SPLINE_SURFACE_WITH_KNOTS":
            return bsplineSurface(uDegree: r.integer(1), vDegree: r.integer(2), grid: r.list(3), weights: nil,
                                  uMultiplicities: r.integers(8), vMultiplicities: r.integers(9), uKnots: r.numbers(10), vKnots: r.numbers(11))
        case "PLANE":
            guard let frame = placement(r.reference(1)) else { return .failure(Unsupported("bad PLANE")) }
            return .success(.plane(frame))
        case "CYLINDRICAL_SURFACE":
            guard let frame = placement(r.reference(1)), let radius = r.number(2), radius.isFinite, radius > 0 else {
                return .failure(Unsupported("bad CYLINDRICAL_SURFACE"))
            }
            return .success(.cylinder(frame, radius: radius))
        case "CONICAL_SURFACE":
            guard let frame = placement(r.reference(1)), let radius = r.number(2), let angle = r.number(3),
                  radius.isFinite, radius >= 0, angle.isFinite else {
                return .failure(Unsupported("bad CONICAL_SURFACE"))
            }
            let t = tan(angle * angleScale)
            guard t.isFinite, abs(t) < 1e6, radius > 0 || abs(t) > 1e-12 else { return .failure(Unsupported("bad CONICAL_SURFACE")) }
            return .success(.cone(frame, radius: radius, tanAngle: t))
        case "SPHERICAL_SURFACE":
            guard let frame = placement(r.reference(1)), let radius = r.number(2), radius.isFinite, radius > 0 else {
                return .failure(Unsupported("bad SPHERICAL_SURFACE"))
            }
            return .success(.sphere(frame, radius: radius))
        case "TOROIDAL_SURFACE":
            guard let frame = placement(r.reference(1)), let major = r.number(2), let minor = r.number(3),
                  major.isFinite, minor.isFinite, major >= 0, minor > 0 else {
                return .failure(Unsupported("bad TOROIDAL_SURFACE"))
            }
            if major < minor { return .failure(Unsupported("surface TOROIDAL_SURFACE (self-intersecting)")) }
            return .success(.torus(frame, major: major, minor: minor))
        default:
            return .failure(Unsupported("surface \(r.name)"))
        }
    }

    private func bsplineSurface(uDegree: Int?, vDegree: Int?, grid: [Parameter], weights: [[Double]]?,
                                uMultiplicities: [Int]?, vMultiplicities: [Int]?, uKnots: [Double], vKnots: [Double]) -> Result<Surface, Unsupported> {
        guard let uDegree, let vDegree, let uMultiplicities, let vMultiplicities, grid.count <= 100_000 else {
            return .failure(Unsupported("bad B-spline surface"))
        }
        var rows: [[Vec3]] = []
        for item in grid {
            guard case .list(let row) = item, row.count <= 100_000 else { return .failure(Unsupported("bad B-spline surface")) }
            var points: [Vec3] = []
            for entry in row {
                guard case .reference(let id) = entry, let p = point(id) else { return .failure(Unsupported("bad B-spline surface")) }
                points.append(p)
            }
            rows.append(points)
        }
        guard let surface = BSplineSurface(uDegree: uDegree, vDegree: vDegree, grid: rows, weights: weights,
                                           uMultiplicities: uMultiplicities, vMultiplicities: vMultiplicities,
                                           uKnots: uKnots, vKnots: vKnots, budget: work) else {
            return .failure(Unsupported("bad B-spline surface"))
        }
        return .success(.general(surface))
    }

    /// The points of an edge from its first vertex to its second, cached per edge.
    func edgePoints(_ id: Int) -> Result<[Vec3], Unsupported> {
        if let cached = edgeCache[id] {
            if let cached { return .success(cached) }
            return .failure(Unsupported(edgeFailures[id] ?? "edge"))
        }
        let result = sampleEdge(id)
        switch result {
        case .success(let points): edgeCache[id] = points
        case .failure(let reason):
            edgeCache[id] = .some(nil)
            edgeFailures[id] = reason.reason
        }
        return result
    }

    private func sampleEdge(_ id: Int) -> Result<[Vec3], Unsupported> {
        guard let r = file.record(id), r.name == "EDGE_CURVE" else { return .failure(Unsupported("edge \(file[id]?.name ?? "?")")) }
        guard let v1 = r.reference(1), let v2 = r.reference(2), let start = point(v1), let end = point(v2) else {
            return .failure(Unsupported("edge without vertices"))
        }
        let closed = v1 == v2 || distance(start, end) < tolerance * 1e-3
        switch curve(r.reference(3)) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let curve):
            var points = curve.sample(from: start, to: end, closed: closed, forward: r.bool(4), tolerance: tolerance, angle: options.angularDeflection)
            // An arc of a huge circle that reaches far beyond the model was meant the short way
            // round: some files give such nearly straight edges the wrong sense.
            if !closed, modelSize > 0, case .circle = curve, extent(points) > 5 * modelSize {
                points = curve.sample(from: start, to: end, closed: false, forward: !r.bool(4), tolerance: tolerance, angle: options.angularDeflection)
            } else if !closed, modelSize > 0, case .ellipse = curve, extent(points) > 5 * modelSize {
                points = curve.sample(from: start, to: end, closed: false, forward: !r.bool(4), tolerance: tolerance, angle: options.angularDeflection)
            }
            return .success(points)
        }
    }

    private func extent(_ points: [Vec3]) -> Double {
        var low = Vec3(repeating: .infinity), high = Vec3(repeating: -.infinity)
        for p in points {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        return points.isEmpty ? 0 : length(high - low)
    }

    // MARK: Faces

    private func mesh(face id: Int) -> FaceMesh? {
        if let cached = faceCache[id] { return cached }
        if let reason = faceFailures[id] {
            report.skip(reason)
            return nil
        }
        switch FaceMesher(interpreter: self).mesh(face: id) {
        case .success(let mesh):
            faceCache[id] = mesh
            if Interpreter.debugAreas {
                var area = 0.0, flux = 0.0
                for k in stride(from: 0, to: mesh.indices.count, by: 3) {
                    let a = mesh.positions[mesh.indices[k]], b = mesh.positions[mesh.indices[k + 1]], c = mesh.positions[mesh.indices[k + 2]]
                    area += length(cross(b - a, c - a)) / 2
                    flux += dot(a, cross(b, c)) / 6
                }
                let kind = file.record(file.record(id)?.reference(2))?.name ?? "?"
                FileHandle.standardError.write("area #\(id) \(kind) \(area * lengthScale * lengthScale) triangles \(mesh.indices.count / 3) flux \(flux * lengthScale * lengthScale * lengthScale)\n".data(using: .utf8)!)
            }
            return mesh
        case .failure(let reason):
            faceFailures[id] = reason.reason
            report.skip(reason.reason)
            if Interpreter.debug { FileHandle.standardError.write("face #\(id): \(reason.reason)\n".data(using: .utf8)!) }
            return nil
        }
    }
}

struct Unsupported: Error {
    var reason: String
    init(_ reason: String) { self.reason = reason }
}

/// The triangles of one face, in file units and coordinates.
struct FaceMesh {
    var positions: [Vec3]
    var normals: [Vec3]
    var indices: [Int]
}
