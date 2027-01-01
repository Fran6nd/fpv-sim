#!/usr/bin/env python3
"""Builds the game's 3D models as binary glTF files in assets/models/.

Usage (from anywhere; Python 3.8+ standard library only):

    python3 scripts/build-models.py      # or: make models

This script is the source of truth for the models. The .glb files it writes are
committed next to it, so run it again and commit both whenever a shape changes.
Output is deterministic: the same script always writes the same bytes.

Conventions, shared with the simulation and the engine:
  - units are metres, +Y is up, the nose points toward -Z;
  - the origin is the centre of the airframe (of the box for the parcel);
  - every model has a root node with one mesh, split into one primitive per
    material; colours are plain glTF base colours, there are no textures;
  - a part that moves on its own is a child node with its own mesh, placed at
    its pivot: the node named `camera` is a tilting camera, which the renderer
    may turn about its X axis;
  - the material named `accent` is white and marks the parts the renderer
    tints with the owning player's colour.

Every file is parsed back after it is written and checked: container layout,
accessor bounds, index ranges, unit normals and the expected outer dimensions.
"""

import json
import math
import os
import struct
import sys
from collections import defaultdict

OUTPUT_DIRECTORY = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'assets', 'models')

# Faces meeting at less than this angle are shaded as one smooth surface.
CREASE_DEGREES = 40.0
# Vertices closer than this are the same point when normals are smoothed.
WELD = 1e-5

GLB_MAGIC = 0x46546C67
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
FLOAT = 5126
UNSIGNED_SHORT = 5123
UNSIGNED_INT = 5125
ARRAY_BUFFER = 34962
ELEMENT_ARRAY_BUFFER = 34963
TRIANGLES = 4

# name -> (red, green, blue, alpha), metallic, roughness. Primitives are written
# in this order, so see-through materials come last and blend over the rest.
MATERIALS = [
    ('carbon', (0.022, 0.023, 0.027, 1.0), 0.1, 0.55),
    ('shell_dark', (0.075, 0.078, 0.088, 1.0), 0.0, 0.70),
    ('shell_light', (0.125, 0.128, 0.138, 1.0), 0.0, 0.80),
    ('accent', (1.000, 1.000, 1.000, 1.0), 0.0, 0.60),
    ('metal', (0.620, 0.640, 0.670, 1.0), 0.9, 0.35),
    ('motor', (0.055, 0.055, 0.065, 1.0), 0.6, 0.45),
    ('battery', (0.040, 0.042, 0.050, 1.0), 0.0, 0.80),
    ('label', (0.850, 0.620, 0.060, 1.0), 0.0, 0.70),
    ('board', (0.050, 0.230, 0.130, 1.0), 0.0, 0.60),
    ('rubber', (0.012, 0.012, 0.014, 1.0), 0.0, 0.90),
    ('signal', (0.900, 0.200, 0.020, 1.0), 0.0, 0.60),
    ('lens', (0.050, 0.090, 0.220, 1.0), 0.2, 0.10),
    ('pale', (0.720, 0.730, 0.740, 1.0), 0.0, 0.70),
    ('prop', (0.110, 0.113, 0.125, 1.0), 0.0, 0.50),
    ('cardboard', (0.560, 0.380, 0.200, 1.0), 0.0, 0.90),
    ('tape', (0.740, 0.640, 0.430, 1.0), 0.0, 0.50),
    ('prop_disc', (0.780, 0.790, 0.800, 0.13), 0.0, 0.50),
]


# ---------------------------------------------------------------------------
# Vectors and transforms
# ---------------------------------------------------------------------------

def sub(a, b):
    return (a[0] - b[0], a[1] - b[1], a[2] - b[2])


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def dot(a, b):
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def length(a):
    return math.sqrt(dot(a, a))


# A transform is three rows of four numbers: a 3x3 matrix and a translation.

def translate(x, y, z):
    return ((1, 0, 0, x), (0, 1, 0, y), (0, 0, 1, z))


def scale(x, y, z):
    return ((x, 0, 0, 0), (0, y, 0, 0), (0, 0, z, 0))


def rotate_x(angle):
    c, s = math.cos(angle), math.sin(angle)
    return ((1, 0, 0, 0), (0, c, -s, 0), (0, s, c, 0))


def rotate_y(angle):
    c, s = math.cos(angle), math.sin(angle)
    return ((c, 0, s, 0), (0, 1, 0, 0), (-s, 0, c, 0))


def rotate_z(angle):
    c, s = math.cos(angle), math.sin(angle)
    return ((c, -s, 0, 0), (s, c, 0, 0), (0, 0, 1, 0))


def apply(transform, point):
    return tuple(row[0] * point[0] + row[1] * point[1] + row[2] * point[2] + row[3] for row in transform)


def determinant(transform):
    a, b, c = transform
    return (a[0] * (b[1] * c[2] - b[2] * c[1])
            - a[1] * (b[0] * c[2] - b[2] * c[0])
            + a[2] * (b[0] * c[1] - b[1] * c[0]))


def place(triangles, *transforms):
    """Applies the transforms in the order given. A mirroring transform turns
    the triangles inside out, so their winding is reversed to compensate."""
    for transform in transforms:
        mirrored = determinant(transform) < 0
        moved = []
        for triangle in triangles:
            a, b, c = (apply(transform, point) for point in triangle)
            moved.append((a, c, b) if mirrored else (a, b, c))
        triangles = moved
    return triangles


# ---------------------------------------------------------------------------
# Solids. Each returns a closed list of triangles wound counter-clockwise seen
# from outside.
# ---------------------------------------------------------------------------

