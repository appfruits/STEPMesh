#!/usr/bin/env python3
"""Writes the small STEP files the tests read: a coloured cube, and cylinders whose round face is
bounded either by a seam edge or by two full circles. Run from the repository's root:

    python3 Tools/make-fixtures.py
"""
import math
import os

OUT = os.path.join(os.path.dirname(__file__), "..", "Tests", "STEPMeshTests", "Fixtures")


class Writer:
    def __init__(self):
        self.lines = []

    def add(self, text):
        self.lines.append(text)
        return f"#{len(self.lines)}"

    def point(self, p):
        return self.add(f"CARTESIAN_POINT('',({p[0]:.6f},{p[1]:.6f},{p[2]:.6f}))")

    def direction(self, d):
        return self.add(f"DIRECTION('',({d[0]:.6f},{d[1]:.6f},{d[2]:.6f}))")

    def placement(self, origin, axis=(0, 0, 1), ref=(1, 0, 0)):
        return self.add(f"AXIS2_PLACEMENT_3D('',{self.point(origin)},{self.direction(axis)},{self.direction(ref)})")

    def vertex(self, p):
        return self.add(f"VERTEX_POINT('',{self.point(p)})")

    def line_edge(self, v1, p1, v2, p2):
        d = [b - a for a, b in zip(p1, p2)]
        n = math.sqrt(sum(x * x for x in d))
        vec = self.add(f"VECTOR('',{self.direction([x / n for x in d])},{n:.6f})")
        line = self.add(f"LINE('',{self.point(p1)},{vec})")
        return self.add(f"EDGE_CURVE('',{v1},{v2},{line},.T.)")

    def circle_edge(self, v, centre, axis, ref, radius):
        circle = self.add(f"CIRCLE('',{self.placement(centre, axis, ref)},{radius:.6f})")
        return self.add(f"EDGE_CURVE('',{v},{v},{circle},.T.)")

    def loop(self, edges, outer=True):
        oriented = ",".join(self.add(f"ORIENTED_EDGE('',*,*,{e},{'.T.' if f else '.F.'})") for e, f in edges)
        loop = self.add(f"EDGE_LOOP('',({oriented}))")
        return self.add(f"{'FACE_OUTER_BOUND' if outer else 'FACE_BOUND'}('',{loop},.T.)")

    def face(self, bounds, surface, same_sense=True):
        return self.add(f"ADVANCED_FACE('',({','.join(bounds)}),{surface},{'.T.' if same_sense else '.F.'})")

    def colour(self, item, rgb):
        c = self.add(f"COLOUR_RGB('',{rgb[0]},{rgb[1]},{rgb[2]})")
        fill = self.add(f"FILL_AREA_STYLE_COLOUR('',{c})")
        area = self.add(f"FILL_AREA_STYLE('',({fill}))")
        surface = self.add(f"SURFACE_STYLE_FILL_AREA({area})")
        side = self.add(f"SURFACE_SIDE_STYLE('',({surface}))")
        usage = self.add(f"SURFACE_STYLE_USAGE(.BOTH.,{side})")
        style = self.add(f"PRESENTATION_STYLE_ASSIGNMENT(({usage}))")
        return self.add(f"STYLED_ITEM('color',({style}),{item})")

    def finish(self, faces, name, styled=()):
        shell = self.add(f"CLOSED_SHELL('',({','.join(faces)}))")
        solid = self.add(f"MANIFOLD_SOLID_BREP('{name}',{shell})")
        unit = self.add("( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) )")
        angle = self.add("( NAMED_UNIT(*) PLANE_ANGLE_UNIT() SI_UNIT($,.RADIAN.) )")
        solid_angle = self.add("( NAMED_UNIT(*) SI_UNIT($,.STERADIAN.) SOLID_ANGLE_UNIT() )")
        uncertainty = self.add(f"UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-07),{unit},'distance_accuracy_value','')")
        context = self.add(
            f"( GEOMETRIC_REPRESENTATION_CONTEXT(3) GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT(({uncertainty})) "
            f"GLOBAL_UNIT_ASSIGNED_CONTEXT(({unit},{angle},{solid_angle})) REPRESENTATION_CONTEXT('','') )")
        rep = self.add(f"ADVANCED_BREP_SHAPE_REPRESENTATION('',({solid}),{context})")
        application = self.add("APPLICATION_CONTEXT('automotive_design')")
        self.add(f"APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,{application})")
        product_context = self.add(f"PRODUCT_CONTEXT('',{application},'mechanical')")
        product = self.add(f"PRODUCT('{name}','{name}','',({product_context}))")
        formation = self.add(f"PRODUCT_DEFINITION_FORMATION('','',{product})")
        definition_context = self.add(f"PRODUCT_DEFINITION_CONTEXT('part definition',{application},'design')")
        definition = self.add(f"PRODUCT_DEFINITION('design','',{formation},{definition_context})")
        shape = self.add(f"PRODUCT_DEFINITION_SHAPE('','',{definition})")
        self.add(f"SHAPE_DEFINITION_REPRESENTATION({shape},{rep})")
        styles = [self.colour(item, rgb) for item, rgb in styled]
        if styles:
            self.add(f"MECHANICAL_DESIGN_GEOMETRIC_PRESENTATION_REPRESENTATION('',({','.join(styles)}),{context})")
        body = "\n".join(f"#{i + 1}={line};" for i, line in enumerate(self.lines))
        return ("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('STEPMesh test fixture'),'2;1');\n"
                f"FILE_NAME('{name}.step','2026-12-09T00:00:00',(''),(''),'make-fixtures.py','','');\n"
                "FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\nENDSEC;\nDATA;\n"
                f"{body}\nENDSEC;\nEND-ISO-10303-21;\n")


