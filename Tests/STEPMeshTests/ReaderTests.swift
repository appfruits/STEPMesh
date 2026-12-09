import Foundation
import Testing
@testable import STEPMesh

/// Measures of a model's triangles.
private struct Measures {
    var area = 0.0
    var volume = 0.0
    var triangles = 0

    init(_ model: STEPModel) {
        for mesh in model.meshes {
            var k = 0
            while k + 2 < mesh.indices.count {
                let a = Vec3(mesh.positions[Int(mesh.indices[k])])
                let b = Vec3(mesh.positions[Int(mesh.indices[k + 1])])
                let c = Vec3(mesh.positions[Int(mesh.indices[k + 2])])
                area += length(cross(b - a, c - a)) / 2
                volume += dot(a, cross(b, c)) / 6
                triangles += 1
                k += 3
            }
        }
    }
}

private func fixture(_ name: String) throws -> STEPModel {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "step", subdirectory: "Fixtures"))
    return try STEPReader.read(contentsOf: url)
}

@Suite struct ReaderTests {
    @Test func cube() throws {
        let model = try fixture("cube")
        #expect(model.report.isComplete)
        #expect(model.report.faces == 6)
        let m = Measures(model)
        #expect(m.triangles == 12)
        #expect(abs(m.area - 600) < 1e-6)
        // Positive volume: every triangle faces outwards.
        #expect(abs(m.volume - 1000) < 1e-6)
        let colours = Set(model.meshes.compactMap(\.colour))
        #expect(colours == [Colour(red: 0.8, green: 0.1, blue: 0.1), Colour(red: 0.1, green: 0.2, blue: 0.8)])
        let top = try #require(model.meshes.first { $0.colour?.blue == 0.8 })
        #expect(top.triangleCount == 2)
        #expect(top.normals.allSatisfy { $0 == SIMD3<Float>(0, 0, 1) })
    }

    @Test(arguments: ["cylinder-seam", "cylinder-two-circles", "nurbs-cylinder", "revolved-cylinder", "extruded-cylinder"])
    func cylinder(name: String) throws {
        let model = try fixture(name)
        #expect(model.report.isComplete)
        let m = Measures(model)
        // A cylinder of radius 5 and height 20, cut into flat facets.
        let area = 2 * Double.pi * 5 * 20 + 2 * Double.pi * 25
        let volume = Double.pi * 25 * 20
        #expect(abs(m.area - area) / area < 0.01)
        #expect(abs(m.volume - volume) / volume < 0.02)
        let bounds = try #require(model.bounds)
        #expect(abs(bounds.max.z - 20) < 1e-5 && abs(bounds.min.z) < 1e-5)
        #expect(abs(bounds.max.x - 5) < 1e-5)
    }

    /// Curved solids against their exact area and volume.
    static let curved: [(String, Double, Double)] = {
        let pi = Double.pi
        let slant = (125.0).squareRoot()
        return [
            ("hemisphere", 75 * pi, 250 * pi / 3),
            ("cone", 5 * pi * slant + 25 * pi, 250 * pi / 3),
            ("torus", 120 * pi * pi, 180 * pi * pi),
            ("revolved-torus", 120 * pi * pi, 180 * pi * pi),
        ]
    }()

    @Test(arguments: curved)
    func curvedSolid(name: String, area: Double, volume: Double) throws {
        let model = try fixture(name)
        #expect(model.report.isComplete)
        let m = Measures(model)
        #expect(abs(m.area - area) / area < 0.015, "area \(m.area)")
        #expect(abs(m.volume - volume) / volume < 0.025, "volume \(m.volume)")
        #expect(m.triangles < 5000)
    }

    @Test func finerTolerance() throws {
        let url = try #require(Bundle.module.url(forResource: "cylinder-seam", withExtension: "step", subdirectory: "Fixtures"))
        let coarse = Measures(try STEPReader.read(contentsOf: url))
        let fine = Measures(try STEPReader.read(contentsOf: url, options: MeshOptions(angularDeflection: 0.05, relativeDeflection: 0.0002)))
        #expect(fine.triangles > coarse.triangles)
        #expect(abs(fine.volume - Double.pi * 25 * 20) < abs(coarse.volume - Double.pi * 25 * 20))
    }

    /// Hostile input must be refused, not crash.
    @Test func deepNesting() {
        let text = "ISO-10303-21;\nDATA;\n#1=X(" + String(repeating: "(", count: 5000) + String(repeating: ")", count: 5000) + ");\nENDSEC;\nEND-ISO-10303-21;\n"
        #expect(throws: (any Error).self) { try STEPReader.read(Data(text.utf8)) }
    }

    @Test func absurdBSpline() throws {
        let text = """
        ISO-10303-21;
        DATA;
        #1=CARTESIAN_POINT('',(0.,0.,0.));
        #2=CARTESIAN_POINT('',(1.,0.,0.));
        #3=VERTEX_POINT('',#1);
        #4=VERTEX_POINT('',#2);
        #5=B_SPLINE_CURVE_WITH_KNOTS('',1,(#1,#2),.UNSPECIFIED.,.F.,.F.,(4000000000000,2),(1.E300,0.),.UNSPECIFIED.);
        #6=EDGE_CURVE('',#3,#4,#5,.T.);
        #7=CIRCLE('',#8,1.E400);
        #8=AXIS2_PLACEMENT_3D('',#1,$,$);
        #9=EDGE_CURVE('',#3,#3,#7,.T.);
        #10=ORIENTED_EDGE('',*,*,#6,.T.);
        #11=ORIENTED_EDGE('',*,*,#9,.T.);
        #12=EDGE_LOOP('',(#10,#11));
        #13=FACE_OUTER_BOUND('',#12,.T.);
        #14=PLANE('',#8);
        #15=ADVANCED_FACE('',(#13),#14,.T.);
        #16=CLOSED_SHELL('',(#15,#16));
        #17=MANIFOLD_SOLID_BREP('',#16);
        #18=ADVANCED_BREP_SHAPE_REPRESENTATION('',(#17),$);
        ENDSEC;
        END-ISO-10303-21;
        """
        let model = try STEPReader.read(Data(text.utf8))
        #expect(model.report.meshedFaces == 0)
        #expect(!model.report.skipped.isEmpty)
    }

    @Test func notAStepFile() {
        #expect(throws: STEPMeshError.notAStepFile) {
            try STEPReader.read(Data("hello".utf8))
        }
    }

    @Test func parsesParameters() throws {
        let text = """
        ISO-10303-21;
        HEADER;
        FILE_SCHEMA(('AUTOMOTIVE_DESIGN'));
        ENDSEC;
        DATA;
        #1=CARTESIAN_POINT('it''s',(1.5,-2.,3.E-1));
        #2=( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );
        #3=UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-07),#2,'distance', $);
        /* a comment */ #4=DIRECTION('',(0.,0.,1.));
        ENDSEC;
        END-ISO-10303-21;
        """
        let file = try Part21Parser.parse(Data(text.utf8))
        let point = try #require(file.record(1))
        #expect(point.name == "CARTESIAN_POINT")
        if case .string(let name) = point[0] { #expect(name == "it's") } else { Issue.record("no name") }
        #expect(point.numbers(1) == [1.5, -2, 0.3])
        let unit = try #require(file[2])
        #expect(unit.isComplex && unit.record("SI_UNIT")?.enumeration(0) == "MILLI")
        #expect(file.record(3)?.number(0) == 1e-7)
        #expect(file.record(4)?.numbers(1) == [0, 0, 1])
        #expect(file.header["FILE_SCHEMA"] != nil)
    }
}
