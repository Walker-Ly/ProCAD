"""Read the delivered samples with Python and pypdf. No files are modified."""
import csv
import hashlib
import json
import math
import unicodedata
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

from pypdf import PdfReader


ROOT = Path(__file__).resolve().parents[1]
SAMPLES = ROOT / "Examples"
PDF = ROOT / "output" / "pdf"


def require(condition, description):
    if not condition:
        raise ValueError(description)


def document(stem, bodies, cameras, looks):
    header, payload = (SAMPLES / f"{stem}.procad").read_bytes().split(b"\n", 1)
    digest = hashlib.sha256(payload).hexdigest()
    require(header == f"ProCAD 1 {digest}".encode(), f"{stem} checksum")
    doc = json.loads(payload)
    require(len(doc["features"]) == bodies, f"{stem} bodies")
    require(len(doc.get("stations", [])) == cameras, f"{stem} cameras")
    require(len(doc.get("looks", [])) == looks, f"{stem} finish options")
    return doc


def read_sheet(stem, page_ids, size=(1224, 792)):
    pdf = PdfReader(PDF / f"{stem}.pdf", strict=True)
    require(len(pdf.pages) == len(page_ids), f"{stem} pages")
    result = []
    for index, page in enumerate(pdf.pages):
        text = unicodedata.normalize("NFKC", page.extract_text())
        require(text.startswith(page_ids[index]), f"{stem} sheet {index + 1} ID")
        require((page.mediabox.width, page.mediabox.height) == size, f"{stem} paper")
        result.append(text)
    return "\n".join(result)


def takeoff():
    doc = document("Studio Takeoff", 0, 0, 0)
    marks = doc["drawings"]["pages"][0]["tally"]
    q = read_sheet("Studio Takeoff", ["Q-101"])
    for needle in ("1:40", "19.125 m2", "7.8 m", "4 ea", "3 ea", "2 ea"):
        require(needle in q, f"Q-101 {needle}")
    require("USD" not in q and "$" not in q, "Q-101 pricing leaked")
    with (SAMPLES / "Studio Takeoff.csv").open(newline="", encoding="utf-8") as source:
        rows = list(csv.DictReader(source))
    require(len(marks) == 5 and len(rows) == len(marks) + 3, "Q-101 report length")
    total = Decimal(0)
    missing = 0
    for index, mark in enumerate(marks):
        row = rows[index]
        require(row["Item"] == mark["name"] and mark["name"] in q, f"Q-101 row {index+1}")
        require(row["Ref"] == str(index+1) and row["Sheet"] == "Q-101", "CSV cross reference")
        shape = mark["path"]
        points = shape["points"]
        require("quantity" not in shape and "length" not in shape, "Stored derived quantities")
        if shape["kind"] == 1:
            pairs = list(zip(points, points[1:] + points[:1]))
            # Independent shoelace check of the sample's square millimeters.
            qty = Decimal(abs(sum(a*d - b*c for (a, b), (c, d) in pairs))) / 2_000_000
            length = math.fsum(math.dist(a, b) for a, b in pairs) / 1000
            require(length == float(row["Perimeter (m)"]), "Q-101 perimeter")
        elif shape["kind"] == 0:
            qty = Decimal(str(math.fsum(map(math.dist, points, points[1:])))) / 1000
        else:
            qty = Decimal(len({tuple(p) for p in points}))
        require(Decimal(row["Net"]) == qty and mark["quotedIn"] == "Metric", "Net quantity")
        order = qty * (100 + Decimal(str(mark["allowance"]))) / 100
        require(Decimal(row["With allowance"]) == order, "Order quantity")
        if "rate" in mark:
            cost = (order * Decimal(str(mark["rate"]))).quantize(Decimal("0.01"), ROUND_HALF_UP)
            require(Decimal(row["Extended USD"]) == cost, f"{row['Item']} amount")
            total += cost
        else:
            require(row["Extended USD"] == row["Unit price USD"] == "", "Unpriced line")
            missing += 1
    require(Decimal(rows[-3]["Extended USD"]) == total == Decimal("1339.45"), "Priced subtotal")
    require(int(rows[-2]["Ref"]) == missing == 1, "Unpriced line count")


def main():
    garden = document("Garden Studio", 47, 0, 0)
    require(garden["drawings"]["liveBlueprint"] and len([f for f in garden["features"] if "mount" in f]) == 3,
            "Live plan and opening links")
    paper = read_sheet("Garden Studio", ["A-101"])
    for label in ("Garden Studio", "7200 mm", "4800 mm", "1:50", "D01", "W01", "W02", "1 door  /  2 windows"):
        require(label in paper, f"Garden Studio {label}")
    document("Juniper House", 280, 3, 3)
    document("Studio Walkthrough", 9, 3, 3)
    document("Hillside Terrace", 1, 0, 0)
    ids = "L-101 A-101 I-101 I-102 A-102 A-201 A-202 A-203 A-204 A-301 A-302".split()
    for style in ("Drawings", "Blueprints", "Finishes"):
        read_sheet("Juniper " + style, ids)
    read_sheet("Hillside Grading", ["L-102"])
    design = read_sheet("Juniper Design", ["ProCAD"] * 4, (792, 612))
    require(all(s not in design for s in ("USD", "$", "Unit price", "Allowance")), "Design-only report")
    prices = read_sheet("Juniper Selections", ["ProCAD"] * 4, (792, 612))
    with (SAMPLES / "Juniper Options.csv").open(newline="", encoding="utf-8") as source:
        rows = list(csv.reader(source))
    headers = next(i for i, row in enumerate(rows) if row and row[0] == "Scope")
    totals = [sum(Decimal(r[i]) for r in rows[headers+1:-1]) for i in (8, 9, 10)]
    require(totals == list(map(Decimal, rows[-1][8:11])), "Juniper subtotals")
    require(totals[1] - totals[0] == totals[2], "Juniper change")
    for total in totals:
        require(f"${total:,.2f}" in prices, "Juniper priced review")
    takeoff()
    print("Verified 5 model checksums, 44 pages in 8 PDFs, live plan links, 2 estimates and price omissions.")


if __name__ == "__main__":
    main()