def cube(size=10.0):
    w = Writer()
    s = size
    corners = [(x, y, z) for z in (0, s) for y in (0, s) for x in (0, s)]
    verts = [w.vertex(p) for p in corners]
    edges = {}

    def edge(a, b):
        if (a, b) in edges:
            return edges[(a, b)], True
        if (b, a) in edges:
            return edges[(b, a)], False
        edges[(a, b)] = w.line_edge(verts[a], corners[a], verts[b], corners[b])
        return edges[(a, b)], True

    # Corners counter-clockwise seen from outside, with each face's normal.
    faces_def = [
        ([0, 2, 3, 1], (0, 0, -1), (1, 0, 0)),
        ([4, 5, 7, 6], (0, 0, 1), (1, 0, 0)),
        ([0, 1, 5, 4], (0, -1, 0), (1, 0, 0)),
        ([2, 6, 7, 3], (0, 1, 0), (1, 0, 0)),
        ([0, 4, 6, 2], (-1, 0, 0), (0, 1, 0)),
        ([1, 3, 7, 5], (1, 0, 0), (0, 1, 0)),
    ]
    faces = []
    for loop, normal, ref in faces_def:
        bound = w.loop([edge(loop[i], loop[(i + 1) % 4]) for i in range(4)])
        plane = w.add(f"PLANE('',{w.placement(corners[loop[0]], normal, ref)})")
        faces.append(w.face([bound], plane))
    red, blue = (0.8, 0.1, 0.1), (0.1, 0.2, 0.8)
    return w.finish(faces, "cube", styled=[(faces[1], blue)] + [(f, red) for f in faces[:1] + faces[2:]])


def cylinder(seam, radius=5.0, height=20.0):
    w = Writer()
    bottom, top = (0, 0, 0), (0, 0, height)
    start_bottom, start_top = (radius, 0, 0), (radius, 0, height)
    vb, vt = w.vertex(start_bottom), w.vertex(start_top)
    cb = w.circle_edge(vb, bottom, (0, 0, 1), (1, 0, 0), radius)
    ct = w.circle_edge(vt, top, (0, 0, 1), (1, 0, 0), radius)
    surface = w.add(f"CYLINDRICAL_SURFACE('',{w.placement(bottom)},{radius:.6f})")
    if seam:
        s = w.line_edge(vb, start_bottom, vt, start_top)
        side = w.face([w.loop([(cb, True), (s, True), (ct, False), (s, False)])], surface)
    else:
        side = w.face([w.loop([(cb, True)]), w.loop([(ct, False)], outer=False)], surface)
    bottom_face = w.face([w.loop([(cb, False)])], w.add(f"PLANE('',{w.placement(bottom, (0, 0, -1), (1, 0, 0))})"))
    top_face = w.face([w.loop([(ct, True)])], w.add(f"PLANE('',{w.placement(top)})"))
    return w.finish([side, bottom_face, top_face], "cylinder-seam" if seam else "cylinder-two-circles")


