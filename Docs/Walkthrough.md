# Client walkthrough

## Start a visit

Open [Studio Walkthrough](../Examples/Studio%20Walkthrough.procad) to try the imported architectural plan, or choose **File → Examples → Juniper House & Garden** to walk between the site and furnished rooms. **File → Examples → Kitchen Showroom** has detailed cabinets, finishes, worktops and fixtures.

Use **Walk** in the title bar or **Review → Client Walkthrough** (⇧⌘T). If the command is unavailable, check that a visible level has walls, a slab, flooring, a deck, paving, a lawn or a planting bed. A visit opens at the first clear saved viewpoint on the selected level if available. An automatic starting point is used otherwise.

Use **⌘I** to bring in your own DXF, PDF or plan image. Confirm the scale, review every wall centerline and check the dimensions. The import window lets you include a rectangular slab, try sample finish combinations and enter a walkthrough. Add door openings to walls in the model so routes can cross between closed rooms.

| Control | Action |
| --- | --- |
| W / S or ↑ / ↓ | Walk forward or back |
| A / D | Move sideways |
| Drag, ← / →, Q / E | Look around, turn or tilt |
| Shift | Move faster while held |
| Click a surface | Select it for a finish change |
| Double-click a floor or click the map | Find a route and walk there |
| Option-click the map | Jump to that location |
| Space | Switch between reference A and working design B |
| C / P | Compare costs or capture a photograph |
| M / H | Show or hide the map or material options |
| R | Find a starting position on this level |
| Esc | Stop a route, then exit the visit |

The settings menu adjusts speed, eye height, field of view, collision handling, backdrop, light direction, exposure, on-screen controls and idle image refinement. Use **Views** to save the current pose or return to a viewpoint after changing a finish. A saved pose contains the level, XY, viewing direction, eye height and field of view. It doesn't store a copy of the model.

### What walking assumes

Traverse works at one floor elevation at a time. The visitor has 175 mm of horizontal clearance, tested against swept, oriented boxes. Door openings must have adequate width and headroom. Windows remain obstructions. A visible door leaf is another obstacle. Nonrectangular objects can have conservative bounds. The map uses the envelope of the level rather than exact floor support at every XY. The route planner uses bounded grid search, smooths the path, then checks each movement segment. It does not assess access codes, stair travel or egress.

## Material choices and prices

1. Pick a reference in **A**. **On entry** keeps the look the document had at the start of this visit.
2. Choose or edit **B**. Click a surface and choose **Part**, **Group** or **All** on the level. The number under a finish is the projected B minus A total if you apply it. A negative value means the priced finish scope decreases.
3. Click a swatch or **Add photo**. PNG and JPEG samples work best when flat, evenly lit and viewed straight on. Photos are embedded with the model. Appearance edits go into the live document with undo. Exit keeps B. Use **Restore entry finishes** to put the original look back.
4. Click the cost badge or press **C**. Review application type, finish, quantities, unit, price source and allowance for each line. Enter supplier rates or copy a relevant category rate from the takeoff. Disable example rates to work from entered prices alone. Export a comparison CSV from this panel.
5. Use the save option action to keep the look, **P** to export the current view or a side-by-side comparison, and **⌘S** to save the model. Paired photographs require a viewpoint that is clear in both designs.

The example prices are fictional USD inputs for trying the controls. They are independent of location and supplier. The finish comparison covers visible finish materials across all levels. It excludes tax, labor, unspecified details, non-finish components and contractor markups. It is separate from the construction quantity takeoff. Unpriced changes block a numeric difference. Unchanged unpriced lines can cancel, with partial subtotals explicitly identified.

| Cost scope | Basis |
| --- | --- |
| Paint, cladding and backsplash | One face net of modeled openings |
| Glazing | Pane width times height |
| Counter and cabinet panels | Broad-face area |
| Flooring, paving, planting beds, lawns, deck, ceiling and soffit | Plan area from solid volume divided by thickness |
| Pitched roofing | Length times developed slope distance |
| Triangular infill | Half span times rise |
| Crown, baseboard, fence and hedge | Modeled length |
| Trees, shrubs, doors, furniture and hardware | Scheduled count |

Until a visible finish floor is placed, the entire top of a slab on that level serves as a flooring proxy. Adding flooring turns the proxy off for the level. Check incomplete rooms and uncovered areas. A picture of a finish changes its appearance without changing measured surface area. Quantities are converted to each quoted unit and multiplied by the allowance and rate. Each extended line is rounded to cents before comparing the two totals.

## Image quality

ProVision supplies a moving Metal view. Radiance refines the view while you pause on supported hardware. Large exports have higher sample counts and can be stopped. Photoreal mode uses a ray accelerator, direct lighting, indirect reflection, a sampled environment, surface textures, glass transmission and denoising. The Garden backdrop includes a photographic panorama and a ground extension for sites with lawns. Planting envelopes get procedural branches and leaves in client views. A preview ceiling and lights can be enabled for imported walls. These are presentation aids. They stay out of drawings, quantities and geometry exports.

Compare [the imported plan options](../Examples/Studio%20Options.png) and [the kitchen options](../Examples/Atelier.png). Physical samples, site conditions and supplier quotations remain necessary for final selection.

## Selections PDF

Choose **Interiors → Visualizer → Export A/B → Client review PDF**, or press **P** while walking, turn on **Side-by-side A/B** and choose **Client review PDF**. Choose whether to display the costs. The first page pairs two actual rendered views, with space to record a preference. The following pages compare the quantities grouped by application and finish.

The [priced Juniper review](../output/pdf/Juniper%20Selections.pdf) uses fictional example rates. Its [design-only version](../output/pdf/Juniper%20Design.pdf) omits monetary values, price sources and allowances. The document still contains the project and finish names. Avoid putting confidential information in those names when sharing.


## Guided tour and MP4

Save two or more clear viewpoints on one level. Choose **Tour** or **Views → Guided tour & movie**. Use the checkboxes and arrows to choose the stops and order for this visit. Adjust travel speed and dwell time. **Play tour** runs the route in the live view. Pause, resume, stop or switch finishes while walking. Manual movement and Esc take control immediately.

**Export MP4** creates a silent 16:9 H.264 film at 30 fps. It uses the live Metal renderer with contact shading. The still-camera ray tracing pass is independent. Choose one look or repeat the identical camera path for A and B, with optional viewpoint captions and a price comparison. Captions and price overlays can be disabled for a clean film. Paired tours require identical visible geometry. The two finishes may differ. An export writes to a temporary file and replaces the selected destination only after the complete movie is finalized.

Promenade allows 2–24 saved stops and up to four minutes per traversal. All stops must be clear at the highest eye setting used. Travel has acceleration and deceleration ramps. Turns use the shorter angle and occur between checked translation segments. The planner rejects unreachable destinations. Adjust the saved viewpoints if a doorway is too narrow or a furniture placement blocks travel.

[Watch the matched Juniper tour](../Examples/Juniper%20Walkthrough.mp4). Run `Scripts/preview-tour.sh` from a logged-in session to generate and decode-check another copy in `.build`.
