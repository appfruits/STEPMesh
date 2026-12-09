# Building the OCCT reference

`occt_reference` reads STEP files with Open CASCADE Technology and prints, per file, the faces,
triangles, area, volume and bounds of OCCT's mesh. STEPMesh is checked against it.

This tool is for development only. It is **not** part of the STEPMesh library, and nothing of
OCCT is distributed with STEPMesh. OCCT is licensed under the LGPL 2.1 with the Open CASCADE
exception; build it yourself (the toolkits `TKDESTEP TKXCAF TKRWMesh TKMesh` are enough) and
link the tool against it:

```sh
clang++ -std=c++17 -O2 -I $OCCT/include occt_reference.cpp $OCCT/lib/libocct.a -o occt_reference
```

Compare a whole folder:

```sh
swift run -c release steptool survey <folder> -o ours.jsonl
(cd <folder> && find . -name '*.step' | sed 's|^\./||') | ./occt_reference <folder> > occt.jsonl
python3 compare.py ours.jsonl occt.jsonl
```

Set `OCCT_AREAS=1` to have the area of every face printed on standard error, and
`STEPMESH_AREAS=1` for the same from `steptool mesh`.
