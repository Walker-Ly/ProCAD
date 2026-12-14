"""Independent IFC4 validation. Requires IfcOpenShell 0.8.4 and NumPy for tests only."""

from pathlib import Path
import json
import sys
import ifcopenshell
import ifcopenshell.geom
import ifcopenshell.validate
import numpy as np

directory = Path(__file__).resolve().parents[1] / ".build"
settings = ifcopenshell.geom.settings()
settings.set("use-world-coords", True)
settings.set("convert-back-units", True)
settings.set("mesher-linear-deflection", 0.00001)
settings.set("mesher-angular-deflection", 0.045)
failures = []
total = 0
for name in ["Levels", "Studio", "Hillside", "Bearing", "Kitchen", "Juniper"]:
    path = directory / f"{name}.ifc"
    ref = json.loads((directory / f"{name}-quantities.json").read_text())
    desired = {item["tag"]: item for item in ref}
    file = ifcopenshell.open(str(path))
    assert file.schema == "IFC4"
    log = ifcopenshell.validate.json_logger()
    ifcopenshell.validate.validate(str(path), log, express_rules="--quick" not in sys.argv)
    if log.statements:
        failures.append(f"{name} schema {len(log.statements)} failures")
        for item in log.statements[:3]:
            print(item.get("attribute"), str(item.get("message"))[:430])
    if name=="Levels":
        assert file.by_type("IfcProject")[0].Name=="Møller's study • 北"
    solids = [e for e in file.by_type("IfcElement") if not e.is_a("IfcOpeningElement")]
    assert {e.Tag for e in solids} == set(desired) and len(solids) == len(ref)
    assert len(file.by_type("IfcOpeningElement"))==len(file.by_type("IfcRelVoidsElement"))
    worst=0.0
    for element in solids:
        expected = desired[element.Tag]
        assert element.Name == expected["name"]
        materials = [x.RelatingMaterial.Name for x in element.HasAssociations if x.is_a("IfcRelAssociatesMaterial")]
        assert materials == [expected["material"]]
        assert len(element.ContainedInStructure)==1
        net = float(expected["volume"])
        qto=element.IsDefinedBy[0].RelatingPropertyDefinition
        assert abs(qto.Quantities[0].VolumeValue * 1e9 / net - 1) < 1e-10
        try:
            shape=ifcopenshell.geom.create_shape(settings,element)
            v=np.array(shape.geometry.verts).reshape(-1,3)
            t=np.array(shape.geometry.faces).reshape(-1,3)
            center=(v.min(axis=0)+v.max(axis=0))*0.5
            a,b,c=np.transpose((v-center)[t],(1,0,2))
            volume=np.sum(np.einsum("ij,ij->i",a,np.cross(b,c)))/6
            bounds=np.array([float(expected[key]) for key in ("x","y","z","maxX","maxY","maxZ")])
            distance=np.max(np.abs(np.r_[v.min(axis=0),v.max(axis=0)]-bounds))
            diff=abs(volume/net-1)
            worst=max(worst,diff)
            # Bounds and volume reconstructed from the independent reader's
            # triangulation, distinct from the product quantity properties.
            curved=element.Representation.Representations[0].Items[0].is_a() in ("IfcRevolvedAreaSolid","IfcBooleanResult")
            if not curved:
                s=element.Representation.Representations[0].Items[0]
                curved=s.is_a("IfcExtrudedAreaSolid") and s.SweptArea.is_a() in ("IfcRoundedRectangleProfileDef","IfcCircleProfileDef","IfcCircleHollowProfileDef")
            if not np.isfinite(volume) or diff>(0.0003 if curved else 1e-7) or distance>(0.035 if curved else 1e-5):
                failures.append(f"{name} {element.Name}: relative volume error {diff:.8g}, bounding error {distance:.6g} mm")
            total+=1
        except Exception as e:
            failures.append(f"{name} {element.Name}: {str(e)[:110]}")
    print(f"{name}: {len(solids)} products, {len(file.by_type('IfcOpeningElement'))} voids, max relative volume error {worst:.6g}",flush=True)
if failures:
    print(*failures[:24],sep="\n")
    raise SystemExit(f"{len(failures)} independent IFC errors.")
print(f"IfcOpenShell {ifcopenshell.version} verified {total} reconstructed products.")

