# Keystone IFC4 exchange

Use **File → Export CAD** from a modeling workspace. Choose **IFC4 · Building model** and select all visible bodies or the current selection. Review the result in the recipient's application before using it to coordinate work. IFC support is export-only. It is limited to the representations listed here.

Keystone writes a project, site, building and the relevant levels in IFC4 STEP Physical File syntax. It preserves the model's millimeter length unit, translates volume and surface area quantities to m³ and m² and records stable feature tags, group membership, materials, colors and net solid quantities. The shape of a pane represents the actual glazing. The door element describes the leaf at its modeled pose. A rough opening is a void related to the wall. A cladding cut has its own void relation. Hardware handing, manufactured window types, frame certification and inferred fill relationships are excluded.

| Definition | IFC representation |
| --- | --- |
| Block and wall | Rectangular swept area with level-relative placement and rotation |
| Door and window cut | Separate IfcOpeningElement and IfcRelVoidsElement against the original gross host |
| General planar body | IfcFacetedBrep from exact vertices, oriented face loops and a single closed shell |
| Concentric cylinder or pipe | Extruded circle or hollow circle |
| General full-turn profile | IfcRevolvedAreaSolid of the oriented meridian |
| Rounded prism | Extruded rounded rectangle |
| Circular cut in a block | Difference of two swept solids |
| Planting | The analytic design envelope, with the photographic foliage omitted |

The writer does not emit screenshot geometry, prices, source plans, photos, tags drawn on paper, undo records or live edit constraints. Sheets and finish reports are separate outputs. Some design solids have no architectural role and are classified as generic building elements. Several distinct closed shells in one body are rejected. The result makes no claim of certification to a model view definition, contractual BIM requirements or a complete information delivery specification.

## Independent verification

[IfcOpenShell's validation API](https://docs.ifcopenshell.org/autoapi/ifcopenshell/validate/index.html) checks schema and EXPRESS rules. The separate [geometry checker](../Tests/verify_ifc.py) also reconstructs every selected product with the independent reader, applies its voids and checks world bounds, material, placement, name, declared net volume and integrated signed volume against the original solids. It uses a chordal reader for measurement, with explicit independent tolerances for curved and planar surfaces. See buildingSMART's [swept profile definition](https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcExtrudedAreaSolid.htm) and [opening conventions](https://ifc43-docs.standards.buildingsmart.org/IFC/RELEASE/IFC4x3/HTML/lexical/IfcOpeningElement.htm). The exchange schema is IFC4.

Run `Scripts/check.sh` to create fixtures. For the optional independent check, use a temporary Python 3.12 environment with `ifcopenshell==0.8.4`, `numpy`, `pytest` and their dependencies, then run `python Tests/verify_ifc.py` from this directory. These test packages are independent of the application and its build.