def outward(triangles):
    """Orients a closed surface so its faces point away from its inside."""
    volume = sum(dot(a, cross(b, c)) for a, b, c in triangles)
    if volume < 0:
        return [(a, c, b) for a, b, c in triangles]
    return triangles


def centroid(ring):
    count = len(ring)
    return tuple(sum(point[axis] for point in ring) / count for axis in range(3))


def loft(rings):
    """Skins a stack of rings (equal point counts) and caps both ends. The caps
    fan out from the ring's centre, so rings must be visible from their centre."""
    triangles = []
    count = len(rings[0])
    for lower, upper in zip(rings, rings[1:]):
        for i in range(count):
            j = (i + 1) % count
            triangles.append((lower[i], lower[j], upper[j]))
            triangles.append((lower[i], upper[j], upper[i]))
    first, last = rings[0], rings[-1]
    first_centre, last_centre = centroid(first), centroid(last)
    for i in range(count):
        j = (i + 1) % count
        triangles.append((first_centre, first[j], first[i]))
        triangles.append((last_centre, last[i], last[j]))
    return outward(triangles)


def lathe(profile, segments, closed_profile=False):
    """Spins a profile of (radius, height) points around the Y axis. An open
    profile must start and end on the axis; a closed one makes a ring."""
    rings = []
    for step in range(segments):
        angle = 2 * math.pi * step / segments
        c, s = math.cos(angle), math.sin(angle)
        rings.append([(radius * c, height, radius * s) for radius, height in profile])
    spans = len(profile) if closed_profile else len(profile) - 1
    triangles = []
    for step in range(segments):
        here, there = rings[step], rings[(step + 1) % segments]
        for i in range(spans):
            j = (i + 1) % len(profile)
            triangles.append((here[i], here[j], there[j]))
            triangles.append((here[i], there[j], there[i]))
    return outward(triangles)


def rounded_rectangle(width, height, radius, steps=3):
    """Outline of a rectangle with rounded corners, centred on the origin."""
    points = []
    corners = ((1, 1), (-1, 1), (-1, -1), (1, -1))
    for index, (side_x, side_y) in enumerate(corners):
        centre_x = side_x * (width / 2 - radius)
        centre_y = side_y * (height / 2 - radius)
        for step in range(steps + 1):
            angle = (index + step / steps) * math.pi / 2
            points.append((centre_x + radius * math.cos(angle), centre_y + radius * math.sin(angle)))
    return points


def slab(outline, bottom, top):
    """Extrudes an outline drawn in the ground plane (x, z) from bottom to top."""
    return loft([[(x, bottom, z) for x, z in outline], [(x, top, z) for x, z in outline]])


def box(width, height, depth):
    half_x, half_z = width / 2, depth / 2
    outline = [(half_x, half_z), (-half_x, half_z), (-half_x, -half_z), (half_x, -half_z)]
    return slab(outline, -height / 2, height / 2)


def rounded_box(width, height, depth, radius):
    """A box whose four vertical edges are rounded."""
    return slab(rounded_rectangle(width, depth, radius), -height / 2, height / 2)


def cylinder(radius, height, segments=20):
    """A cylinder along the Y axis, centred on the origin."""
    half = height / 2
    return lathe([(0, -half), (radius, -half), (radius, half), (0, half)], segments)


def hull(stations, steps=3):
    """A body running along Z. Each station is (z, width, bottom, top, corner
    radius): a rounded rectangle cross-section at that point along the body."""
    rings = []
    for z, width, bottom, top, radius in stations:
        outline = rounded_rectangle(width, top - bottom, radius, steps)
        middle = (top + bottom) / 2
        rings.append([(x, middle + y, z) for x, y in outline])
    return loft(rings)


# ---------------------------------------------------------------------------
# Shared drone parts
# ---------------------------------------------------------------------------

class Model:
    def __init__(self):
        self.parts = defaultdict(list)
        self.children = []

    def add(self, material, triangles, *transforms):
        self.parts[material].extend(place(triangles, *transforms))

    def add_child(self, name, child, pivot, tilt):
        """Attaches another model as a named child node. Its geometry is given
        relative to `pivot` and the node is turned up by `tilt` radians."""
        self.children.append((name, child, pivot, tilt))


# Blade cross-section as (position along the chord, position across the
# thickness), both as fractions; the leading edge is at -0.5.
BLADE_SECTION = [(-0.5, 0.0), (-0.22, 0.5), (0.2, 0.4), (0.5, 0.0), (0.2, -0.3), (-0.22, -0.4)]
# Chord as a fraction of the widest chord, by fraction of the blade's length.
BLADE_CHORD = [(0.0, 0.50), (0.12, 0.74), (0.32, 1.0), (0.58, 0.92), (0.82, 0.68), (0.95, 0.40), (1.0, 0.16)]
BLADE_STATIONS = 10
BLADE_THICKNESS = 0.12          # of the local chord
BLADE_MIN_THICKNESS = 0.0007    # m
BLADE_MAX_PITCH = math.radians(38)
BLADE_TIP_START = 0.78          # of the blade's length, where a coloured tip begins


def interpolate(table, t):
    for (t0, v0), (t1, v1) in zip(table, table[1:]):
        if t <= t1:
            return v0 + (v1 - v0) * (t - t0) / (t1 - t0)
    return table[-1][1]


