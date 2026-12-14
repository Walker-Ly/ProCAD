# Bluebook drawing workspace

## Start a blank blueprint

Choose **New Project → Blank Blueprint** in the welcome window or press **⌥⌘N**. The drawing starts on Level 1 with a blank grid. For an existing model use **View → Live 2D + 3D** (⌥⌘B). Drag the center divider to resize either side. Double-click the divider to reset it.

| Tool | How to use it |
| --- | --- |
| Room | Drag between two outside corners, or click twice. The inspector sets wall height, thickness and an optional fitted floor. The four walls and floor are created together. |
| Wall | Click centerline endpoints or drag. Hold Shift for an orthogonal run. With Connected walls enabled, the last endpoint starts the next segment. Press Return to finish or Escape to return to selection. |
| Door and Window | Click the wall at the center of the opening. Set rough width and height, window sill, door hinge or swing side in the inspector. A conflicting opening is rejected. |
| Furniture | Choose a sofa, chair, table, bed, garden bench or pergola. Press R to turn a placement by 90°. Click its center. |
| Landscape and Floor | Click a tree or shrub location. To place a lawn, bed, deck, path or floor, click the boundary corners and press Return. A temporary surface appears once the outline encloses a valid area. |
| Select | Pick a component in plan. Move it by clicking its new center, rotate it 90°, change its material or delete it. The plan tools move placed furniture as a group. Select a fitted opening to reverse a swing, change the hinge, edit the opening or remove it. |

The 3D pane previews geometry during placement. Click to commit it. Escape discards an unfinished operation. Zoom and pan in plan without moving the 3D camera. Drag in 3D to orbit, Shift-drag to pan and scroll to zoom. Use the scope button to resume automatic fitting after a manual camera change. The scissors button cuts the 3D view at an adjustable height above the chosen level. Changing that cut leaves the plan's cut height intact.

Use **Sheet** to inspect the printable page. Dimensions, notes, leaders and takeoffs are drawing information. The building dimensions on a floor plan use the wall envelope even when the sheet includes planting. A site plan measures the entire visible layout. Save with ⌘S. A document created as a blank blueprint reopens in split view.

The [Garden Studio document](../Examples/Garden%20Studio.procad) was created with these placement tools. Compare its [live view](../Examples/Live%20Blueprint.png) with the [published 1:50 sheet](../output/pdf/Garden%20Studio.pdf).

## Work on a sheet

Choose **Drawings** in the title strip or press **⇧⌘B**. Wide windows show each workspace tab. In a narrow window use the workspace picker or **View** menu. The navigator on the left selects a level, view and layers. The inspector on the right controls scale, paper, style, line weight, marks and title block.

## A coordinated set

Try **File → Examples → Juniper House & Garden**. These are example outputs of the same drawing engine.

- [Technical drawings](../output/pdf/Juniper%20Drawings.pdf)
- [Blueprints](../output/pdf/Juniper%20Blueprints.pdf)
- [Color plans and elevations](../output/pdf/Juniper%20Finishes.pdf)

| Sheet | Projection |
| --- | --- |
| L-101 | Site and planting, including tree and shrub symbols and scheduled counts |
| L-102 | Grading study when a terrain grid is available, with station heights, contours, slope and earthwork totals |
| A-101 | Floor plan cut at the specified height on a level |
| I-101 | Finish plan with material hatching |
| I-102 | Reflected ceiling, looking upward from the chosen height with the floor plan orientation preserved |
| A-102 | Roof plan with pitch callouts |
| A-201 to A-204 | South, east, north and west elevations |
| A-301 | Section through world Y, looking north |
| A-302 | Section through world X, looking west |
| M-101 | Top projection, also useful for mechanical parts |

Plan north is the document's positive Y. There is no geodetic or survey datum inferred from an imported image. X/Y below a vertical projection refer to its drawing axes. Each level-specific sheet keeps its own cut height relative to that level. Elevations and vertical sections use all enabled levels. Hide detail or planting layers to expose an architectural face. Use **Cut through model center** or type the desired section station. The linework engine removes hidden edges, draws cut faces with heavier boundaries and distinguishes actual model creases from display triangulation.

## Draw and edit

To use an existing drawing as a guide, import a plan, confirm the scale and select **Open as 2D reference**. Alternatively enable **Embed reference for 2D tracing** while converting walls. Toggle **Plan reference** in the drawing inspector and adjust opacity. Eligible imported DXF lines remain static guides with snap targets. A PDF or image stores a reduced grayscale page with its registration, without the source path. Reference graphics are excluded from solid exports and DXF. Enabling the reference in Bluebook includes it in the PDF or PNG.

The optional door-gap review looks for straight, exactly collinear horizontal or vertical wall segments on the same layer with unblocked gaps from 600 to 1,800 mm. Width is a search criterion only. Check the drawing intent before accepting. Accepted runs get wall material above the opening. Changing the scale, wall layer or accepted segments clears approvals. The Studio DXF has five such candidate gaps.

