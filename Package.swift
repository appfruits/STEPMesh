// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "STEPMesh",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16), .visionOS(.v1)],
    products: [
        .library(name: "STEPMesh", targets: ["STEPMesh"]),
        .executable(name: "steptool", targets: ["steptool"]),
    ],
    targets: [
        // Reads STEP files (ISO 10303-21) and turns their B-rep solids into coloured triangle meshes.
        // Pure Swift, Foundation only. No unsafe flags, so that it can be used as a remote dependency.
        .target(name: "STEPMesh"),
        // Command line tool: mesh one file, or survey a whole folder of files.
        .executableTarget(name: "steptool", dependencies: ["STEPMesh"]),
        .testTarget(name: "STEPMeshTests", dependencies: ["STEPMesh"], resources: [.copy("Fixtures")]),
    ]
)