def blade(radius, hub_radius, chord, pitch, first=0.0, last=1.0):
    """One propeller blade along +X, twisted so that every section advances
    `pitch` metres per turn. It suits a propeller turning counter-clockwise
    seen from above: the leading edge faces -Z and sits higher. `first` and
    `last` keep only that stretch of the blade, as fractions of its length."""
    root = hub_radius * 0.6
    rings = []
    for station in range(BLADE_STATIONS + 1):
        t = first + (last - first) * station / BLADE_STATIONS
        reach = root + t * (radius - root)
        local_chord = chord * interpolate(BLADE_CHORD, t)
        thickness = max(local_chord * BLADE_THICKNESS, BLADE_MIN_THICKNESS)
        angle = min(math.atan2(pitch, 2 * math.pi * reach), BLADE_MAX_PITCH)
        c, s = math.cos(angle), math.sin(angle)
        rings.append([
            (reach, -u * local_chord * s + v * thickness * c, u * local_chord * c + v * thickness * s)
            for u, v in BLADE_SECTION
        ])
    return loft(rings)


def add_propeller(model, material, x, y, z, radius, hub_radius, chord, pitch, spin, phase,
                  tip_material=None):
    """Three blades and a hub centred at (x, y, z), plus a faint disc that
    suggests the blur of a spinning propeller. spin is +1 for counter-clockwise
    seen from above, -1 for clockwise. With a tip material, the outer end of
    every blade is made of it."""
    at = translate(x, y, z)
    handed = scale(1, 1, spin)
    if tip_material is None:
        sections = [(material, blade(radius, hub_radius, chord, pitch))]
    else:
        sections = [
            (material, blade(radius, hub_radius, chord, pitch, 0.0, BLADE_TIP_START)),
            (tip_material, blade(radius, hub_radius, chord, pitch, BLADE_TIP_START, 1.0)),
        ]
    for index in range(3):
        turned = rotate_y(phase + index * 2 * math.pi / 3)
        for section_material, section in sections:
            model.add(section_material, section, handed, turned, at)
    hub_height = chord * 0.55
    model.add(material, cylinder(hub_radius, hub_height, 16), at)
    model.add('metal', cylinder(hub_radius * 0.55, hub_height * 0.5, 6), translate(0, hub_height * 0.7, 0), at)
    disc = 0.0002
    model.add('prop_disc', lathe([(0, -disc), (radius, -disc), (radius, disc), (0, disc)], 36), at)


def add_motor(model, x, base, z, diameter, height):
    """A brushless outrunner standing on `base`: mount, bell and shaft."""
    radius = diameter / 2
    at = translate(x, base, z)
    model.add('motor', lathe([
        (0, 0), (radius * 0.72, 0), (radius * 0.78, height * 0.18), (0, height * 0.18),
    ], 24), at)
    model.add('motor', lathe([
        (0, height * 0.22), (radius * 0.96, height * 0.22), (radius, height * 0.28),
        (radius, height * 0.74), (radius * 0.86, height * 0.9), (radius * 0.4, height * 0.95),
        (0, height * 0.95),
    ], 24), at)
    model.add('metal', lathe([
        (0, height * 0.74), (radius * 1.02, height * 0.74), (radius * 1.02, height * 0.8),
        (0, height * 0.8),
    ], 24), at)
    model.add('metal', cylinder(radius * 0.18, height * 0.5, 10), translate(0, height * 1.05, 0), at)


def arm_outline(reach, width, pad_radius, pad_steps=12):
    """Outline of one frame arm along +X: a bar from the centre ending in a
    round motor pad at `reach`."""
    half = width / 2
    sweep = math.radians(150)
    points = [(0.0, -half)]
    for step in range(pad_steps + 1):
        angle = -sweep + 2 * sweep * step / pad_steps
        points.append((reach + pad_radius * math.cos(angle), pad_radius * math.sin(angle)))
    points.append((0.0, half))
    return points


def add_camera(model, x, y, z, size, tilt):
    """A board camera looking toward -Z, tilted up by `tilt` radians."""
    aim = (rotate_x(tilt), translate(x, y, z))
    lens_length = size * 0.55
    model.add('rubber', box(size, size, size * 0.8), *aim)
    model.add('motor', cylinder(size * 0.37, lens_length, 18),
              rotate_x(math.pi / 2), translate(0, 0, -size * 0.4 - lens_length / 2), *aim)
    model.add('lens', cylinder(size * 0.29, size * 0.06, 18),
              rotate_x(math.pi / 2), translate(0, 0, -size * 0.4 - lens_length - size * 0.02), *aim)


def add_antenna(model, x, y, z, stem_length, lean_back, lean_side, tip_radius, tip_length):
    """A stem rising from (x, y, z), leaning back and sideways, with a
    cylindrical element at its tip."""
    pose = (rotate_x(lean_back), rotate_z(lean_side), translate(x, y, z))
    model.add('rubber', cylinder(0.0014, stem_length, 8), translate(0, stem_length / 2, 0), *pose)
    model.add('rubber', cylinder(tip_radius, tip_length, 14),
              translate(0, stem_length + tip_length / 2, 0), *pose)


def motor_positions(wheelbase):
    """The four motors of an X frame with the given diagonal, as (x, z, spin)."""
    offset = wheelbase / 2 / math.sqrt(2)
    found = []
    for side in (-1, 1):
        for fore in (-1, 1):
            found.append((side * offset, fore * offset, side * fore))
    return found


def add_x_frame(model, wheelbase, arm_width, pad_radius, bottom, thickness):
    reach = wheelbase / 2
    outline = arm_outline(reach, arm_width, pad_radius)
    for quarter in range(4):
        model.add('carbon', slab(outline, bottom, bottom + thickness),
                  rotate_y(math.pi / 4 + quarter * math.pi / 2))


# ---------------------------------------------------------------------------
# The models
# ---------------------------------------------------------------------------