- Click an object in **Select**. Double-click to edit a component or sketch. **Doors & windows** on a wall edits the rough openings. Direct blueprint placement fits panes and leaves automatically. In **Exterior**, use **Glazing** for unfilled openings. The optional dashed swing on an unfilled opening is a graphical convention.
- Use the mouse wheel or pinch to zoom. Drag with the right or middle mouse button, the Pan tool or Space held to move the sheet. Trackpad scrolling pans. **F** fits the page.
- Choose Line, Rectangle, Circle, Area, Dimension, Text, Leader or Revision. The inspector lets you switch between aligned, horizontal and vertical dimensions. Choose two endpoints by clicking or dragging. An area mark reports the area of a rectangle. A circle uses center and radius. Enter text before placing a note or choosing the two ends of a leader.
- Endpoints can snap to visible line ends and typed model references. Turn on Ortho or hold Shift to restrict directions. **Enter a point** accepts exact coordinates. Linked corners, wall centerline ends and opening endpoints follow changes to their host in plan. Free points and arbitrary projected edge ends are static. Use **Move start** or **Move end** to replace an attachment. Detached references prevent PDF or PNG export.
- Select an annotation near its endpoints or through the list in the inspector. Use Delete or the trash button to remove it. Escape cancels the current drawing tool. Undo and redo use the document's history.
- Use **Room names** to label detected spaces. Use the scope button beside a name to place its text inside the room. Tags are shared between floor and finish plans. They are matched by location, so review them after splitting or merging rooms.
- For a custom **Floor** or **Landscape** boundary, a repeated first point also closes the loop. Backspace removes the last corner before closing. Use the 3D inspector to edit the resulting profile. ProCore checks the loop before installing the new model.

## Tally quantities directly from a drawing

Choose **File → Examples → Studio Takeoff** or open the [editable Studio estimate](../Examples/Studio%20Takeoff.procad). Compare its [blueprint](../output/pdf/Studio%20Takeoff.pdf), [CSV](../Examples/Studio%20Takeoff.csv) and [DXF geometry](../Examples/Studio%20Takeoff.dxf). The demonstration uses the embedded centerlines of [Studio.dxf](../Examples/Studio.dxf). To start your own estimate without making solids, choose **Open as 2D reference** when importing a calibrated drawing.

1. In **Drawings → Takeoff**, pick **Polygon area** (A), **Linear run** (U) or **Item count** (C). Type a name, choose a symbol for counts and click the points in order. Use the inspector for exact coordinates. Return or **Finish** commits. Backspace removes the last point before committing. Escape cancels.
2. Click the trace, symbol or schedule row to select it. Use the point number and **Move** or **Point coordinates** to edit. The blue outline identifies the selected point. A plan snap copies the location at the time of measurement. Check the trace again if the model changes.
3. Set an optional material price in USD per displayed unit. Enter an allowance between 0 and 100 percent for area or length. Item counts stay whole. Prices retain their original quoted unit when the display switches between metric and imperial. A line rounds once to cents. An empty price is excluded and reported as unpriced.
4. The **2D takeoff** layer controls sheet visibility. With the layer visible, the drawing key lists net quantities and item numbers. Estimates do not print on the drawing. **Export takeoff CSV** lists every trace on the checked sheets, including hidden ones, with net, perimeter, allowance, rate and extended price. Overlapping areas, retraced runs and repeated views count separately. Choose the scope carefully.
5. For a supported trace on a plan, use **Build in 3D**. Choose a component, check the level, thickness, height and base offset as applicable. A polygon can create a floor, deck, paving, lawn, bed, soffit or ceiling. Runs support walls, molding, baseboards, backsplashes, beams, fences, hedges and retaining walls. Plant, post and light counts can make trees, shrubs, columns and downlights. Water, drain, switch and outlet symbols are 2D only.

Each conversion creates an editable assembly and a link back to it. Undo restores the prior drawing and model together. A traced run produces separate square-ended pieces centered on its segments. Check joints, orientation, overlaps and gaps. Changes in either representation are independent. Manual rates remain with the trace. Do not add the same scope from the 3D quantity schedule again.

The sample floor covers 19.125 m² with a 19 m perimeter. At 8% extra, the quantity is 20.655 m². The fictional $48/m² rate extends to $991.44. Four priced lines total $1,339.45. The water-point line has no price. Labor and tax are excluded.

## Publish

**Publish** or **⌘P** opens a sheet list. Use the checkboxes or All to build a multipage set. The style and paper controls in this window affect this export. Change them in the drawing inspector to save them with the project. A fixed scale that doesn't fit the paper must be adjusted before issuing the drawing. Automatic fitting chooses the first available ratio that fits the drawing bounds.

| Format | Contents |
| --- | --- |
| Vector PDF | One to 128 selected sheets in order, including labels, dimensions, title blocks and visible annotations. Material textures or an embedded scan may be included in the PDF. |
| PNG | Current sheet including its title block, up to 6,400 pixels across |
| DXF | Current orthographic model outlines and section edges on named layers, at 1:1 in millimeters. **Include 2D geometry** adds visible drafted lines, rectangles, circles and manual takeoff coordinates. |

The DXF uses layer `G-ANNO` for manual geometry. Each measurement gets its own layer numbered to match the CSV. For example, `G-QTO-1-AREA` is a closed polyline, `G-QTO-2-RUN` an open polyline and `G-QTO-3-COUNT` a collection of points. The circle and point entities follow the Autodesk [CIRCLE](https://help.autodesk.com/cloudhelp/2021/ENU/AutoCAD-DXF/files/GUID-8663262B-222C-414D-B133-4A8506A27C18.htm) and [POINT](https://help.autodesk.com/cloudhelp/2024/ENU/AutoCAD-DXF/files/GUID-9C6AD32D-769D-4213-85A4-CA9CCB5C5317.htm) definitions. ProCAD's wall importer only interprets the supported straight linework. It does not recreate the takeoff or circular entities. Use the native file for editing those records.

Print PDFs at actual size. Measure the printed scale bar before using a physical sheet. Review label placement and crowded details at the intended scale. Curved display outlines use chords. Room detection assumes closed, axis-aligned wall layouts. A drawing documents the current modeled geometry and is a study for review. Any required professional checks and approvals remain separate.

