# ProCAD validation record

The fixtures use local drawings, generated shapes and a synthetic survey. They establish reference behavior within [these limits](Limits.md). They do not establish fitness for permitting, structural analysis or fabrication.

## Reproduce

Start in the project root on an Apple Silicon Mac with Xcode selected. Use `Scripts/bootstrap-rust.sh` on a fresh checkout without the local toolchain. Run the commands below in a logged-in graphical session.

```sh
Scripts/check.sh
Scripts/bench.sh
Scripts/preview-launch.sh
Scripts/preview-tour.sh
Scripts/build.sh
```

The main check compiles the Rust library in both configurations, runs repeatable mutation and property tests, instruments a four-thread C client with AddressSanitizer and UndefinedBehaviorSanitizer, exercises Swift serialization and modeling, compiles the real Metal pipelines and drives an AppKit test process. It finishes with the hosted Xcode tests. The C sanitizers instrument the C client. They do not instrument every machine instruction in the separately built Rust library.

The December 13, 2026 runs on Apple M1 passed all 50 Rust cases in both Debug and Release and all 26 hosted Xcode tests. The deterministic driver used seed 4729021951 with 100,000 numeric mutations and 100,000 file mutations. The bridge performed 800 evaluations on four concurrent callers. The model tests, rendered frames, native interaction checks, Swift formatting, Clippy and both video decode checks passed. The test host logged macOS autoShortcut service connection warnings. An earlier run also reported an exit barrier timeout after its test cases completed. Xcode reported successful test sessions. This application does not declare App Intents.

The launch test measures presented Metal frames. To test hiding and restoring the animated view, the accessory process briefly exposes its own test window. It checks for a stopped clock and no new presentations while hidden, progression after restoring the window and immediate dismissal by Space. On this Mac, opening a saved Studio drawing from Launch Services initially created an unwanted second showroom. After moving showroom creation into AppKit's untitled-document callback, opening that file and launching without a file each produced one window.

A document-restoration crash in the test harness led to the concurrent document constructor in [FolioBridge](../ProCAD/FolioBridge.h). The [regression tests](../ProCADTests/FolioOpeningTests.swift) exercise background initialization, actual file open, reopening and preserving a valid scene after a corrupt read. A separate native regression moves a takeoff point, undoes, redoes and undoes again, checking that the trace and price survive the edit.

## Reference cases

| Area | Independent checks |
| --- | --- |
| Solids | Half-edge fans, edge sharing, closed shells, signed volume, area and analytic curved profiles |
| Operations | Orthogonal set identities, stepped bores, defective profiles and unsupported contacts |
| Solver | Constraint residuals, contradictory rules, rank deficiency, near-zero vectors and finite-value guards |
| History | Canceled revisions, dependency invalidation, unchanged geometry, parallel scene reads, undo and asynchronous saving |
| Facades and roofs | Prism volume, developed surface area, yaw, vertical build-up, distant and sub-resolution parameters |
| Grading | A 10 × 6 m ramp spanning −0.5 to +0.5 m across the previous grade has 7.5 m³ cut and 7.5 m³ fill. 128 generated surveys compare the net change against independently accumulated closed volumes. |
| Projections | Six directions, crossing roof planes, circular rim de-duplication, clipped shells, coincident surfaces, sill and header conventions, 384 generated rectangle pairs at local and distant coordinates |
| Import | Multi-layer DXF, calibrated multipage PDF, grayscale raster direction, accepted door gaps, reference registration and invalid station files |
| Finish estimates | Metric and imperial rate equivalence, sample costs, missing changes, line rounding, grouping, changed visibility, swatch forecasts and duplicate slab exclusion |
| Client visits | Swept clearance, rotated walls, doors, blocked options, valid viewpoints, matched paths sampled at 60 Hz and manual override of live playback |
| Presentation | Distinct Metal keyframes, trajectory clearance, image size, ray export cancellation, MP4 track and decoded frames, preserving an existing file on cancellation |
| Sheets | Print transforms, paper dimensions, overlarge scale rejection, detached annotations, cross-level projection, PDF text and omitted-price output |
| Manual takeoff | Concave regions in both directions, distant coordinates, repeated and sub-resolution points, exact run lengths, drawing-to-solid conversion, grouping, prices, omitted rates and unit conversion |

## Welcome and live editing