def build_quad5():
    """Generic 5-inch freestyle quadcopter: 225 mm X frame, 5.1-inch props."""
    model = Model()
    wheelbase = 0.225
    arm_bottom, arm_thickness = -0.016, 0.005
    deck = arm_bottom + arm_thickness           # top of the arms
    plate = 0.002
    top_deck = 0.014                            # underside of the top plate
    bus_width, bus_length, bus_centre = 0.028, 0.166, -0.003

    add_x_frame(model, wheelbase, 0.013, 0.0155, arm_bottom, arm_thickness)
    bus = rounded_rectangle(bus_width, bus_length, 0.006)
    model.add('carbon', slab(bus, deck, deck + plate), translate(0, 0, bus_centre))
    model.add('carbon', slab(bus, top_deck, top_deck + plate), translate(0, 0, bus_centre))

    standoff = top_deck - deck - plate
    for side in (-1, 1):
        for z in (-0.079, -0.040, 0.036, 0.072):
            model.add('metal', cylinder(0.0025, standoff, 10),
                      translate(side * 0.0105, deck + plate + standoff / 2, z))

    model.add('board', box(0.026, 0.004, 0.030), translate(0, -0.004, 0.0))
    model.add('board', box(0.026, 0.004, 0.030), translate(0, 0.004, 0.0))
    model.add('rubber', box(0.022, 0.010, 0.026), translate(0, 0.0, 0.034))

    add_camera(model, 0, 0.003, -0.074, 0.019, math.radians(25))
    for side in (-1, 1):
        model.add('accent', rounded_box(0.003, standoff, 0.030, 0.001),
                  translate(side * 0.0125, deck + plate + standoff / 2, -0.072))

    battery_base = top_deck + plate + 0.001
    model.add('battery', rounded_box(0.036, 0.034, 0.076, 0.004), translate(0, battery_base + 0.017, 0.002))
    model.add('label', box(0.028, 0.0008, 0.046), translate(0, battery_base + 0.0344, 0.002))
    model.add('accent', rounded_box(0.038, 0.0365, 0.018, 0.004), translate(0, battery_base + 0.0172, 0.002))
    model.add('label', box(0.012, 0.008, 0.008), translate(0.008, battery_base + 0.012, 0.044))

    model.add('accent', rounded_box(0.024, 0.016, 0.012, 0.003), translate(0, 0.003, 0.083))
    add_antenna(model, 0, 0.008, 0.086, 0.055, math.radians(35), 0, 0.006, 0.018)

    for x, z, spin in motor_positions(wheelbase):
        add_motor(model, x, deck, z, 0.0275, 0.019)
        add_propeller(model, 'accent', x, deck + 0.0225, z, 0.0648, 0.0065, 0.016, 0.091,
                      spin, math.radians(20) * spin)
    return model


def duct_web_outline(duct_x, duct_z, radius, half_span, steps=10):
    """Outline of the webbing that joins a front duct to the rear duct on the
    +X side: the waist left between two circles of `radius` centred at
    (duct_x, -duct_z) and (duct_x, +duct_z), cut off `half_span` either side
    of duct_x."""
    rear, front = [], []
    for step in range(steps + 1):
        offset = -half_span + 2 * half_span * step / steps
        gap = duct_z - math.sqrt(radius * radius - offset * offset)
        rear.append((duct_x + offset, gap))
        front.append((duct_x + offset, -gap))
    return rear + front[::-1]


def bar(ax, az, bx, bz, width, bottom, top):
    """A straight beam between two points of the ground plane."""
    span = math.hypot(bx - ax, bz - az)
    return place(box(span, top - bottom, width),
                 rotate_y(-math.atan2(bz - az, bx - ax)),
                 translate((ax + bx) / 2, (bottom + top) / 2, (az + bz) / 2))


def build_gimbal_camera():
    """The tilting camera of the ducted cinewhoop, drawn around its pivot: a
    block with cooling ribs on top and a trunnion on either side, carrying a
    short, wide lens barrel that looks toward -Z."""
    model = Model()
    model.add('motor', hull([
        (-0.0090, 0.024, -0.0100, 0.0100, 0.005),
        (-0.0065, 0.028, -0.0120, 0.0120, 0.006),
        (0.0060, 0.028, -0.0120, 0.0120, 0.006),
        (0.0085, 0.024, -0.0100, 0.0100, 0.005),
    ], steps=4))
    for index in range(7):
        model.add('rubber', box(0.0009, 0.0012, 0.0075), translate(-0.0066 + index * 0.0022, 0.0124, 0.0015))
    for side in (-1, 1):
        model.add('rubber', cylinder(0.0055, 0.004, 14), rotate_z(math.pi / 2), translate(side * 0.0150, 0, 0))
    facing = rotate_x(math.pi / 2)
    model.add('rubber', cylinder(0.0105, 0.005, 24), facing, translate(0, -0.001, -0.0110))
    model.add('motor', cylinder(0.0090, 0.0015, 24), facing, translate(0, -0.001, -0.01425))
    model.add('lens', cylinder(0.0060, 0.0008, 24), facing, translate(0, -0.001, -0.0154))
    return model


