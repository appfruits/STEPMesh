# STEPMesh

A STEP reader in pure Swift. It reads STEP files (ISO 10303-21; AP203, AP214 and AP242) and
turns their solids into coloured triangle meshes, ready for RealityKit, SceneKit or Metal.

- No dependencies beyond Foundation; no C++, no OpenCascade.
- Reads assemblies, colours (per solid, shell or face, including transparency) and units.
- Fast: about three times faster than OpenCascade on the same files and tolerance.
- MIT licensed.

STEPMesh was written for [Copper](https://copper-app.com), a viewer for KiCad and EAGLE boards
on iPhone, iPad and Mac, which shows the parts of a board with the 3D models of KiCad's library.
It is meant to read the models electronics libraries ship, not to be a CAD kernel.

## Status

It reads every file of KiCad's 3D library. What it supports:

| | Supported | Planned |
|---|---|---|
| Shapes | `MANIFOLD_SOLID_BREP`, `BREP_WITH_VOIDS`, `SHELL_BASED_SURFACE_MODEL`, `MAPPED_ITEM` | tessellated shapes (AP242) |
| Surfaces | plane, cylinder, cone, sphere, torus, B-spline (rational too), surfaces of revolution and of linear extrusion | offset surfaces |
| Curves | line, circle, ellipse, hyperbola, parabola, B-spline (rational too) | |
| Structure | assemblies (`NEXT_ASSEMBLY_USAGE_OCCURRENCE`), styles, length and angle units | |

Faces on surfaces it does not read are left out and counted in the report, so a file always
comes back with what could be read.

### Measured on KiCad's library

The yardstick is the 3D library of [KiCad](https://www.kicad.org) 10.0.8: 7,256 STEP files,
2.6 million faces. Counting what those files use gives the order of the stages:

| Stage | Adds | Files fully readable |
|---|---|---|
| 1 (done) | plane and cylinder; line, circle, ellipse, B-spline curves | 54.0 % |
| 2 (done) | cone, sphere, torus; hyperbola, parabola | 80.1 % |
| 3 (done) | B-spline surfaces, rational ones too | 91.4 % |
| 4 (done) | surfaces of revolution and of linear extrusion | **100 %** |

Every one of the library's 7,256 files and 2,613,683 faces is meshed. STEPMesh's meshes match
OpenCascade's: the surface area differs by less than 1 % in 7,078 files and by less than 2 %
in all but ten. In six of those ten, OpenCascade is the one that is wrong, as checking the faces
by hand shows: it leaves out the lid of two inductors and a face of another, fills a hole in an
LED's flange, takes a fillet of a pressure sensor three-quarters of the way round instead of a
quarter, and splits a module's board face differently from its edges. The other four are fine
threads, a fifth of a millimetre deep on parts two centimetres long, and a wound coil, which the
default tolerance renders coarsely; their volume still matches. STEPMesh makes fewer triangles
than OpenCascade (38.9 against 42.5 million) in well under half the time. See
`Tools/occt-reference` for the comparison.

Files of unknown origin are safe to read: nesting, sizes and counts are limited, and broken
geometry is reported per face instead of stopping the reader.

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

`STEPMESH_DEBUG=1` names faces that could not be meshed, with the reason; `STEPMESH_TRACE_FACE=<id>`
traces how one face is mapped and triangulated.

## Quick Look for Finder

`Examples/QuickLook` is a Quick Look extension for macOS built on STEPMesh: press Space on a
STEP file in Finder to turn it around in 3D, and see the models themselves as Finder's icons.
See its [README](Examples/QuickLook/README.md) to build and install it.

## How it works

1. `Part21.swift` parses the exchange structure into records.
2. `Interpreter.swift` finds units, colours, the assembly tree and the solids, and walks shells
   to faces.
3. `Curves.swift` samples every edge once, so neighbouring faces share their boundary points
   and the mesh stays closed.
4. `FaceMesher.swift` maps a face's loops into the surface's (u, v) parameters, unwrapping and
   cutting loops on surfaces that close around.
5. `BSplineSurface.swift` and `SweptSurface.swift` evaluate B-spline and swept surfaces and find
   the parameters of points on them.
6. `Triangulator.swift` triangulates the region (constrained Delaunay, with boundary crossings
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