[Native blueprint tests](../Tests/BlueprintTests.swift) run in a separate AppKit process. The test starts the dark welcome window, skips Skyline, checks that no document was created, draws a room with native mouse events, and waits for all five preview bodies in the Metal view before mouse-up. It verifies that the document remains blank and has no undo entry until the user releases the drag. The test places a door, two windows, furniture, planting, paving and partitions, rejects an overlapping opening, exercises undo and redo, moves a sofa as a group, publishes a sheet and reopens the document in split view. It also exercises the dark template chooser and the handoff to five distinct workspaces. The harness ignores older test process window state. Separate hosted tests cover opening and restoring saved files.

AppKit's view cache omits Metal layers, so the [split view image](../Examples/Live%20Blueprint.png) combines the native view capture with a same-size ProVision render using the same scene and camera. The test separately checks the live Metal view's body count and drawn frames. The [independent sample checker](../Tests/verify_samples.py) verifies the published wall dimensions, scale, mounting references and opening labels for [Garden Studio](../output/pdf/Garden%20Studio.pdf).

[Template tests](../ProCADTests/TemplateTests.swift) regenerate all five starting projects through ProCore. They verify the number of bodies, independent part identifiers, editable terrain data, opening links, drawing units, name handling, geometry-free configurations and round trips through the native file format. Use `Scripts/test-studio.sh --blueprint` after building the debug Rust library for the focused native window checks.

## Independent interchange checks

The optional [IFC check](../Tests/verify_ifc.py) uses IfcOpenShell 0.8.4 on the generated IFC4 files. It separately checks EXPRESS rules, associations and reconstructed shapes. Its reader applies opening voids and triangulates surfaces in world coordinates. The checker measures the triangles directly, compares the six bounds and the integrated volume with the original ProCore results and checks the independent quantity entries. The tolerance for reconstructed volume is 10⁻⁷ relative for planar products and 3 × 10⁻⁴ for curved products. The reader's chordal measurement has finite resolution.

| Fixture | Reconstructed products | Opening elements |
| --- | ---: | ---: |
| Juniper House | 280 | 17 |
| Studio DXF | 9 | 5 |
| Kitchen | 320 | 1 |
| Bearing fixture | 14 | 0 |
| Two levels, including a blind cut and rotated wall | 3 | 1 |
| Hillside terrain | 1 | 0 |

All 627 products passed. The largest relative volume difference was approximately 0.0232% on the curved kitchen details. Juniper includes voids in the cladding in addition to the nine scheduled wall openings. Materials and quantities are independently associated. See [IFC exchange](IFC.md).

The optional [STEP check](../Tests/verify_step.py) uses cadquery-ocp 7.7.2. The independent reader recognized a block, rotated shell, shifted loft and chamfer as valid solids, with relative area and volume differences within 10⁻⁹. Neither independent reader ships with the application.

The optional [DXF check](../Tests/verify_dxf.py) runs after `Scripts/check.sh` in a Python environment with ezdxf 1.4.3. Its independent audit read 120 architectural outline entities, 57 grading entities, 14 manual geometry fixtures and 11 takeoff entities with zero errors or repairs. The test checks millimeter units, named layers, point counts, circle radius, polygon area and run length.

## Delivery checks

The eight published example PDFs contain 44 pages in total. The three 11-page sets, Garden Studio plan, grading plan and Studio takeoff use 17 × 11 inch media. The priced and design-only reviews each use four landscape letter pages. Page counts, media boxes and expected sheet identifiers were checked separately with pypdf and representative pages rasterized with Poppler. Both review PDFs use the same saved model and camera. The design-only version was checked for the absence of currency strings, price sources, allowances and rates.

Run `python3 Tests/verify_samples.py` in an environment with pypdf (tested with 6.21.4). This optional [independent reader](../Tests/verify_samples.py) checks all five saved model hashes, extracts the 44 pages, totals the Juniper finish CSV and compares it with the PDF. It also recomputes every Studio measurement from the saved coordinates in Python and checks the trace labels, extended USD amounts, missing prices and subtotal.

The packaging script creates a separate staging directory, checks entitlements, archives without file-provider metadata and extracts and verifies the result outside the Desktop sync domain. The [image script](../Scripts/disk-image.sh) mounts a read-only copy, checks its code signature with strict validation and compares its executable byte for byte with the built application. The app uses local ad-hoc signing. A new system, certificate change or public distribution requires separate signing and deployment checks.