def hemisphere(radius=5.0):
    """A dome: the upper half of a sphere, bounded by its equator, on a disc."""
    w = Writer()
    v = w.vertex((radius, 0, 0))
    equator = w.circle_edge(v, (0, 0, 0), (0, 0, 1), (1, 0, 0), radius)
    sphere = w.add(f"SPHERICAL_SURFACE('',{w.placement((0, 0, 0))},{radius:.6f})")
    dome = w.face([w.loop([(equator, True)])], sphere)
    disc = w.face([w.loop([(equator, False)])], w.add(f"PLANE('',{w.placement((0, 0, 0), (0, 0, -1), (1, 0, 0))})"))
    return w.finish([dome, disc], "hemisphere")


def cone(radius=5.0, height=10.0):
    """A cone standing on a disc, its apex a vertex loop."""
    w = Writer()
    v = w.vertex((radius, 0, 0))
    base = w.circle_edge(v, (0, 0, 0), (0, 0, 1), (1, 0, 0), radius)
    apex = w.vertex((0, 0, height))
    apex_loop = w.add(f"FACE_BOUND('',{w.add(f'VERTEX_LOOP({chr(39)}{chr(39)},{apex})')},.T.)")
    semi_angle = -math.atan(radius / height)
    surface = w.add(f"CONICAL_SURFACE('',{w.placement((0, 0, 0))},{radius:.6f},{semi_angle:.9f})")
    side = w.face([w.loop([(base, True)]), apex_loop], surface)
    disc = w.face([w.loop([(base, False)])], w.add(f"PLANE('',{w.placement((0, 0, 0), (0, 0, -1), (1, 0, 0))})"))
    return w.finish([side, disc], "cone")


def torus(major=10.0, minor=3.0):
    """A whole torus: one face without edges."""
    w = Writer()
    surface = w.add(f"TOROIDAL_SURFACE('',{w.placement((0, 0, 0))},{major:.6f},{minor:.6f})")
    face = w.add(f"ADVANCED_FACE('',(),{surface},.T.)")
    return w.finish([face], "torus")


def nurbs_cylinder(radius=5.0, height=20.0):
    """A cylinder whose side is an exact rational B-spline (a NURBS circle swept up), closed
    around, between two discs."""
    w = Writer()
    bottom, top = (0, 0, 0), (0, 0, height)
    vb, vt = w.vertex((radius, 0, 0)), w.vertex((radius, 0, height))
    cb = w.circle_edge(vb, bottom, (0, 0, 1), (1, 0, 0), radius)
    ct = w.circle_edge(vt, top, (0, 0, 1), (1, 0, 0), radius)
    ring = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1), (1, 0)]
    h = math.sqrt(2) / 2
    weights = [1, h, 1, h, 1, h, 1, h, 1]
    rows = []
    for x, y in ring:
        rows.append("(" + ",".join(w.point((radius * x, radius * y, z)) for z in (0, height)) + ")")
    weight_rows = ",".join(f"({wt},{wt})" for wt in weights)
    surface = w.add(
        f"( BOUNDED_SURFACE() B_SPLINE_SURFACE(2,1,({','.join(rows)}),.UNSPECIFIED.,.T.,.F.,.F.) "
        f"B_SPLINE_SURFACE_WITH_KNOTS((3,2,2,2,3),(2,2),(0.,0.25,0.5,0.75,1.),(0.,1.),.UNSPECIFIED.) "
        f"GEOMETRIC_REPRESENTATION_ITEM() RATIONAL_B_SPLINE_SURFACE(({weight_rows})) "
        f"REPRESENTATION_ITEM('') SURFACE() )")
    side = w.face([w.loop([(cb, True)]), w.loop([(ct, False)], outer=False)], surface)
    bottom_face = w.face([w.loop([(cb, False)])], w.add(f"PLANE('',{w.placement(bottom, (0, 0, -1), (1, 0, 0))})"))
    top_face = w.face([w.loop([(ct, True)])], w.add(f"PLANE('',{w.placement(top)})"))
    return w.finish([side, bottom_face, top_face], "nurbs-cylinder")