def build_avata2():
    """Ducted cinewhoop in the proportions of the DJI Avata 2: 212 mm wide,
    185 mm long, 64 mm tall. Four full-circle prop guards at the corners of a
    near-square outline, fused where they meet; a slim faceted body, waisted
    in the middle, runs between them. Each motor stands at the centre of its
    guard on two struts from the body. The tilting camera hangs between two
    prongs at the nose and the battery fills the tail."""
    model = Model()
    width, depth, height = 0.212, 0.185, 0.064
    top, bottom = height / 2, -height / 2
    duct_outer, duct_inner = 0.0465, 0.0386      # clears the 75.66 mm props
    duct_top, duct_bottom = 0.002, -0.027
    duct_x = width / 2 - duct_outer
    duct_z = depth / 2 - duct_outer
    deck = 0.0300                               # flat top of the body
    belly = -0.0290
    strut_bottom, strut_top = duct_bottom, duct_bottom + 0.004
    web_bottom, web_top = duct_bottom + 0.003, duct_top - 0.0015

    wall = duct_outer - duct_inner
    section = rounded_rectangle(wall, duct_top - duct_bottom, wall * 0.49, steps=4)
    profile = [((duct_outer + duct_inner) / 2 + x, (duct_top + duct_bottom) / 2 + y) for x, y in section]
    duct = lathe(profile, 64, closed_profile=True)
    web = slab(duct_web_outline(duct_x, duct_z, duct_outer - 0.001, 0.027), web_bottom, web_top)
    # Fills the corner between the body's waist and a guard, leaving a
    # four-sided opening between the body and the webbing.
    gusset = slab([(0.0190, 0.0110), (0.0325, 0.0045), (0.0340, 0.0120), (0.0190, 0.0240)], web_bottom, web_top)

    for side in (-1, 1):
        model.add('shell_dark', web, scale(side, 1, 1))
        # Fillets from the nose prongs and from the tail into the guards.
        model.add('shell_dark', bar(side * 0.0200, -0.0810, side * 0.0273, -0.0760, 0.010, web_bottom, web_top))
        model.add('shell_dark', bar(side * 0.0160, 0.0700, side * 0.0300, 0.0800, 0.007, web_bottom, web_top))
        for fore in (-1, 1):
            x, z = side * duct_x, fore * duct_z
            model.add('shell_dark', duct, translate(x, 0, z))
            model.add('shell_dark', gusset, scale(side, 1, fore))
            for root in (0.0530, 0.0200):
                model.add('shell_dark', bar(side * 0.0180, fore * root, x, z, 0.0045, strut_bottom, strut_top))
            model.add('shell_dark', cylinder(0.0120, strut_top - strut_bottom, 24),
                      translate(x, (strut_bottom + strut_top) / 2, z))
            add_motor(model, x, strut_top, z, 0.021, 0.010)
            model.add('signal', lathe([(0.0052, 0.0089), (0.0052, 0.0101), (0.0070, 0.0099), (0.0070, 0.0087)],
                                      24, closed_profile=True), translate(x, strut_top, z))
            add_propeller(model, 'prop', x, strut_top + 0.012, z, 0.03783, 0.005, 0.014, 0.070,
                          side * fore, math.radians(25) * side, tip_material='accent')

    # Body: chamfered sections, widest at the shoulders and the tail.
    model.add('shell_dark', hull([
        (-0.0660, 0.040, -0.0200, 0.0215, 0.006),
        (-0.0580, 0.046, -0.0260, 0.0255, 0.007),
        (-0.0480, 0.042, belly, deck, 0.007),
        (-0.0100, 0.040, belly, deck, 0.007),
        (0.0500, 0.042, belly, deck, 0.007),
        (0.0600, 0.046, belly, deck, 0.007),
        (0.0680, 0.044, belly + 0.004, deck - 0.002, 0.007),
        (0.0740, 0.036, belly + 0.012, deck - 0.010, 0.006),
    ], steps=1))
    for z in (-0.0300, 0.0400):
        model.add('rubber', rounded_box(0.012, belly - bottom, 0.030, 0.003), translate(0, (belly + bottom) / 2, z))

    # Top deck: the raised battery cover, a control strip with two buttons
    # behind it, a plain badge plate, and the battery latch at the tail.
    model.add('rubber', rounded_box(0.0262, 0.0008, 0.0752, 0.0036), translate(0, deck, -0.0090))
    model.add('shell_light', rounded_box(0.0250, top - deck, 0.0640, 0.0030), translate(0, (top + deck) / 2, -0.0140))
    model.add('battery', rounded_box(0.0250, 0.0010, 0.0100, 0.0030), translate(0, deck + 0.0005, 0.0235))
    for side in (-1, 1):
        model.add('rubber', cylinder(0.0022, 0.0012, 16), translate(side * 0.0070, deck + 0.0010, 0.0235))
        model.add('metal', cylinder(0.0010, 0.0016, 10), translate(side * 0.0070, deck + 0.0010, 0.0235))
    model.add('shell_light', rounded_box(0.0140, 0.0008, 0.0070, 0.0015), translate(0, deck + 0.0002, 0.0440))
    model.add('battery', rounded_box(0.0280, 0.0240, 0.0040, 0.0015), translate(0, 0.0, 0.0735))
    for side in (-1, 1):
        model.add('metal', box(0.0030, 0.0030, 0.0020), translate(side * 0.0100, 0.0125, 0.0745))

    # Camera bay: two prongs with orange tips, a sill, and the camera.
    prong = hull([
        (-0.0915, 0.0050, -0.0100, 0.0100, 0.0020),
        (-0.0880, 0.0070, -0.0180, 0.0160, 0.0025),
        (-0.0660, 0.0090, -0.0220, 0.0210, 0.0030),
        (-0.0560, 0.0090, -0.0240, 0.0230, 0.0030),
    ], steps=1)
    for side in (-1, 1):
        model.add('shell_dark', prong, translate(side * 0.0194, 0, 0))
        model.add('signal', rounded_box(0.0036, 0.0050, 0.0050, 0.0012), translate(side * 0.0194, 0.0145, -0.0875))
    model.add('shell_dark', rounded_box(0.0340, 0.0040, 0.0120, 0.0020), translate(0, -0.0200, -0.0740))
    model.add_child('camera', build_gimbal_camera(), (0.0, 0.0020, -0.0780), math.radians(10))
    return model


