# ProCAD workflows

## View, select and measure

Press **⌘K** or use the magnifier in the title strip to search for a command. Type a task such as “finish”, “framing”, “opening” or “cut”. Use the arrow keys and Return or click a result.

Drag to orbit. Shift-drag, right-drag or middle-drag to pan. Scroll or pinch to zoom about the cursor. Double-click a part to frame it. **F** fits all visible bodies, **G** toggles the grid, and **M** toggles two-point measurement. Use the cube faces or **⌘1** through **⌘7** for standard views. The bottom controls switch projection, wireframe and horizontal sectioning. The section slider shows world Z in the project’s units. A cut shows a hatched visual cap. It leaves the model intact.

Choose **Body**, **Face**, **Edge** or **Vertex** above the viewport before clicking. The inspector displays the underlying area, length or coordinate. Click two modeled vertices in Measure mode for the three-dimensional straight-line distance. Curved silhouettes are sampled for picking. A circular boundary measures its analytic arc length. A pole or disk center can be used as a center snap.

In the browser, use the eye button to toggle visibility. Click **History** to see construction order. The folder button creates an assembly from selected entries. A contextual menu can move an individual body between assemblies. Fit, editing and deletion are available from the inspector. Undo and redo restore successful revisions. The Stop action cancels pending regeneration and keeps the last valid revision.

## Design

- **Sketch** starts an empty profile. Click points in order, then click the first point to close or use **Close loop**. Drag points or enter their coordinates. The amber edge starts at the active point and ends at the next. Add geometric or dimensional rules there, then use **Solve**. Remove a rule with its × control. A profile with rules must have its rules removed before deleting vertices.
- **Extrude**, **Revolve**, **Loft** and **Sweep** open the same editor. A revolution uses local X as radius and local Y as height. Loft accepts a positive top scale and XY displacement. Sweep translates the profile to an offset midpoint and back, preserving its orientation. Edit any profile again from the inspector.
- Add **Block** or **Cylinder** directly. Enter millimeter values and press Return. A cylinder's bore value is a radius. Position refers to the base-center origin of a primitive. The block family can switch among plain, vertically filleted, vertically chamfered and open-top shell geometry. Changing the treatment replaces the previous treatment.
- Select an unrotated rectangular block and choose **Circular bore** in the inspector. Set diameter, XY offsets and through or blind depth. The tool becomes a hidden cylinder and the output retains both references. **Combine** offers union, subtraction and intersection within the supported geometry families. Hidden inputs remain editable. Delete a Boolean result before its dependencies.
- The **File** menu imports a supported STEP or STL prism. Export either the visible model or a selected body. For a faceted STEP test case use a plain or chamfered block. For curved surfaces choose a mesh format and set the chord tolerance.

## Build

**Wall**, **Beam** and **I-beam** use two centerline points on the placement plan. **Slab** and **Footing** take opposite corners. **Column** takes a center point. Switch off **Ortho** to place an angled run. Enter the exact base offset, dimensions and rotation alongside the drawing. The orange dot marks local start. Existing endpoints and corners take precedence over grid snaps. The Framing tool lays out a specified number of joists or studs at a center spacing. Generated members can be adjusted individually.

New building projects use feet and inches by default. Set the unit display in **Levels**. In building length fields, explicit examples include `2400 mm`, `2.4 m`, `96 in` and `8' 6 1/2"`. Bare numbers mean mm in metric mode and decimal feet in imperial mode. Display rounds fractional inches to the nearest sixteenth. The design kernel, engineering section properties, geometry exports and sketch constraints use millimeters. Changing levels translates members by the elevation difference while preserving their base offsets. The Level visibility selector can isolate a floor.

| Command | Result and scope |
| --- | --- |
| Review → Room Areas & Flooring | Detect closed rectilinear spaces on a visible level. Choose a room and finish, then create an independent extrusion. Net areas exclude wall footprints. Door and window voids are closed for this test. |
| Review → Check Interferences | Sweep visible bounds, then compute positive intersection volumes for covered solids. Read the exclusion and unresolved counts. Isolate a pair for inspection and exit isolation to restore the view. |
| Review → Plan Stock Cuts | Group visible boards by stock, section, finish and thickness. Set stock length, width, edge or end trim, kerf and optional rotation. Step through the blanks. The CSV identifies each placement and every oversized part. |
| Review → Opening Schedule | Locate visible door and window rough openings. Marks follow visible wall order. Start, sill and head are measured in the host wall coordinates. |
| Review → Quantity Takeoff | Filter by level or visibility. Use the pencil to enter a category rate in USD per displayed unit, apply the allowance, then set the rate. Unpriced rows stay unpriced. Save rates and units into the document. |
| Review → 2D Drawings & Blueprints | Choose plan, elevation or section. Set a level, layer mask, cut, paper and scale. Publish PDF, PNG or 1:1 DXF outlines. See the [drawing guide](Drawings.md). |

Takeoff wall area is net area of **one** wall face. Flooring uses its footprint. Panel goods use a broad face. Slabs and footings use volume. Framing and trim use length. Columns and hardware use count. Prices and allowance percentages come from the user. Excluded operations, joints, openings, whole-unit rounding, tax and labor can affect real purchase quantities and prices. Check the schedule before estimating or ordering.

## Interiors

Start from **File → Examples → Kitchen Showroom**, a building or imported walls. Use **Cabinets** to place lower or upper cabinets. Choose width, number of bays, panel stock, door style, toe kick, worktop, backsplash and crown as applicable. Cabinet fronts point toward local −Y before rotation. The resulting assembly contains separate gables, backs, tops, bottoms, shelves, rails, recessed panels and pulls. Cabinet runs and framing arrays create individual features. A later adjustment to one board affects that board only.