def revolved_cylinder(radius=5.0, height=20.0):
    """A cylinder whose side is a line turned about the axis."""
    w = Writer()
    bottom, top = (0, 0, 0), (0, 0, height)
    vb, vt = w.vertex((radius, 0, 0)), w.vertex((radius, 0, height))
    cb = w.circle_edge(vb, bottom, (0, 0, 1), (1, 0, 0), radius)
    ct = w.circle_edge(vt, top, (0, 0, 1), (1, 0, 0), radius)
    vector = w.add(f"VECTOR('',{w.direction((0, 0, 1))},1.)")
    line = w.add(f"LINE('',{w.point((radius, 0, 0))},{vector})")
    axis = w.add(f"AXIS1_PLACEMENT('',{w.point((0, 0, 0))},{w.direction((0, 0, 1))})")
    surface = w.add(f"SURFACE_OF_REVOLUTION('',{line},{axis})")
    side = w.face([w.loop([(cb, True)]), w.loop([(ct, False)], outer=False)], surface)
    bottom_face = w.face([w.loop([(cb, False)])], w.add(f"PLANE('',{w.placement(bottom, (0, 0, -1), (1, 0, 0))})"))
    top_face = w.face([w.loop([(ct, True)])], w.add(f"PLANE('',{w.placement(top)})"))
    return w.finish([side, bottom_face, top_face], "revolved-cylinder")


def revolved_torus(major=10.0, minor=3.0):
    """A whole torus: a circle beside the axis turned about it, a face without edges."""
    w = Writer()
    circle = w.add(f"CIRCLE('',{w.placement((major, 0, 0), (0, -1, 0), (1, 0, 0))},{minor:.6f})")
    axis = w.add(f"AXIS1_PLACEMENT('',{w.point((0, 0, 0))},{w.direction((0, 0, 1))})")
    surface = w.add(f"SURFACE_OF_REVOLUTION('',{circle},{axis})")
    face = w.add(f"ADVANCED_FACE('',(),{surface},.T.)")
    return w.finish([face], "revolved-torus")


def extruded_cylinder(radius=5.0, height=20.0):
    """A cylinder whose side is a circle swept straight up."""
    w = Writer()
    bottom, top = (0, 0, 0), (0, 0, height)
    vb, vt = w.vertex((radius, 0, 0)), w.vertex((radius, 0, height))
    cb = w.circle_edge(vb, bottom, (0, 0, 1), (1, 0, 0), radius)
    ct = w.circle_edge(vt, top, (0, 0, 1), (1, 0, 0), radius)
    circle = w.add(f"CIRCLE('',{w.placement(bottom)},{radius:.6f})")
    vector = w.add(f"VECTOR('',{w.direction((0, 0, 1))},1.)")
    surface = w.add(f"SURFACE_OF_LINEAR_EXTRUSION('',{circle},{vector})")
    side = w.face([w.loop([(cb, True)]), w.loop([(ct, False)], outer=False)], surface)
    bottom_face = w.face([w.loop([(cb, False)])], w.add(f"PLANE('',{w.placement(bottom, (0, 0, -1), (1, 0, 0))})"))
    top_face = w.face([w.loop([(ct, True)])], w.add(f"PLANE('',{w.placement(top)})"))
    return w.finish([side, bottom_face, top_face], "extruded-cylinder")


os.makedirs(OUT, exist_ok=True)
for name, text in [("cube.step", cube()), ("cylinder-seam.step", cylinder(True)), ("cylinder-two-circles.step", cylinder(False)),
                   ("hemisphere.step", hemisphere()), ("cone.step", cone()), ("torus.step", torus()),
                   ("nurbs-cylinder.step", nurbs_cylinder()), ("revolved-cylinder.step", revolved_cylinder()),
                   ("revolved-torus.step", revolved_torus()), ("extruded-cylinder.step", extruded_cylinder())]:
    with open(os.path.join(OUT, name), "w") as fh:
        fh.write(text)
    print("wrote", name)