def build_ten_inch():
    """10-inch long-range quadcopter in the style of the iFlight Helion 10:
    418 mm wheelbase, 10x5 three-blade props, a large battery on top."""
    model = Model()
    wheelbase = 0.418
    arm_bottom, arm_thickness = -0.022, 0.007
    deck = arm_bottom + arm_thickness
    plate = 0.003
    top_deck = 0.020
    body_width, body_length, body_centre = 0.040, 0.300, -0.010

    add_x_frame(model, wheelbase, 0.020, 0.0215, arm_bottom, arm_thickness)
    body = rounded_rectangle(body_width, body_length, 0.008)
    model.add('carbon', slab(body, deck, deck + plate), translate(0, 0, body_centre))
    model.add('carbon', slab(body, top_deck, top_deck + plate), translate(0, 0, body_centre))

    gap = top_deck - deck - plate
    middle = deck + plate + gap / 2
    for side in (-1, 1):
        for z in (-0.152, -0.118, 0.100, 0.132):
            model.add('metal', cylinder(0.003, gap, 10), translate(side * 0.016, middle, z))
        model.add('accent', rounded_box(0.0025, gap, 0.205, 0.001), translate(side * 0.0185, middle, -0.008))
        model.add('accent', rounded_box(0.003, gap, 0.034, 0.001), translate(side * 0.0150, middle, -0.142))

    add_camera(model, 0, middle, -0.146, 0.022, math.radians(20))

    battery_base = top_deck + plate + 0.001
    battery_height = 0.048
    model.add('battery', rounded_box(0.066, battery_height, 0.165, 0.006),
              translate(0, battery_base + battery_height / 2, 0.004))
    model.add('label', box(0.050, 0.0008, 0.070), translate(0, battery_base + battery_height + 0.0004, 0.004))
    for z in (-0.045, 0.053):
        model.add('accent', rounded_box(0.068, battery_height + 0.002, 0.022, 0.006),
                  translate(0, battery_base + battery_height / 2, z))
    model.add('label', box(0.014, 0.009, 0.010), translate(0.014, battery_base + 0.014, 0.0915))

    mast_base = top_deck + plate
    model.add('rubber', cylinder(0.003, 0.050, 8), translate(0, mast_base + 0.025, 0.122))
    model.add('pale', cylinder(0.015, 0.008, 20), translate(0, mast_base + 0.054, 0.122))
    model.add('accent', rounded_box(0.034, 0.018, 0.012, 0.003), translate(0, middle, 0.144))
    for side in (-1, 1):
        add_antenna(model, side * 0.010, middle + 0.006, 0.148, 0.085,
                    math.radians(30), -side * math.radians(28), 0.0035, 0.030)

    for x, z, spin in motor_positions(wheelbase):
        model.add('rubber', cylinder(0.009, 0.012, 12), translate(x, arm_bottom - 0.006, z))
        add_motor(model, x, deck, z, 0.037, 0.030)
        add_propeller(model, 'prop', x, deck + 0.035, z, 0.127, 0.009, 0.025, 0.127,
                      spin, math.radians(35) * spin)
    return model


def build_parcel():
    """Cardboard delivery box, 0.24 m on a side, taped shut, with a label."""
    model = Model()
    size = 0.24
    half = size / 2
    proud = 0.0012      # how far tape and label stand off the cardboard
    tape = 0.048
    drop = 0.070        # how far the tape runs down the sides

    model.add('cardboard', box(size, size, size))
    for y in (half, -half):
        model.add('tape', box(tape, proud * 2, size + proud * 2), translate(0, y, 0))
        model.add('rubber', box(size * 0.98, proud, 0.002), translate(0, y, 0), rotate_y(math.pi / 2))
        for z in (half, -half):
            inward = 1 if y < 0 else -1
            model.add('tape', box(tape, drop, proud * 2), translate(0, y + inward * drop / 2, z))
    model.add('pale', box(0.080, proud * 2, 0.060), translate(0.072, half, 0.060))
    model.add('pale', box(proud * 2, 0.070, 0.100), translate(half, 0.010, -0.030))
    model.add('rubber', box(proud * 3, 0.012, 0.070), translate(half, -0.005, -0.030))
    return model


# name -> builder, expected outer size in metres (x, y, z; None = not checked).
MODELS = [
    ('quad5', build_quad5, None),
    ('avata2', build_avata2, (0.212, 0.064, 0.186)),
    ('ten_inch', build_ten_inch, None),
    ('parcel', build_parcel, (0.2418, 0.2424, 0.2424)),
]
SIZE_TOLERANCE = 0.0015


# ---------------------------------------------------------------------------
# Shading: vertex normals from the triangles
# ---------------------------------------------------------------------------

def weld_key(point):
    return (round(point[0] / WELD), round(point[1] / WELD), round(point[2] / WELD))


def shade(triangles):
    """Turns triangles into indexed vertices with normals. A corner's normal
    averages the faces around that point that lie within the crease angle of
    its own face, so curved surfaces come out smooth and edges stay sharp."""
    faces = []
    around = defaultdict(list)
    for triangle in triangles:
        normal = cross(sub(triangle[1], triangle[0]), sub(triangle[2], triangle[0]))
        doubled_area = length(normal)
        if doubled_area < 1e-12:
            continue
        unit = tuple(component / doubled_area for component in normal)
        for point in triangle:
            around[weld_key(point)].append(len(faces))
        faces.append((triangle, unit, doubled_area))

    limit = math.cos(math.radians(CREASE_DEGREES))
    positions, normals, indices = [], [], []
    lookup = {}
    for triangle, unit, _ in faces:
        for point in triangle:
            total = [0.0, 0.0, 0.0]
            for other in around[weld_key(point)]:
                _, other_unit, other_area = faces[other]
                if dot(unit, other_unit) >= limit:
                    for axis in range(3):
                        total[axis] += other_unit[axis] * other_area
            size = length(total)
            normal = tuple(component / size for component in total)
            position = struct.unpack('<3f', struct.pack('<3f', *point))
            normal = struct.unpack('<3f', struct.pack('<3f', *normal))
            key = (position, tuple(round(component, 4) for component in normal))
            index = lookup.get(key)
            if index is None:
                index = len(positions)
                lookup[key] = index
                positions.append(position)
                normals.append(normal)
            indices.append(index)
    return positions, normals, indices