Use **Visualizer** to preview two options under one camera. Choose **Surface** and **Scope** to affect all matching parts or only those in an assembly. Choosing a specific assembly with all surfaces applies a common finish to its members. The reference and working option menus select saved combinations. The camera control offers presentation, current viewport, isometric, top and front views. Drag the vertical line for a wipe comparison. Rotate or zoom with the bottom controls. Hiding a group can demonstrate alternative hardware or finish configurations.

**Add photo** accepts an evenly lit sample. The app embeds an sRGB JPEG up to 1,024 pixels across, discarding the original path and metadata. Repeat width is in mm. Rotation controls grain orientation on the local projection. The material inspector also exposes color, metallic response and roughness. The visualizer records up to 24 named finish and visibility snapshots. Each references stable part identities, preserving later dimension edits. **Apply & keep options** commits the working look and options together. **Cancel** discards unsaved visualizer changes.

**Export A/B** produces a 3,220 × 1,110 comparison PNG or a 3,220 × 1,192 PNG with the finish-cost row. **Photo** produces a single 3:2 image with a choice of angle, resolution up to 3,600 × 2,400, background, lighting and projection. Use Live for grid or section images. The higher-quality modes trace rays and can be stopped. Verify color and scale with the physical sample. [Walkthrough and tour guide](Walkthrough.md).

## Files and recovery

A `.procad` document contains versioned feature history, levels, material data, custom image samples, visibility, configuration snapshots and unit prices. Camera, live selection, panel layout and undo stack are session state. AppKit controls safe saving and versioning. Each edited document also writes a debounced checkpoint to its sandboxed Application Support folder. Clean closing removes its own checkpoint. **File → Recover Model** loads a surviving copy into a separate unsaved document after verifying its checksum and rebuilding its solids. Save the recovered result under a new name. ProCAD never overwrites a damaged original during recovery.


## Exterior and landscape

**File → Examples → Juniper House & Garden** has three saved finish schemes, an indoor and outdoor route, roof panels, cladding, glazed openings, furniture, a slatted canopy, trees and planting beds.

- **Exterior → Fit roof** projects visible wall corners onto the axes of the longest wall. Check the rectangular envelope and wall top. Overhang is horizontal on all sides. Enter rise per 12 units of run, vertical build-up, end-wall depth and materials. The gable is one folded, closed prism. End walls are independent solids. Use **Shed roof** to place a single-pitch panel.
- **Clad wall** makes a new leaf on the left or right of a wall viewed from its start toward its end. It copies the current openings. Use **Glazing** to add individual panes and hinged door leaves. Leave room for jambs and reveals. Verify positions if the host changes later. Photoreal mode transmits light through the glass.
- **Deck** and **Soffit** place rectangular panels. **Pergola** creates posts, carriers and shade battens. **Interiors → Furniture** places a bed, sofa, chair, table or garden bench. The scheduled base is one cost item. Additional elements remain editable solids. Matching upholstery follows the scheduled item in finish comparisons.
- **Landscape** offers lawn, planting beds, pavers, hedge, fencing, retaining walls and individual trees or shrubs. Set the mature spread and height. **Plant row** fits equal intervals between its two endpoint centers. The requested maximum spacing sets the minimum number of intervals. A warning reports overlapping crowns.
- **Drawings → Landscape** can instead trace an irregular ground finish. ProCore makes a closed prismatic region from a single simple loop. A self-crossing outline fails validation. Model adjacent areas separately to avoid overlap in area totals.

## Contour grading

Open **File → Examples → Hillside Grading**, select the terrain and choose **Landscape → Grade**. With no selected terrain the tool starts a new grid. Click any survey point and edit its existing or proposed absolute elevation. Enter a uniform slope from the southwest corner or import a [station CSV](../Examples/Hillside%20Stations.csv). The file is UTF-8, one row per XY position, with this exact field order in millimeters.

```csv
x_mm,y_mm,existing_mm,proposed_mm
0,0,0,-500
10000,0,0,500
0,6000,0,-500
10000,6000,0,500
```

The last column is optional and defaults to the existing height. Use a complete rectangular grid with uniform X and Y intervals and 2–41 points per axis. Order is immaterial. Spacing may differ between axes. Duplicate, missing, nonfinite and irregular stations are rejected. The grid uses local model coordinates. Registration with an external survey, georeferencing and benchmarks remain the user's responsibility.

A cell uses two planar triangles with a southwest to northeast diagonal. Existing and proposed surfaces share the same basis. **Cut / fill colors** indicates average change per triangle. Quantities integrate both sides of the exact zero crossing within each cell. The artificial solid base lies below the lower of the two surveys. Its volume cancels in a change calculation. Use the dedicated earthwork report for cut and fill. Ledger's terrain quantity is plan area.

**Grid** adjusts the cell count, dimensions, datum, base depth and contour interval. Resampling interpolates the two original height fields. Keep the original station file. Optionally set tree and shrub bases from the selected surface. The 3D camera follows the surface at its XY location. Use separate levels for grades and occupied floors if they overlap at different heights. Walkthrough navigation is a visual review aid without slope, slip, construction access or accessibility analysis.

**Report** lists surface and plan areas, range and steepest triangle. Export the spots and quantities separately. **Drawings → Grading plan** shows contours and spot heights. The [sheet](../output/pdf/Hillside%20Grading.pdf), [DXF](../Examples/Hillside%20Contours.dxf) and [earthwork report](../Examples/Hillside%20Earthwork.csv) give examples. The volumes do not include compaction, bulking, stripping, temporary access or allowances.
