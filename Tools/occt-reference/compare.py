#!/usr/bin/env python3
"""Compares a `steptool survey` result with `occt_reference` output, file by file.

    compare.py ours.jsonl occt.jsonl [how many differences to list]
"""
import json, math, sys
OURS, OCCT = sys.argv[1], sys.argv[2]
ours = {}
for l in open(OURS):
    r = json.loads(l); ours[r["path"]] = r
occt = {}
for l in open(OCCT):
    r = json.loads(l); occt[r["path"]] = r
complete = [p for p, r in ours.items() if r.get("faces") and r["faces"] == r["meshed"] and not r.get("skipped")]
print("complete in STEPMesh:", len(complete))
bad = []; ms_ours = ms_occt = 0; tri_ours = tri_occt = 0; occt_empty = 0
for p in complete:
    a, b = ours[p], occt.get(p)
    if not b or b.get("error") or not b.get("triangles"):
        bad.append((9, p, "occt failed")); continue
    if b.get("emptyFaces"): occt_empty += 1
    ms_ours += a["ms"]; ms_occt += b["ms"]; tri_ours += a["triangles"]; tri_occt += b["triangles"]
    ba, bb = a["bounds"], b["bounds"]
    diag = math.dist(bb[:3], bb[3:]) or 1
    dbox = max(abs(x - y) for x, y in zip(ba, bb)) / diag
    darea = abs(a["area"] - b["area"]) / max(b["area"], 1e-12)
    dvol = abs(a["volume"] - b["volume"]) / max(abs(b["volume"]), 1e-12)
    score = max(dbox, darea, dvol if abs(b["volume"]) > 1e-9 else 0)
    if score > 0.01: bad.append((score, p, f"box {dbox:.4f} area {darea:.4f} vol {dvol:.4f} ours {a['area']:.3f}/{a['volume']:.3f} occt {b['area']:.3f}/{b['volume']:.3f} occtEmpty {b.get('emptyFaces')}"))
print(f"agree within 1%: {len(complete)-len(bad)} of {len(complete)}; OCCT had empty faces in {occt_empty}")
print(f"time ours {ms_ours/1000:.1f}s  occt {ms_occt/1000:.1f}s  triangles ours {tri_ours}  occt {tri_occt}")
for s, p, d in sorted(bad, reverse=True)[:int(sys.argv[3]) if len(sys.argv) > 3 else 25]: print(f"{s:8.4f} {p}  {d}")
