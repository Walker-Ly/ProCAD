"""Optional independent STEP verification, using a temporary OpenCascade reader only."""
import json
from pathlib import Path
from OCP.STEPControl import STEPControl_Reader
from OCP.IFSelect import IFSelect_RetDone
from OCP.BRepCheck import BRepCheck_Analyzer
from OCP.BRepGProp import BRepGProp
from OCP.GProp import GProp_GProps

base = Path(".build")
for name, (volume, area) in json.loads((base / "step-reference.json").read_text()).items():
    reader = STEPControl_Reader()
    assert reader.ReadFile(str(base / (name + ".step"))) == IFSelect_RetDone, name
    assert reader.TransferRoots() == 1, name
    shape = reader.OneShape()
    assert not shape.IsNull() and BRepCheck_Analyzer(shape).IsValid(), name
    props = GProp_GProps()
    BRepGProp.VolumeProperties_s(shape, props)
    print(name, shape.ShapeType(), "volume", props.Mass(), "expected", volume)
    assert abs(props.Mass()-volume) <= 1e-9*volume
    BRepGProp.SurfaceProperties_s(shape, props)
    assert abs(props.Mass()-area) <= 1e-9*area
