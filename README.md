# ProCAD

A native Apple Silicon CAD application for parts, buildings, interiors, sites, drawings and client presentations. Swift and AppKit manage macOS documents, SwiftUI hosts the tool panels, ProCore evaluates geometry in Rust and ProVision renders with Metal.

![One model with two finish options, rendered by ProVision](Examples/Atelier.png)

## Run on this Mac

Open **Build/ProCAD.app**. The local build is ad-hoc signed. It is intended for this Mac. The starter project now targets arm64 macOS 14 and later and was developed with Xcode 27.2. The application has no server or network requirement.

**Build/ProCAD.dmg** and **Build/ProCAD.zip** contain the same app. The mounted read-only image and a fresh ZIP extraction both passed strict signature verification. The Desktop sync provider on this Mac reattaches Finder metadata after build, which can cause a strict codesign check on the loose bundle to report FinderInfo. Use the mounted image or a fresh extraction in an unsynced local directory for strict verification. These packages use local signing and have not been notarized for redistribution.

After [Skyline](Examples/ProCAD%20Launch.mp4), the dark welcome window lists only recent projects. The fourth button, **Examples**, opens a separate gallery of editable example projects and a practice floor plan. Choose **Back** or press Escape to return. Click to skip the flight or press Space or Escape. **Window → Welcome to ProCAD** brings the window back. Open a file from Finder to go straight to that document. Click the **P** in the workspace to replay Skyline. **Help → Play Skyline at Launch** sets a preference. macOS Reduce Motion takes priority.

## Start a project

Click **New Project…** in Welcome, use **File → New Project…** or click the new-document icon in the workspace. The [template chooser](Examples/Templates.png) stays in dark mode. The [Interior option](Examples/Interior%20Template.png) shows how to include or omit starter geometry. Pick a template, optionally enter a name, and click **Create**. You can also filter by keyword, select with the arrow keys and press Return, or double-click a template. Cancel takes you back without creating a document.

| Template | Starting workspace | Included geometry |
| --- | --- | --- |
| Blank Blueprint | Drawings with live 3D | Empty grid on Level 1 |
| Interior | Interiors | Open room with two walls, an oak floor and a window |
| Exterior | Exterior | Gabled house shell with a door, windows and floor |
| Landscape | Landscape | Flat 18 × 12 m site with 25 editable elevations |
| Mechanical Design | Design | Rounded 100 × 60 × 12 mm plate |

Clear **Include…** to start any of the four specialized workspaces empty. The included parts are editable and appear in project quantities. Architectural projects default to feet and inches, with metric available in the Units picker. Mechanical models use millimeters. Save with **⌘S** to choose a file location.

## Draw a blueprint from scratch

Choose **New Project → Blank Blueprint** or **File → New Blueprint** (⌥⌘N). Drag opposite corners with **Room**, then click on the walls with **Door** and **Window**. Choose **Furniture** or **Landscape** and click to place items. Use **Wall** to draw partitions and **Annotate** to document the plan. Choose **Sheet** to check the title block and print layout or **Publish** (⌘P) to export.

![Garden Studio in the live editor](Examples/Live%20Blueprint.png)

Open the [editable Garden Studio](Examples/Garden%20Studio.procad), inspect its [scaled blueprint](output/pdf/Garden%20Studio.pdf) or follow the [live drafting guide](Docs/Drawings.md). For another model, choose **View → Live 2D + 3D** (⌥⌘B).

## Explore a house, garden and drawing set

Open **File → Examples → Juniper House & Garden** or [the saved house](Examples/Juniper%20House.procad). Use the workspace tabs or the workspace picker in a compact window.

The [house and garden](Examples/Juniper%20Garden.png), [interior](Examples/Juniper%20Interior.png), [exterior](Examples/Juniper%20Exterior.png) and [two finish options](Examples/Juniper%20Options.png) were rendered from the model. Compare the [priced selection PDF](output/pdf/Juniper%20Selections.pdf), [design-only PDF](output/pdf/Juniper%20Design.pdf) and [line-item CSV](Examples/Juniper%20Options.csv).

| Workspace | What to try |
| --- | --- |
| Design | Sketch, constrain, extrude and combine supported solids |
| Build | Import a floor plan, place components, edit openings and prepare quantity schedules |
| Interiors | Compare finishes, fit cabinets and lay out furniture, counters, flooring and trim |
| Exterior | Fit a pitched roof to wall extents, add cladding, glazing, door leaves, decks and a pergola |
| Landscape | Plant a row, build a path, enter site elevations and compare cut and fill |
| Drawings | Edit notes and dimensions, place modeled parts in plan and publish plans, elevations and sections |

Use **Walk** (⇧⌘T) to visit the house. Drag to look and use WASD to move. Click a finish, pick its replacement and press Space to compare A and B. Press **C** for the cost breakdown, **P** for photos, or **Tour** to play a saved route and export an MP4. The sample rates are fictional material prices in USD. Enter actual rates before estimating a job. [Watch the example comparison](Examples/Juniper%20Walkthrough.mp4) or [read the controls and pricing rules](Docs/Walkthrough.md).

Press **⇧⌘B** to enter Drawings and **⌘P** to publish. See the [technical set](output/pdf/Juniper%20Drawings.pdf), [blueprints](output/pdf/Juniper%20Blueprints.pdf), [color sheets](output/pdf/Juniper%20Finishes.pdf) and [drawing guide](Docs/Drawings.md).

