#!/usr/bin/env python3
"""Counts which STEP entity types the KiCad 3D library uses (per file and in total)."""
import json, os, re, sys
from collections import Counter
from multiprocessing import Pool

NAME = re.compile(rb"\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(")


def statements(data: bytes):
    """Splits a STEP file into statements at ';' outside strings."""
    out, start, i, n, inq = [], 0, 0, len(data), False
    find = data.find
    while i < n:
        if inq:
            j = find(b"'", i)
            if j < 0:
                break
            if j + 1 < n and data[j + 1:j + 2] == b"'":
                i = j + 2
                continue
            inq, i = False, j + 1
            continue
        q, s = find(b"'", i), find(b";", i)
        if s < 0:
            break
        if 0 <= q < s:
            inq, i = True, q + 1
            continue
        out.append(data[start:s])
        start = i = s + 1
    return out


def complex_parts(body: bytes):
    """Top-level entity names inside '( A(...) B(...) )'."""
    names, depth, i, n = [], 0, 0, len(body)
    while i < n:
        c = body[i:i + 1]
        if c == b"'":
            j = body.find(b"'", i + 1)
            while j >= 0 and body[j + 1:j + 2] == b"'":
                j = body.find(b"'", j + 2)
            i = (j if j >= 0 else n) + 1
            continue
        if c == b"(":
            if depth == 1:
                m = re.search(rb"([A-Za-z_][A-Za-z0-9_]*)\s*$", body[:i])
                if m:
                    names.append(m.group(1).decode().upper())
            depth += 1
        elif c == b")":
            depth -= 1
        i += 1
    return names


def analyse(path):
    data = open(path, "rb").read()
    types = Counter()
    head = {}
    bspl = Counter()
    for st in statements(data):
        st = st.strip()
        if st.startswith(b"#"):
            eq = st.find(b"=")
            body = st[eq + 1:].lstrip()
            if body.startswith(b"("):
                parts = complex_parts(body)
                for p in parts:
                    types[p] += 1
                types["COMPLEX:" + "+".join(sorted(parts))] += 1
                if "B_SPLINE_SURFACE" in parts:
                    bspl["surf_rational" if "RATIONAL_B_SPLINE_SURFACE" in parts else "surf_plain"] += 1
                if "B_SPLINE_CURVE" in parts:
                    bspl["curve_rational" if "RATIONAL_B_SPLINE_CURVE" in parts else "curve_plain"] += 1
            else:
                m = NAME.match(body)
                if m:
                    t = m.group(1).decode().upper()
                    types[t] += 1
                    if t == "B_SPLINE_SURFACE_WITH_KNOTS":
                        d = re.match(rb"B_SPLINE_SURFACE_WITH_KNOTS\s*\(\s*'[^']*'\s*,\s*(\d+)\s*,\s*(\d+)", body)
                        if d:
                            bspl[f"surf_deg_{int(d.group(1))}x{int(d.group(2))}"] += 1
                    elif t == "B_SPLINE_CURVE_WITH_KNOTS":
                        d = re.match(rb"B_SPLINE_CURVE_WITH_KNOTS\s*\(\s*'[^']*'\s*,\s*(\d+)", body)
                        if d:
                            bspl[f"curve_deg_{int(d.group(1))}"] += 1
        else:
            for key in (b"FILE_SCHEMA", b"FILE_NAME"):
                if st.startswith(key):
                    head[key.decode()] = st.decode("latin-1")[:400]
    system = ""
    fn = head.get("FILE_NAME", "")
    strs = re.findall(r"'((?:[^']|'')*)'", fn)
    if len(strs) >= 5:
        system = (strs[-2] + " | " + strs[-1])[:120]
    schema = re.findall(r"'([^']*)'", head.get("FILE_SCHEMA", ""))
    return {"path": path, "size": len(data), "types": dict(types), "bspline": dict(bspl),
            "schema": schema[0] if schema else "", "system": system}


def main():
    root, out = sys.argv[1], sys.argv[2]
    files = sorted(os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs if f.lower().endswith((".step", ".stp")))
    with Pool(os.cpu_count()) as pool, open(out, "w") as fh:
        for i, r in enumerate(pool.imap_unordered(analyse, files, chunksize=8)):
            r["path"] = os.path.relpath(r["path"], root)
            fh.write(json.dumps(r) + "\n")
            if i % 500 == 0:
                print(i, file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
