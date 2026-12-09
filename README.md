# STEPMesh

A STEP reader in pure Swift. It reads STEP files (ISO 10303-21; AP203, AP214 and AP242) and
turns their solids into coloured triangle meshes, ready for RealityKit, SceneKit or Metal.

- No dependencies beyond Foundation; no C++, no OpenCascade.
- Reads assemblies, colours (per solid, shell or face, including transparency) and units.
- Fast: about two and a half times faster than OpenCascade on the same files and tolerance.
- MIT licensed.

STEPMesh was written for [Copper](https://copper-app.com), a viewer for KiCad and EAGLE boards
on iPhone, iPad and Mac, which shows the parts of a board with the 3D models of KiCad's library.
It is meant to read the models electronics libraries ship, not to be a CAD kernel.

## Status

Early, and growing in stages. What it reads today:

| | Supported | Planned |
|---|---|---|
| Shapes | `MANIFOLD_SOLID_BREP`, `BREP_WITH_VOIDS`, `SHELL_BASED_SURFACE_MODEL`, `MAPPED_ITEM` | tessellated shapes (AP242) |
| Surfaces | plane, cylinder | cone, sphere, torus; B-spline (rational too); surfaces of revolution and extrusion |
| Curves | line, circle, ellipse, B-spline (rational too) | hyperbola, parabola |
| Structure | assemblies (`NEXT_ASSEMBLY_USAGE_OCCURRENCE`), styles, length units | |

Faces on surfaces it does not read yet are left out and counted in the report, so a file always
comes back with what could be read.

### Measured on KiCad's library

The yardstick is the 3D library of [KiCad](https://www.kicad.org) 10.0.8: 7,256 STEP files,
2.6 million faces. Counting what those files use gives the order of the stages:

| Stage | Adds | Files fully readable |
|---|---|---|
| 1 (done) | plane and cylinder; line, circle, ellipse, B-spline curves | 54.0 % |
| 2 | cone, sphere, torus | about 74 % |
| 3 | B-spline surfaces | about 88 % |
| 4 | rational B-spline surfaces, surfaces of revolution and extrusion | about 99 % |

Today 97.5 % of all faces in the library are meshed. For the 3,920 files read completely,
STEPMesh's meshes match OpenCascade's: the surface area differs by 0.007 % in the median and
by less than 1 % in all but one file (1.1 %). See `Tools/occt-reference` for the comparison.

## Use

```swift
import STEPMesh

let model = try STEPReader.read(contentsOf: url)
for mesh in model.meshes {
    // mesh.positions, mesh.normals: [SIMD3<Float>] in millimetres
    // mesh.indices: [UInt32], three per triangle, counter-clockwise from outside
    // mesh.colour: the file's colour for these faces, if it gives one
}
if !model.report.isComplete {
    print(model.report.skipped)  // for example ["surface SPHERICAL_SURFACE": 4]
}
```

How finely curves are cut is set with `MeshOptions`: the largest angle a facet may span, and the
largest distance between facet and surface, relative to the model's size or in millimetres.

Add it with Swift Package Manager:

```swift
.package(url: "https://github.com/appfruits/STEPMesh.git", branch: "main")
```

## steptool

```sh
swift run -c release steptool mesh part.step -o part.obj   # mesh one file, write OBJ and MTL
swift run -c release steptool survey <folder> -o out.jsonl # read every file below a folder
```

`STEPMESH_DEBUG=1` names faces that could not be meshed, with the reason.

## How it works

1. `Part21.swift` parses the exchange structure into records.
2. `Interpreter.swift` finds units, colours, the assembly tree and the solids, and walks shells
   to faces.
3. `Curves.swift` samples every edge once, so neighbouring faces share their boundary points
   and the mesh stays closed.
4. `FaceMesher.swift` maps a face's loops into the surface's (u, v) parameters, unwrapping and
   cutting loops on surfaces that close around.
5. `Triangulator.swift` triangulates the region (constrained Delaunay, with boundary crossings
   resolved) and adds points inside until the facets are within tolerance of the surface.

## Contributing

Issues and pull requests are welcome, especially files that come out wrong. Please attach the
STEP file, or say where it can be found, and what you expected.

`Tools/make-fixtures.py` writes the small test files in `Tests/STEPMeshTests/Fixtures`;
`Tools/census.py` counts the entity types a folder of STEP files uses.

## Licence

MIT, see [LICENSE](LICENSE). STEPMesh contains no code from OpenCascade or other CAD kernels.
STEP files from KiCad's library are not part of this repository; they are licensed by the KiCad
project under CC BY-SA 4.0 with an exception for designs that use them.
