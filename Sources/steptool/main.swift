import Foundation
import STEPMesh

/// steptool mesh <file.step> [-o out.obj]
/// steptool survey <folder> [-o results.jsonl]
///
/// `mesh` reads one file and can write it as Wavefront OBJ. `survey` reads every STEP file
/// below a folder and writes one line of JSON per file with what came out, for comparing
/// with other readers.

struct Measures {
    var triangles = 0
    var area = 0.0
    var volume = 0.0
    var low = SIMD3<Double>(repeating: .infinity)
    var high = SIMD3<Double>(repeating: -.infinity)

    init(_ model: STEPModel) {
        for mesh in model.meshes {
            triangles += mesh.triangleCount
            var k = 0
            while k + 2 < mesh.indices.count {
                let a = SIMD3<Double>(mesh.positions[Int(mesh.indices[k])])
                let b = SIMD3<Double>(mesh.positions[Int(mesh.indices[k + 1])])
                let c = SIMD3<Double>(mesh.positions[Int(mesh.indices[k + 2])])
                let n = cross(b - a, c - a)
                area += (n * n).sum().squareRoot() / 2
                volume += (a * cross(b, c)).sum() / 6
                low = pointwiseMin(low, pointwiseMin(a, pointwiseMin(b, c)))
                high = pointwiseMax(high, pointwiseMax(a, pointwiseMax(b, c)))
                k += 3
            }
        }
    }

    private func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}

func writeOBJ(_ model: STEPModel, to url: URL) throws {
    var obj = "mtllib \(url.deletingPathExtension().lastPathComponent).mtl\n"
    var mtl = ""
    var base = 1
    for (i, mesh) in model.meshes.enumerated() {
        let c = mesh.colour ?? Colour(red: 0.7, green: 0.7, blue: 0.7)
        mtl += "newmtl m\(i)\nKd \(c.red) \(c.green) \(c.blue)\nd \(c.alpha)\n"
        obj += "o mesh\(i)\nusemtl m\(i)\n"
        for p in mesh.positions { obj += "v \(p.x) \(p.y) \(p.z)\n" }
        for n in mesh.normals { obj += "vn \(n.x) \(n.y) \(n.z)\n" }
        var k = 0
        while k + 2 < mesh.indices.count {
            let a = Int(mesh.indices[k]) + base, b = Int(mesh.indices[k + 1]) + base, c = Int(mesh.indices[k + 2]) + base
            obj += "f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n"
            k += 3
        }
        base += mesh.positions.count
    }
    try obj.write(to: url, atomically: true, encoding: .utf8)
    try mtl.write(to: url.deletingPathExtension().appendingPathExtension("mtl"), atomically: true, encoding: .utf8)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first, arguments.count >= 2 else {
    fail("usage: steptool mesh <file.step> [-o out.obj] | steptool survey <folder> [-o results.jsonl]")
}
let input = URL(fileURLWithPath: arguments[1])
var output: URL?
if let o = arguments.firstIndex(of: "-o"), o + 1 < arguments.count { output = URL(fileURLWithPath: arguments[o + 1]) }

switch command {
case "mesh":
    let start = Date()
    do {
        var options = MeshOptions()
        if let a = ProcessInfo.processInfo.environment["STEPMESH_ANGLE"].flatMap(Double.init) { options.angularDeflection = a }
        if let d = ProcessInfo.processInfo.environment["STEPMESH_DEFLECTION"].flatMap(Double.init) { options.absoluteDeflection = d }
        let model = try STEPReader.read(contentsOf: input, options: options)
        let m = Measures(model)
        print("faces \(model.report.meshedFaces)/\(model.report.faces), meshes \(model.meshes.count), triangles \(m.triangles)")
        print(String(format: "area %.4f mm², volume %.4f mm³, time %.1f ms", m.area, m.volume, Date().timeIntervalSince(start) * 1000))
        print("bounds \(m.low) … \(m.high)")
        for (reason, count) in model.report.skipped.sorted(by: { $0.value > $1.value }) { print("skipped \(count)× \(reason)") }
        for (name, count) in model.report.unsupportedShapes { print("unsupported \(count)× \(name)") }
        if let output { try writeOBJ(model, to: output) }
    } catch {
        fail("\(input.path): \(error)")
    }

case "survey":
    let files = (FileManager.default.enumerator(at: input, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
        .filter { ["step", "stp"].contains($0.pathExtension.lowercased()) }
        .sorted { $0.path < $1.path }
    var lines = [String](repeating: "", count: files.count)
    let lock = NSLock()
    var complete = 0, failed = 0, faces = 0, meshed = 0
    var reasons: [String: Int] = [:]
    var filesByReason: [String: Int] = [:]
    let started = Date()
    DispatchQueue.concurrentPerform(iterations: files.count) { i in
        let url = files[i]
        let relative = String(url.path.dropFirst(input.path.count + 1))
        let t0 = Date()
        var entry: [String: Any] = ["path": relative]
        var fileReasons: [String: Int] = [:]
        do {
            let model = try STEPReader.read(contentsOf: url)
            let m = Measures(model)
            entry["faces"] = model.report.faces
            entry["meshed"] = model.report.meshedFaces
            entry["triangles"] = m.triangles
            entry["area"] = m.area
            entry["volume"] = m.volume
            entry["bounds"] = m.triangles > 0 ? [m.low.x, m.low.y, m.low.z, m.high.x, m.high.y, m.high.z] : []
            entry["colours"] = model.meshes.count
            fileReasons = model.report.skipped
            for (k, v) in model.report.unsupportedShapes { fileReasons["shape " + k, default: 0] += v }
            entry["skipped"] = fileReasons
            entry["ms"] = Date().timeIntervalSince(t0) * 1000
            lock.lock()
            if model.report.isComplete { complete += 1 }
            faces += model.report.faces
            meshed += model.report.meshedFaces
            lock.unlock()
        } catch {
            entry["error"] = "\(error)"
            fileReasons["error \(error)"] = 1
            lock.lock()
            failed += 1
            lock.unlock()
        }
        let data = try! JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
        lock.lock()
        lines[i] = String(decoding: data, as: UTF8.self)
        for (k, v) in fileReasons {
            reasons[k, default: 0] += v
            filesByReason[k, default: 0] += 1
        }
        lock.unlock()
    }
    if let output {
        try! (lines.joined(separator: "\n") + "\n").write(to: output, atomically: true, encoding: .utf8)
    }
    let percent = { (n: Int) in String(format: "%.1f%%", 100 * Double(n) / Double(max(files.count, 1))) }
    print("files \(files.count): complete \(complete) (\(percent(complete))), errors \(failed)")
    print("faces \(meshed)/\(faces) meshed (\(String(format: "%.2f%%", 100 * Double(meshed) / Double(max(faces, 1)))))")
    print(String(format: "time %.1f s", Date().timeIntervalSince(started)))
    for (reason, count) in reasons.sorted(by: { $0.value > $1.value }).prefix(25) {
        print("  \(count) faces in \(filesByReason[reason] ?? 0) files: \(reason)")
    }

default:
    fail("unknown command \(command)")
}