# ---------------------------------------------------------------------------
# glTF binary output
# ---------------------------------------------------------------------------

def padded(data, filler):
    return data + filler * (-len(data) % 4)


def encode(name, model):
    """Returns the bytes of a .glb holding the model, and its triangle count."""
    binary = bytearray()
    views, accessors = [], []
    triangle_count = 0

    def add_view(data, target):
        offset = len(binary)
        binary.extend(padded(data, b'\x00'))
        views.append({'buffer': 0, 'byteOffset': offset, 'byteLength': len(data), 'target': target})
        return len(views) - 1

    def add_vectors(vectors, bounds):
        data = b''.join(struct.pack('<3f', *vector) for vector in vectors)
        accessor = {
            'bufferView': add_view(data, ARRAY_BUFFER),
            'componentType': FLOAT,
            'count': len(vectors),
            'type': 'VEC3',
        }
        if bounds:
            accessor['min'] = [min(vector[axis] for vector in vectors) for axis in range(3)]
            accessor['max'] = [max(vector[axis] for vector in vectors) for axis in range(3)]
        accessors.append(accessor)
        return len(accessors) - 1

    nodes = [{'name': name, 'mesh': 0}]
    pieces = [(name, model.parts)]
    for child_name, child, pivot, tilt in model.children:
        nodes.append({
            'name': child_name,
            'mesh': len(pieces),
            'translation': list(pivot),
            'rotation': [math.sin(tilt / 2), 0.0, 0.0, math.cos(tilt / 2)],
        })
        pieces.append((child_name, child.parts))
    if len(nodes) > 1:
        nodes[0]['children'] = list(range(1, len(nodes)))

    used = set()
    for _, parts in pieces:
        used.update(parts)
    unknown = used - {entry[0] for entry in MATERIALS}
    if unknown:
        raise ValueError('%s: unknown materials %s' % (name, sorted(unknown)))

    materials, material_index = [], {}
    for material, color, metallic, roughness in MATERIALS:
        if material not in used:
            continue
        entry = {
            'name': material,
            'pbrMetallicRoughness': {
                'baseColorFactor': list(color),
                'metallicFactor': metallic,
                'roughnessFactor': roughness,
            },
        }
        if color[3] < 1:
            entry['alphaMode'] = 'BLEND'
            entry['doubleSided'] = True
        material_index[material] = len(materials)
        materials.append(entry)

    meshes = []
    for piece_name, parts in pieces:
        primitives = []
        for material, _, _, _ in MATERIALS:
            if material not in parts:
                continue
            positions, normals, indices = shade(parts[material])
            wide = len(positions) > 0xFFFF
            index_data = struct.pack('<%d%s' % (len(indices), 'I' if wide else 'H'), *indices)
            position_accessor = add_vectors(positions, True)
            normal_accessor = add_vectors(normals, False)
            accessors.append({
                'bufferView': add_view(index_data, ELEMENT_ARRAY_BUFFER),
                'componentType': UNSIGNED_INT if wide else UNSIGNED_SHORT,
                'count': len(indices),
                'type': 'SCALAR',
            })
            primitives.append({
                'attributes': {'POSITION': position_accessor, 'NORMAL': normal_accessor},
                'indices': len(accessors) - 1,
                'material': material_index[material],
                'mode': TRIANGLES,
            })
            triangle_count += len(indices) // 3
        meshes.append({'name': piece_name, 'primitives': primitives})

    document = {
        'asset': {'version': '2.0', 'generator': 'fpv-sim scripts/build-models.py'},
        'scene': 0,
        'scenes': [{'nodes': [0]}],
        'nodes': nodes,
        'meshes': meshes,
        'materials': materials,
        'accessors': accessors,
        'bufferViews': views,
        'buffers': [{'byteLength': len(binary)}],
    }
    text = padded(json.dumps(document, separators=(',', ':'), sort_keys=True).encode('utf-8'), b' ')
    total = 12 + 8 + len(text) + 8 + len(binary)
    output = struct.pack('<3I', GLB_MAGIC, 2, total)
    output += struct.pack('<2I', len(text), CHUNK_JSON) + text
    output += struct.pack('<2I', len(binary), CHUNK_BIN) + bytes(binary)
    return output, triangle_count


# ---------------------------------------------------------------------------
# Self-check: parse a written file back and test everything a loader relies on
# ---------------------------------------------------------------------------

def require(condition, path, message):
    if not condition:
        raise ValueError('%s: %s' % (path, message))


def read_accessor(path, document, binary, index, component, kind):
    accessor = document['accessors'][index]
    view = document['bufferViews'][accessor['bufferView']]
    require(accessor['componentType'] == component and accessor['type'] == kind, path,
            'accessor %d has the wrong type' % index)
    letter, width = {FLOAT: ('f', 4), UNSIGNED_SHORT: ('H', 2), UNSIGNED_INT: ('I', 4)}[component]
    per_item = 3 if kind == 'VEC3' else 1
    size = accessor['count'] * per_item * width
    start = view.get('byteOffset', 0)
    require(start % 4 == 0, path, 'buffer view of accessor %d is not aligned' % index)
    require(size == view['byteLength'], path, 'accessor %d does not fill its buffer view' % index)
    require(start + size <= len(binary), path, 'accessor %d runs past the buffer' % index)
    values = struct.unpack_from('<%d%s' % (accessor['count'] * per_item, letter), binary, start)
    if per_item == 1:
        return accessor, list(values)
    return accessor, [values[i:i + 3] for i in range(0, len(values), 3)]


