import Foundation
import Testing
@testable import STEPMesh

@Suite struct TriangulatorTests {
    @Test func square() throws {
        let points = [Vec2(0, 0), Vec2(1, 0), Vec2(1, 1), Vec2(0, 1)]
        let result = try #require(Triangulator.triangulate(points: points, rings: [[0, 1, 2, 3]]))
        #expect(result.triangles.count == 6)
    }

    @Test func squareWithHole() throws {
        let points = [Vec2(0, 0), Vec2(4, 0), Vec2(4, 4), Vec2(0, 4), Vec2(1, 1), Vec2(3, 1), Vec2(3, 3), Vec2(1, 3)]
        let result = try #require(Triangulator.triangulate(points: points, rings: [[0, 1, 2, 3], [4, 5, 6, 7]]))
        #expect(result.triangles.count == 8 * 3)
    }

    /// Two nearly equal arcs sampled differently: their chords cross, as in thin faces between
    /// two close curves.
    @Test func crossingChords() throws {
        var points: [Vec2] = []
        for k in 0...12 {
            let a = Double.pi * Double(k) / 12
            points.append(Vec2(cos(a), sin(a)))
        }
        for k in stride(from: 7, through: 1, by: -1) {
            let a = Double.pi * Double(k) / 8
            points.append(Vec2(0.9995 * cos(a), 0.9995 * sin(a)))
        }
        Triangulator.validating = true
        defer { Triangulator.validating = false }
        let result = try #require(Triangulator.triangulate(points: points, rings: [Array(0..<points.count)]))
        #expect(!result.triangles.isEmpty)
        #expect(!result.added.isEmpty)
    }

    /// Points along a slightly bent line, where circle tests and turn tests disagree.
    @Test func nearlyCollinear() throws {
        var points: [Vec2] = []
        for k in 0...40 { points.append(Vec2(Double(k) * 0.01, 1e-9 * Double(k * k))) }
        points.append(Vec2(0.4, 0.3))
        Triangulator.validating = true
        defer { Triangulator.validating = false }
        let result = try #require(Triangulator.triangulate(points: points, rings: [Array(0..<points.count)]))
        #expect(result.triangles.count / 3 == points.count - 2)
    }
}

/// Runs every ring dump in the folder named by STEPMESH_RINGS (written with STEPMESH_DUMP).
@Suite struct RingDumpTests {
    @Test func dumpedRings() throws {
        guard let folder = ProcessInfo.processInfo.environment["STEPMESH_RINGS"] else { return }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".json") }.sorted()
        Triangulator.validating = true
        defer { Triangulator.validating = false }
        for file in files {
            let rings = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(file))) as! [[[Double]]]
            var points: [Vec2] = []
            var indices: [[Int]] = []
            for ring in rings {
                indices.append(Array(points.count..<(points.count + ring.count)))
                points += ring.map { Vec2($0[0], $0[1]) }
            }
            #expect(Triangulator.triangulate(points: points, rings: indices) != nil, "\(file)")
        }
    }
}
