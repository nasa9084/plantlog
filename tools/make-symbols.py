#!/usr/bin/env python3
"""Write the app's own symbols, for events that SF Symbols has no picture for.

Usage: python3 tools/make-symbols.py  (needs shapely: pip install shapely)
Writes App/Assets.xcassets/<name>.symbolset. Each icon is drawn in a box of 100 x 100, y down.
"""
import json
import os

from shapely import affinity
from shapely.geometry import LineString, Point, Polygon, box
from shapely.geometry.polygon import orient
from shapely.ops import unary_union

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../App/Assets.xcassets")
STROKE = 7.0


def curve(*points, steps=24):
    """Points along a quadratic (3 points) or cubic (4 points) Bezier curve."""
    result = []
    for i in range(steps + 1):
        t = i / steps
        if len(points) == 3:
            weights = [(1 - t) ** 2, 2 * t * (1 - t), t * t]
        else:
            weights = [(1 - t) ** 3, 3 * t * (1 - t) ** 2, 3 * t * t * (1 - t), t ** 3]
        result.append(tuple(sum(w * p[axis] for w, p in zip(weights, points)) for axis in (0, 1)))
    return result


def line(points, width=STROKE):
    return LineString(points).buffer(width / 2, quad_segs=12)


def dot(x, y, radius):
    return Point(x, y).buffer(radius, quad_segs=12)


def outline(shape):
    return shape.difference(shape.buffer(-STROKE))


def pesticide():
    """A trigger spray bottle."""
    bottle = Polygon(
        [(40, 46), (58, 46)]
        + curve((58, 46), (60, 56), (74, 58), (74, 70))
        + curve((74, 90), (74, 96), (68, 96))
        + curve((30, 96), (24, 96), (24, 90))
        + curve((24, 70), (24, 58), (38, 56), (40, 46))
    )
    head = Polygon([(30, 16), (62, 16)] + curve((62, 16), (72, 18), (74, 32)) + [(30, 32)]).buffer(2.5)
    neck = box(40, 32, 58, 50)
    trigger = line(curve((36, 33), (36, 42), (27, 47)), 6)
    spray = [dot(16, 24, 3.6), dot(4, 14, 3.6), dot(4, 24, 3.6), dot(4, 34, 3.6)]
    return unary_union([outline(bottle), head, neck, trigger, *spray])


def fertilize():
    """A bag of fertilizer with a seedling on it."""
    bag = Polygon(
        curve((22, 20), (16, 50), (18, 94))
        + curve((18, 94), (50, 98), (82, 94))
        + curve((82, 94), (84, 50), (78, 20))
    ).buffer(1)
    top = box(22, 8, 78, 15).buffer(4, quad_segs=12)
    size = 23
    leaf = Polygon(
        curve((0, 0), (size * 0.15, -size * 0.62), (size * 0.75, -size * 0.5), (size, 0))
        + curve((size, 0), (size * 0.75, size * 0.28), (size * 0.25, size * 0.28), (0, 0))
    ).buffer(0)
    leaf = affinity.translate(affinity.rotate(leaf, -32, origin=(0, 0)), 51, 64)
    other = affinity.scale(leaf, -1, 1, origin=(50, 0))
    return unary_union([outline(bag), top, leaf, other, line([(50, 80), (50, 60)], 5.5)])


SYMBOLS = {"event.pesticide": pesticide, "event.fertilize": fertilize}

# SF Symbols template v3.0: the small size has its cap line at 76 and its baseline at 146
CAPLINE, BASELINE = 76, 146
HEIGHT = 92.0  # of the 100 units of an icon; SF Symbols reach a little beyond the capital letters
SIDE = 4.0     # space between the ink and the margins
MARGIN_LEFT = {"Ultralight": 221, "Regular": 421, "Black": 621}


def path(shape):
    data = ""
    for polygon in getattr(shape, "geoms", [shape]):
        polygon = orient(polygon)
        for ring in [polygon.exterior, *polygon.interiors]:
            data += "M" + "L".join(f"{x:.2f},{y:.2f}" for x, y in ring.coords[:-1]) + "Z"
    return data


def template(shape):
    scale = HEIGHT / 100
    # Simplified once, before it is placed: a symbol whose weights differ in their number of points is not shown at all
    shape = affinity.scale(shape, scale, scale, origin=(0, 0)).simplify(0.04)
    x0, y0, x1, y1 = shape.bounds
    middle = (CAPLINE + BASELINE) / 2
    guides, symbols = [], []
    for weight, left in MARGIN_LEFT.items():
        right = left + (x1 - x0) + SIDE * 2
        guides.append(f'  <path id="left-margin-{weight}-S" d="M{left},56 l0,110"/>')
        guides.append(f'  <path id="right-margin-{weight}-S" d="M{right:.2f},56 l0,110"/>')
        # The same outlines in every weight: the app shows these in one weight only
        placed = affinity.translate(shape, left + SIDE - x0, middle - (y0 + y1) / 2)
        symbols.append(f'  <g id="{weight}-S">\n   <path d="{path(placed)}"/>\n  </g>')
    lines = "\n".join(
        f'  <path id="{name}-{size}" d="M18,{y + offset} l800,0"/>'
        for size, offset in (("S", 0), ("M", 200), ("L", 400))
        for name, y in (("Capline", CAPLINE), ("Baseline", BASELINE))
    )
    return "\n".join([
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<svg width="800" height="600" version="1.1" xmlns="http://www.w3.org/2000/svg">',
        ' <g id="Notes">',
        '  <text id="template-version" x="785" y="575" text-anchor="end">Template v.3.0</text>',
        " </g>",
        ' <g id="Guides" stroke="rgb(39,170,225)" stroke-width="0.5px">',
        lines,
        '  <path id="H-reference" d="M85,145.755 L87.685,145.755 L113.369,79.287 L114.052002,79.287 L114.052002,76'
        " L112.148,76 L85,145.755 Z M95.693,121.536 L130.996,121.536 L130.263,119.313 L96.474,119.313 L95.693,121.536 Z"
        ' M139.14999,145.755 L141.787,145.755 L114.638,76 L113.466,76 L113.466,79.287 L139.14999,145.755 Z" stroke="none"/>',
        *guides,
        " </g>",
        ' <g id="Symbols">',
        *symbols,
        " </g>",
        "</svg>",
        "",
    ])


def main():
    for name, draw in SYMBOLS.items():
        folder = os.path.join(OUT, name + ".symbolset")
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, name + ".svg"), "w") as file:
            file.write(template(draw()))
        with open(os.path.join(folder, "Contents.json"), "w") as file:
            json.dump({
                "info": {"author": "xcode", "version": 1},
                "symbols": [{"filename": name + ".svg", "idiom": "universal"}],
            }, file, indent=2)
            file.write("\n")


if __name__ == "__main__":
    main()
