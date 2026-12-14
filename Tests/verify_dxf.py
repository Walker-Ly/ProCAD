"""Read and audit the ProCAD drawing fixtures with an independent DXF engine."""
from pathlib import Path
from collections import Counter
from math import dist, fsum

import ezdxf


ROOT = Path(__file__).resolve().parents[1]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read(filename, expected):
    drawing = ezdxf.readfile(ROOT / filename)
    require(drawing.units == 4, f"{filename} must use millimeters")
    audit = drawing.audit()
    require(not audit.errors and not audit.fixes, f"{filename} needed repairs")
    space = drawing.modelspace()
    require(len(space) == expected, f"{filename} entity count")
    require(all(entity.dxf.layer in drawing.layers for entity in space), f"{filename} missing layer")
    print(filename, len(space), "entities. Zero audit errors or repairs.")
    return list(space)


def main():
    plan = read(".build/plan-outline.dxf", 120)
    require({e.dxf.layer for e in plan} == {"A-CUT", "A-WALL", "S-FRAM"}, "Cut and elevation layers")
    contours = read("Examples/Hillside Contours.dxf", 57)
    require(Counter(e.dxf.layer for e in contours) == {"C-TOPO-BNDY": 1, "C-TOPO": 56}, "Grade layers")
    geometry = read(".build/Primitive geometry.dxf", 14)
    extra = [e for e in geometry if e.dxf.layer == "G-ANNO"]
    require(len(extra) == 3, "Incorrect manual primitive count")
    require(extra[2].dxftype() == "CIRCLE" and extra[2].dxf.radius == 500, "Analytic circle")
    require(tuple(extra[2].dxf.center) == (100, -200, 0), "Circle origin")
    require(extra[0].get_points("xy") == [(0, 0), (123, 456)], "Drafted line")
    require(extra[1].closed and len(extra[1]) == 4, "Rectangle")
    items = read("Examples/Studio Takeoff.dxf", 11)
    require(all(i.dxf.layer.startswith("G-QTO-") for i in items), "Reference leaked into estimate")
    area, run = items[:2]
    require(area.closed and not run.closed, "Boundary flags")
    p = area.get_points("xy")
    measured = abs(sum(a*d-b*c for (a,b),(c,d) in zip(p, p[1:] + p[:1]))) / 2
    require(measured == 19_125_000, "Area")
    r = run.get_points("xy")
    require(fsum(map(dist, r, r[1:])) == 7800, "Length")
    counts = Counter(i.dxf.layer for i in items if i.dxftype() == "POINT")
    require(counts == {"G-QTO-3-COUNT": 4, "G-QTO-4-COUNT": 2, "G-QTO-5-COUNT": 3}, "Symbol locations")


if __name__ == "__main__":
    main()