def node_to_model(node, point):
    """Moves a point of a node's mesh into the model's frame: the node's
    rotation (a unit quaternion), then its translation."""
    x, y, z, w = node.get('rotation', (0.0, 0.0, 0.0, 1.0))
    require(abs(x * x + y * y + z * z + w * w - 1) < 1e-6, node['name'], 'rotation is not a unit quaternion')
    axis = (x, y, z)
    turned = cross(axis, point)
    twice = cross(axis, turned)
    offset = node.get('translation', (0.0, 0.0, 0.0))
    return tuple(point[i] + 2 * (w * turned[i] + twice[i]) + offset[i] for i in range(3))


def verify(path, expected_size):
    """Checks a .glb on disk. Returns (triangles, size, material names)."""
    with open(path, 'rb') as handle:
        data = handle.read()
    require(len(data) >= 28, path, 'file is too short')
    magic, version, total = struct.unpack_from('<3I', data, 0)
    require(magic == GLB_MAGIC, path, 'bad magic number')
    require(version == 2, path, 'not glTF version 2')
    require(total == len(data), path, 'header length %d, file length %d' % (total, len(data)))

    json_length, json_type = struct.unpack_from('<2I', data, 12)
    require(json_type == CHUNK_JSON and json_length % 4 == 0, path, 'bad JSON chunk')
    document = json.loads(data[20:20 + json_length].decode('utf-8'))
    bin_start = 20 + json_length
    bin_length, bin_type = struct.unpack_from('<2I', data, bin_start)
    require(bin_type == CHUNK_BIN and bin_length % 4 == 0, path, 'bad binary chunk')
    require(bin_start + 8 + bin_length == len(data), path, 'chunks do not add up to the file length')
    binary = data[bin_start + 8:]
    require(document['buffers'][0]['byteLength'] == bin_length, path, 'buffer length mismatch')
    require(document['asset']['version'] == '2.0', path, 'asset version')

    low, high = [math.inf] * 3, [-math.inf] * 3
    triangles = 0
    names = []
    root = document['nodes'][document['scenes'][0]['nodes'][0]]
    require('translation' not in root and 'rotation' not in root, path, 'root node is moved')
    for node in [root] + [document['nodes'][index] for index in root.get('children', [])]:
        require('children' not in node or node is root, path, 'nodes are nested more than one deep')
        for primitive in document['meshes'][node['mesh']]['primitives']:
            material = document['materials'][primitive['material']]
            if material['name'] not in names:
                names.append(material['name'])
            accessor, positions = read_accessor(path, document, binary, primitive['attributes']['POSITION'], FLOAT, 'VEC3')
            _, normals = read_accessor(path, document, binary, primitive['attributes']['NORMAL'], FLOAT, 'VEC3')
            index_type = document['accessors'][primitive['indices']]['componentType']
            _, indices = read_accessor(path, document, binary, primitive['indices'], index_type, 'SCALAR')
            where = "node '%s', material '%s'" % (node['name'], material['name'])

            require(len(positions) == len(normals) and positions, path, where + ': vertex counts differ')
            for axis in range(3):
                lowest = min(position[axis] for position in positions)
                highest = max(position[axis] for position in positions)
                require(accessor['min'][axis] == lowest and accessor['max'][axis] == highest, path,
                        where + ': stored bounds do not match the vertices')
            for values in positions + normals:
                require(all(math.isfinite(value) for value in values), path, where + ': non-finite number')
            for normal in normals:
                require(abs(length(normal) - 1) < 1e-3, path, where + ': normal is not unit length')
            require(len(indices) % 3 == 0 and indices, path, where + ': index count is not a multiple of 3')
            require(max(indices) < len(positions), path, where + ': index out of range')
            for start in range(0, len(indices), 3):
                a, b, c = (positions[index] for index in indices[start:start + 3])
                face = cross(sub(b, a), sub(c, a))
                require(length(face) > 0, path, where + ': degenerate triangle')
                corner_normals = [normals[index] for index in indices[start:start + 3]]
                require(all(dot(face, normal) > 0 for normal in corner_normals), path,
                        where + ': normal points against its face')
            triangles += len(indices) // 3

            for position in positions:
                placed = node_to_model(node, position)
                for axis in range(3):
                    low[axis], high[axis] = min(low[axis], placed[axis]), max(high[axis], placed[axis])

    size = tuple(high[axis] - low[axis] for axis in range(3))
    if expected_size:
        for axis in range(3):
            require(abs(size[axis] - expected_size[axis]) <= SIZE_TOLERANCE, path,
                    'size %s, expected %s' % (size, expected_size))
    return triangles, size, names


def main():
    os.makedirs(OUTPUT_DIRECTORY, exist_ok=True)
    for name, build, expected_size in MODELS:
        path = os.path.normpath(os.path.join(OUTPUT_DIRECTORY, name + '.glb'))
        data, written = encode(name, build())
        with open(path, 'wb') as handle:
            handle.write(data)
        triangles, size, names = verify(path, expected_size)
        require(triangles == written, path, 'triangle count changed on reading back')
        print('%-9s %6d triangles  %6d bytes  %.3f x %.3f x %.3f m  %s' % (
            name, triangles, len(data), size[0], size[1], size[2], ' '.join(names)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