Choose **File → Examples → Studio Takeoff** or open [the estimate](Examples/Studio%20Takeoff.procad) to work directly from a plan. Use **Drawings → Takeoff** to measure irregular areas, runs and fixtures. Select a trace to change its rate or choose **Build in 3D** for supported components. Review the [measured drawing](output/pdf/Studio%20Takeoff.pdf), [priced CSV](Examples/Studio%20Takeoff.csv) and [layered DXF](Examples/Studio%20Takeoff.dxf). Manual traces and 3D quantities are separate estimates.

Choose **File → Examples → Hillside Grading** to inspect a sloped site. In Landscape choose **Grade** on a selected terrain to compare existing and proposed elevations. Try the [station file](Examples/Hillside%20Stations.csv), [earthwork report](Examples/Hillside%20Earthwork.csv), [contours](Examples/Hillside%20Contours.dxf) and [grading plan](output/pdf/Hillside%20Grading.pdf).

For a still comparison, choose **Interiors → Visualizer** or press **⇧⌘L**. Move the divider across the kitchen to compare options. Choose a surface and an assembly to limit an edit. **Add photo** embeds a finish sample. Set its repeat width and grain rotation, name the combination and click **Save option**, then **Apply & keep options**. Save the document with **⌘S**. **Export A/B** writes a labeled comparison image.

Choose **Help → ProCAD Field Guide** for task instructions and example models. Press **⌘K** to search tools by name. **File → Examples** also includes a courtyard building and a bearing fixture. Each uses editable ProCore features. **⌘N** opens an empty document. **⇧⌘N** starts a building with a base level.

**Export** in a modeling workspace includes [IFC4 exchange](Docs/IFC.md). The [sample IFC file](Examples/Juniper%20House.ifc) uses the identifiers and dimensions of the saved Juniper model.

## Start from a plan

1. Choose **File → Import Construction Plan** or press **⌘I**. Use **Help → Examples → Studio Floor Plan** to load the bundled [Studio.dxf](Examples/Studio.dxf). Keep the A-WALL layer selected.
2. Review the blue wall centerlines. Click a suggestion to toggle it. Use **Trace wall** to add a missing segment. For PDF or image sources, choose the correct page and calibrate using two points a known distance apart, or enter millimeters per pixel. Reducing a page to a raster loses detail.
3. Set wall height and thickness. Review door-sized gaps and accept only the ones you want turned into rough openings. The optional 150 mm slab is a rectangle around the accepted wall extents. Use **Open as 2D reference** for tracing alone. **Build 3D model** creates individual solids. **Build & walk** also starts a walkthrough. Try the [ready-to-walk model](Examples/Studio%20Walkthrough.procad) or [view the alternatives](Examples/Studio%20Options.png).
4. Select a wall and choose **Opening**. Position rectangular door and window voids from the marked start and base. Use **Levels** for elevations, visibility and architectural units.
5. Use **Review** for rooms, interferences, rough openings and stock layouts. **Takeoff** and **Sheets** export a quantity CSV, scaled PDF, PNG or 1:1 DXF outlines.

This implementation requires human review. It cannot derive unknown heights, wall assemblies, structural adequacy or code compliance from a drawing. See [workflows](Docs/Workflows.md) and [supported geometry and limits](Docs/Limits.md).

## Build and validate

From the root on an Apple Silicon Mac with full Xcode selected, use the following commands. The first command is only needed on a fresh checkout. It downloads a pinned local compiler from Rust's distribution service and checks each archive against its SHA-256 digest. It does not edit shell profiles or install system-wide packages.

```sh
Scripts/bootstrap-rust.sh
Scripts/build.sh
Scripts/disk-image.sh
Scripts/check.sh
Scripts/bench.sh
```

The optional disk image script verifies, mounts, compares and detaches the application image, then writes package hashes. To verify the current archives and executable, run `(cd Build && shasum -a 256 --check SHA256SUMS)`. Rebuild the disk image when the app changes.

The project-local toolchain and its generated Xcode input list are already set up in the working copy. **Build** or **Run** in [ProCAD.xcodeproj](ProCAD.xcodeproj) invokes Cargo offline. The script sandbox reads the generated list in `.toolchains/ProCore.xcfilelist`. Regenerate it with `Scripts/configure-rust.sh` if the local compiler tree changes. The toolchain, Cargo outputs, test snapshots and signed executable are excluded from source control.

**⌘U** runs the hosted XCTest suite. The full check script additionally runs both Rust configurations, Clippy, a deterministic mutation driver, an ASan/UBSan C client, Swift data and interoperability checks, real Metal snapshots and a transient native interaction harness. AppKit and GPU tests require a logged-in graphical session. The benchmark script times release code. Results depend on thermal state, display conditions and workload.

## Engineering notes

- [Architecture and ownership contracts](Docs/Architecture.md)
- [Modeling, construction and presentation guide](Docs/Workflows.md)
- [Test coverage and independent verification](Docs/Validation.md)
- [Limits and numerical policies](Docs/Limits.md)
- [Measurements on the M1](Docs/Performance.md)
- [App icon provenance](Docs/AppIcon.md) and [surface atlas provenance](Docs/SurfaceLibrary.md)
- [Skyline playback and preview generation](Docs/Skyline.md)

