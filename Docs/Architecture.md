# ProCAD design record

## Scope and invariants

ProCAD is a macOS application with an editable, versioned modeling recipe. One model unit is one millimeter, Z is up, and the right-handed XY plane is the sketch plane. The kernel uses binary64. GPU display coordinates may be binary32 after rebasing. No render buffer participates in solid modeling, mass properties, or history reconstruction. Each construction must either establish a valid oriented boundary or return a specific error. A failed edit leaves the last successful model available and clearly identified. Interchange subsets must be explicit.

## System map and ownership

| System | Responsibility |
| --- | --- |
| **ProCore** | Dependency-free Rust static library, the authority on solids and their validity |
| **Datum** | Numeric domain, vector algebra, filtered predicates, intersections and transforms |
| **Spline** | Rational and polynomial curve and surface evaluation |
| **Loop** | Simple profiles, planar faces, half-edge incidence, shell validation and mass properties |
| **Forge** | Constructive geometry, including explicit curved boundaries and restricted solid operations |
| **Gauge** | Constraint residuals and damped numerical solves with convergence checks |
| **Relay** | Ordered feature dependencies, cancellation, bounded parallelism and incremental reuse |
| **Facet** | Chord-error-controlled display derivatives, edge and face provenance, spatial queries |
| **Bridge** | C layout contract, immutable retained results and bounded slices |
| **Folio** | Swift model, versioned serialization, undo history and recovery |
| **FolioBridge** | Objective-C entry point for AppKit's concurrent document constructor |
| **Studio** | Native workspace, part tree, sketch, inspector and command routing |
| **PlanLift** | Construction plan decoding, calibration, review and conversion to editable solids |
| **ProVision** | Metal viewport, camera, lighting, interaction rendering and photo output |
| **Atelier** | Custom material samples, finish library, saved appearance options and client comparisons |
| **Casework** | Cabinet panel, door, worktop, hardware and crown construction |
| **Site** | Level datums, typed components, unit conversion, openings and framing |
| **Enclosure** | Rectilinear room extraction, net area and clear-perimeter calculations |
| **Clearance** | Broad-phase pruning and occupied-volume interference checks |
| **Ledger** | Quantity schedules, user rates, allowances and CSV export |
| **CutPlan** | Linear-stock allocation and sheet nesting |
| **Linework** | ProCore projections, occlusion, intersection edges and section contours |
| **Welcome** | Native dark startup window, recent files, separate Examples gallery, recovery and Skyline handoff |
| **Template Chooser** | Project type selection, workspace defaults and editable starting geometry |
| **Live Plan** | Split 2D and 3D editor, shared placement decisions and speculative ProCore evaluation |
| **Bluebook** | Sheet geometry, scale, title blocks, linked marks, drawing workspace, PDF, PNG and DXF |
| **Tally** | Drawing measurements, counted symbols, per-sheet cost schedules and conversion to model assemblies |
| **Tracing** | Calibrated raster or vector plan references stored in the model |
| **Portico** | Candidate door gaps and user-approved wall runs |
| **Ridge** | Pitched panel solids, roof fit and triangular infill |
| **Vista** | Matched cladding, window panes and swinging door leaves |
| **Grove** | Planting rows, coverage and grade-aware placement |
| **Arbor** | Rotational planting envelopes and separate procedural presentation foliage |
| **Contour** | Terrain B-Rep construction, spot grids, contour lines and signed earthwork integration |
| **FixtureKit** | Furniture and pergola part generation |
| **Traverse** | Eye-level camera, movement constraints, map, route search and saved viewpoints |
| **Promenade** | Ordered tour stops, visibility checks, path timing and interactive playback |
| **Reel** | Local H.264 export with optional cost and viewpoint captions |
| **FinishComparison** | Per-application rates, decimal line extension and unpriced-change policy |
| **SwatchForecast** | Hypothetical finish substitutions with cached unaffected totals |
| **Radiance** | Progressive ray transport, denoising, exposure, idle refinement and still export |
| **Skyline** | Instanced city, animated camera, blueprint and photographic logo reveal |
| **Exchange** | Explicitly scoped CAD and mesh interchange |
| **Keystone** | IFC4 spatial hierarchy, exact solid representations, openings, finish assignments and net quantities |
| **Selections** | Paired render and finish schedules with optional price disclosure |
| **Field Guide** | Native help, shortcuts, bundled DXF and sample project actions |
| **Bench** | Reference examples, regressions, generated tests and hardware timings |

These are engineering names. No patent status is asserted.

## Flow of an edit

1. Studio proposes an immutable recipe revision. Validate version, ranges, finite values, identifiers and back-references before evaluation. Material and visibility changes should not force new solids.
2. A bounded worker coordinates regeneration away from the main actor. Bridge only borrows input memory during each synchronous call. The kernel owns its allocations. Cancellation is cooperative and the UI rejects obsolete revisions even if cancellation races publication.
3. Relay checks upstream changes before reusing geometry. Evaluate independent branches in bounded batches. Gauge solves explicit driving dimensions. Forge uses proven construction families and Loop checks the resulting boundary. Coincidence and tangency require explicit policy.
4. Facet produces display triangles and identifiable edges, separate from the definition. The viewer uploads changed bodies to shared Metal storage. Editing and interaction must not require saving or parsing display geometry.
5. Publish a complete successful revision and record undo. Persistence stores the recipe, never a cached tessellation. On recovery, revalidate before displaying or exporting a solid.

## Build sequence

- Validate Datum, Spline, Gauge and profile mathematics with analytic and adversarial cases.
- Build and test Loop, Forge and Facet before exposing a C ABI. Prioritize general simple polygon prisms, compatible-section lofts and sweeps, exact orthogonal CSG and analytically specified rotational surfaces and edge treatments. Reject unsupported operands.
- Integrate Relay and Bridge, exercise lifetime and cancellation across threads, then connect Folio and Exchange. Keep architecture-specific acceleration behind benchmarks.
- Build ProVision and Studio, followed by PlanLift. Plans are reviewed at a specified scale with explicit height and wall interpretation. Preserve uncertainty when the source lacks elevations.
- Validate Debug and Release, rendering and UI workflows, profile on the available M1, review numerical and performance risks and document actual capabilities separately from this design.

## Construction contracts

Datum's fast orientation filter bounds the uncertainty of the determinant. Ambiguous cases expand the input differences, multiply with an FMA residual and sum nonoverlapping terms. Profile checks every non-neighboring edge pair, rejects contacts or insufficient separation and normalizes winding. Loft validates the smallest world-space section scale and actual station spacing. Every intermediate section is a positive similarity of one simple profile in a distinct Z plane.

Loop stores contiguous doubles, a 16-byte half-edge record and indexed face loops. A half-edge has origin, twin, next and face. Builder validates vertex references, incidence, opposed edge directions and a single circular link around each vertex. Face normals and enclosed volume use translated coordinates and compensated sums. Construction functions cross-check signed volume using independent formulas or occupied-cell sums. For revolutions, integration uses the first moment of the meridian polygon. Rounded prisms retain line and circular-arc segments implicitly in their dimensions and radius. A cylinder cut stores its actual radius and end planes.

Orthogonal CSG uses a partition from the input coordinate breakpoints. An integer range denotes every half-open cell inside a stock interval. Exposed faces use a shared lattice. This construction avoids raster resolution, rounding inside/outside tests and nonconforming T-junctions. It deliberately refuses almost-coincident distinct breakpoints. Coplanar patches are grouped for display and measurement. Physical edges skip interior subdivision vertices. Coaxial Booleans use a radial partition for stepped profiles and a directed arrangement for general polygonal meridians.

Gauge assembles a symmetric damped normal matrix directly from sparse analytic gradients. macOS uses Accelerate's LAPACK positive-definite solve. Accepted iterations lower the residual objective. Angular equations also have a direct tolerance. Rust code checks the result and a failed solve aborts the transaction.

## ProCore Boolean and spline paths

[Forge](../ProCore/src/forge.rs) selects a construction family for each pair of immutable solids. A failed operation returns an error. An independent proof of containment or separation can resolve a pair without computing an intersection curve. Geometry construction never consumes display triangles.

| System | Representation and checks |
| --- | --- |
| [Trim](../ProCore/src/trim.rs) | Splits directed line segments and quadrant arcs at shared vertices. Classifies material on both sides, evaluates the Boolean truth table and traces oriented contours. |
| [Strata](../ProCore/src/strata.rs) | Shares the XY arrangement across height intervals. Changes of occupancy produce planar faces with explicit inner loops. Green's theorem gives section area. Boundary flux cross-checks the volume integrated across intervals. Opposed twins, vertex fans and connected shells are checked. Adjacent patches on the same support share a face measurement. |
| [Lathe](../ProCore/src/lathe.rs) | Keeps the origin, unit axis and signed meridian contours. Surface area uses frustum slant length. Signed first moments give volume. A common radial subdivision preserves matching rims across the wires. |
| [Polyclip](../ProCore/src/polyclip.rs) | Clips convex planar faces against half-spaces, assigns coincident patches to one operand and splits T-junctions before half-edge validation. |
| [Ports](../ProCore/src/port.rs) | Clips a circular tool by two supporting planes. Support extents of each ellipse verify clearance on the remaining planes. Integrating the affine end heights over the disk gives the volume. |
| [Crossing](../ProCore/src/crossing.rs) | Uses the common perpendicular and the two cylinder axes as an oblique coordinate system. Four square-root branches define the shared seams. A sine-squared change of variable regularizes endpoint singularities for adaptive integration. Facet samples matching branch stations on both surfaces. |
| [Shells](../ProCore/src/shells.rs) | Tests disjoint bounds or containment in supporting half-spaces. Keeps signed definitions for separate components and voids. Reverses the winding and normals of each negative component during tessellation. |
| [Rigid](../ProCore/src/rigid.rs) | Applies an axis-angle frame about the world origin, then translation. Rebuilds planar incidence and spindle axes or retains analytic local geometry with a composed frame. |
| [Blend](../ProCore/src/blend.rs) | Computes setback distances and tangent arcs for selected prism corners. The all-edge algorithm intersects inward offset planes and restores a ball of the chosen radius. Edge dihedral angles and vertex solid angles determine cylinder and spherical patch areas. The parallel-body formula gives volume. |
| [Flow](../ProCore/src/blend.rs) | Sweeps tangent arcs on prism edges using constant, linear or cubic Bernstein radius laws. The full control envelope bounds each setback. Surface derivatives include axial motion of the arc center and the change in radius. |
| [Mantle](../ProCore/src/mantle.rs) | Uses the Trim arrangement for oriented lines and circular arcs in UV space. Ordered support indices replace scalar heights in Strata. Each ruled wall and trimmed cap retains its analytic support. A per-span Bernstein test checks that the shared projection is injective. |
| [Isoline](../ProCore/src/isoline.rs) | Isolates transverse curves on rational patches, including closed interior loops and intersections exiting through adjacent sides. Signed scalar spline fields can trim a pair of ordered supports using the same solver. |
| [Orbit](../ProCore/src/lathe.rs) | Extends the meridian arrangement to circular arcs. Integrating 2πr along the profile gives area and integrating πr² against axial displacement gives signed volume. The axis of a pair of spheres passes through their centers. Circular fillets on turned parts produce toroidal patches. |
| [Lamina](../ProCore/src/lamina.rs) | Stores original or refined rational supports, a Boolean truth table, implicit seam brackets and signed material intervals. Degree elevation and knot insertion operate in homogeneous coordinates. Control-hull checks and sign variation isolate a transverse root over an entire strip. Safeguarded Newton iteration solves each section. |
| [Oculus](../ProCore/src/lamina.rs) | Maps the physical rim angle of a through-cylinder into the UV domain by inverting the ordered XY projection. The same position defines both sides of the seam. Polar integration gives removed volume and surface area. |
| [Spline](../ProCore/src/spline.rs) | Homogeneous de Boor evaluation provides first derivatives and Bézier control nets per knot span. Positive rational weights permit convex-hull subdivision and plane-root isolation by sign variation. The curve-plane query returns ordered parameters and points or an error for unresolved contact. |

Lamina evaluates the vertical order of the supports between isolated intersections. Each crossing changes the active material mask. The resulting regions may include separated layers. Adjacent regions must agree on each seam or close at a common upper and lower surface. The solver tries both parameter directions and rejects ambiguous ordering. Paired four- and eight-point Gauss rules integrate the height difference times projected Jacobian, the surface area elements, side areas and edge lengths. Computation stops on cancellation or exhausted work budgets.

Flow accepts four positive radius controls per selected edge. The first and last set the endpoint radii. The two interior controls determine the shape of the radius law. Reversing the edge and the control order preserves the solid. The section integral has degree at most six in axial position. Paired Gauss rules integrate volume, surface area and rail length before meshing. The control net's second differences bound the axial subdivision error.

Mantle uses even-odd nesting for the input loops. Circular arcs split at quadrant extrema, preserving the original support circle. The straight-edge path integrates signed triangles divided at internal knot lines. For curved boundaries Green’s theorem converts face area and vertical flux to integrals along the actual parameter curves. Wall flux vanishes because the rulings are vertical. `Solid::trim_faces` returns oriented `boundaries` with support indices. The `loops` field contains only their split vertices. `Solid::nurbs_support` returns the corresponding surface.

When a pair of graph surfaces cannot be separated into full-width strips, Isoline restricts their homogeneous height difference to knot cells. A strict sign on the Bernstein coefficients excludes a crossing. For a crossing cell the solver checks edge sign variations, a strictly monotone partial derivative and exactly two transverse endpoints. Adjacent cells share a boundary root. The directed curves are joined into cycles, and a safeguarded root solve evaluates points and derivatives inside each bracket. `Solid::seam_paths` reports edge counts by region and loop. `Solid::seam_point` evaluates a specified edge at a parameter between zero and one, returning UV and both material heights in 3D. For an implicit trim, the positive side of a scalar spline field defines the retained region.

Facet samples each boundary consistently on incident faces. It refines shared interior edges in matching pairs and changes interior diagonals to improve triangle quality while preserving fixed trim edges. Orientation and closure are checked at display precision. Mesh quality does not change the source curves or the measured volume.

Rust callers create graph solids with `Solid::under_surface` and apply `Solid::combine`. The `nurbs_sections` query returns the strip intervals and indices for `nurbs_support`. The `swapped` flag indicates a section at fixed V. For a closed cylindrical trim, `nurbs_bore_rim` gives the roof parameters and world position at a physical angle. These queries operate on the local Lamina or Oculus result. An outer rigid placement retains its own frame.

Relay tracks source features separately from binary operations. The existing v1 [C feature layout](../ProCore/include/ProCore.h) accepts the following additional recipes. Kinds 9–11 continue to submit Boolean requests. The kind 4 definition descriptor reports the shell count for extended analytic geometry without exposing an incompatible interchange representation.

| Feature kind | Operation | Rust entry point |
| --- | --- | --- |
| 21 | Oriented cylinder | `Solid::cylinder_along` |
| 22 | Axis-angle rigid motion | `Solid::transformed` |
| 23 | Selected parallel prism edges | `Solid::fillet_edges` |
| 24 | Graph surface closed to a planar datum | `Solid::under_surface` |
| 25 | All-edge rolling-ball fillet | `Solid::fillet_all` |
| 26 | Sphere | `Solid::sphere` |
| 27 | Selected circular rim fillets | `Solid::fillet_rims` |
| 28 | Linear variable-radius fillets | `Solid::fillet_variable` |
| 29 | Rounded prism corners and end rolls | `Solid::fillet_corners` |
| 30 | Polygon-trimmed rational support pair | `Solid::trimmed_nurbs` |
| 31 | Cubic variable-radius fillets | `Solid::fillet_cubic` |
| 32 | Line and circular-arc trim networks | `Solid::curved_nurbs` |
| 33 | Signed spline-field trim | `Solid::implicit_nurbs` |

For extended shapes, Facet checks edge pairing again after conversion to body-relative float coordinates. Each undirected edge must occur exactly twice with opposite directions. This catches cracks and collapsed seams. It does not establish global freedom from self-intersections. See [engineering limits](Limits.md) for supported combinations and rejection criteria.

## PlanLift import and rendering

[DXF](../ProCAD/Exchange/DXF.swift) resolves model-space occurrences separately from block definitions. Each nested transform includes the insertion offset, block origin, rotation and XY scales. Inherited layer zero is resolved at the occurrence. Duplicate same-layer segments are removed independent of direction. Cycles and excessive expansion fail before creating a project.

[PlanLift](../ProCAD/Exchange/PlanLift.swift) chooses scan polarity and threshold from the grayscale histogram. Detection operates on a separate buffer for reversed drawings, retaining the original for reference registration. Approved paths become editable wall features at the confirmed scale. If requested, the registered tracing and floor sheet share the same level and transform. Opening a reference alone intentionally creates a drawing without solids.

On a Metal-capable Mac, `Scripts/test-plan-import.sh` runs the focused plan tests using the Rust test archive and a Swift test entry point. It checks DXF placement, PDF and PNG registration, walkthrough collision, reference visibility and offscreen ProVision output. A slab-only image is compared with the same scene showing the walls, using the same camera. No application launch is required.

## Ownership and synchronization

The [C header](../ProCore/include/ProCore.h) is the contract. Opaque handles are move-only by convention at the ABI. Swift reference types enforce one release per allocation. Only correctly aligned, initialized caller buffers of the stated length may cross the boundary. A count cannot prove a pointer is live. The caller is responsible for those lifetimes.

| Value | Validity | Release |
| --- | --- | --- |
| PCRequest and feature, point, rule or mask spans | Until the synchronous call returns. Scoped threads finish before return. | Caller retains ownership. |
| PCCancel | Atomic cancellation is safe across threads while the token is live. Use a fresh token per request. | pc_cancel_free after all borrowers finish. |
| PCScene | Immutable. Several readers or new evaluations may borrow one prior scene. A new result owns all shared body references independently. | pc_scene_free once per successful result. |
| PCView and nested PCBody, PCMesh and element pointers | Only during the lifetime of the owning scene. New results cannot extend a previously borrowed view's lifetime. | Borrowed. No separate release. |
| PCBytes | Rust-owned export allocation. Swift Data adopts the original byte count and address. | pc_bytes_free from the Data deallocator. |
| PCClashView, PCScan, PCProfile and PCRoomSet | Owning aggregate with nested immutable spans. Swift copies the small report data while the owner is live. | Matching pc_clashes_free, pc_scan_free, pc_profile_free or pc_rooms_free. |
| PCDrawing | Rust projection arena with contiguous path and point arrays. Swift Linework retains this read-only allocation independent of the scene until the last consumer exits. | pc_project_free at Linework deinitialization. |
| PCGrade | Small value-type summary and a borrowed segment array. Swift copies the lines once before releasing the report. | pc_grade_free. |
| PCTrace | Rust borrows up to 256 points synchronously. A successful result has value semantics. | Caller owns the output slot. There is no handle or array to release. |
| PCDefinitions | The descriptors are Rust-owned. Their vertices, half-edges, planar faces and radius-height profiles borrow PCScene. Retain the scene until the end of serialization. | pc_definitions_free consumes the array once. |

Rust wraps fallible ABI entry points with panic containment. Bad parameters return a bounded status and a feature index where available. Allocation failures outside resource limits or invalid pointers from a foreign caller are outside this guarantee. The geometry graph and input decoders use no external Rust packages.

Each document owns a serial Swift regeneration actor. Relay references prior results by stable feature ID, full geometry input equality and unchanged ordered parents. Each dependency level uses up to four scoped workers. Small levels avoid thread startup. Cancellation uses an atomic flag and a Swift revision number. Results are never published piecemeal. The undo manager retains complete, shared revisions with a size-dependent history depth. Swift's copy-on-write document snapshot is captured before AppKit unblocks user interaction. A serialized utility queue writes independent recovery copies.

The [AppKit concurrent reading contract](https://developer.apple.com/documentation/appkit/nsdocument/canconcurrentlyreaddocuments%28oftype%3A%29?language=objc) allows file opening to construct a document on the read queue. [FolioBridge](../ProCAD/FolioBridge.h) isolates that constructor from UI initialization. The Swift subclass creates locks and value storage only. Background decoding and ProCore validation produce an immutable pending revision. Only the main actor creates a Studio, installs the snapshot or touches the undo manager. AppKit's [untitled-document callback](https://developer.apple.com/documentation/appkit/nsapplicationdelegate) opens the dark welcome window when the user launches without a file. Direct file launches create the requested document. The welcome window uses a separate Studio for Skyline playback and holds no model, autosave or undo state.

A top-level Studio edit opens and immediately closes its own undo group. A caller's existing group and the system's undo and redo groups are preserved. A price edit followed by a coordinate edit can therefore be undone independently, even when both complete within one event.

## Rendering and memory

ProVision compiles its bundled Metal source with the macOS runtime. Compilation runs outside the interaction path and requires no external Metal command-line component. Separate immutable scene inputs feed a live MTKView, the material preview actor and isolated photo exports. Coordinates are rebased in double precision, then uploaded in compact packed layouts. Shared Metal buffers receive a single upload per active body generation and detail tier. The scene owner remains alive through upload. Command buffers retain their resources after submission.

Camera gestures publish a temporary pose to the viewport and overlays. Only the settled pose reaches the full workspace. During motion, the renderer switches eligible curved bodies to the coarse derivative and omits the contact pass. Restoring a still view requests the fine derivative. Frames are requested on demand. A visibility or generation change evicts superseded GPU entries. A Dispatch memory-pressure source purges transient mesh buffers, textures and shadow/depth maps.

A cached depth pass provides directional shadows. A second, half-resolution depth pass estimates contact shading. A section pass projects above-plane triangles to the cut plane, accumulates signed crossings in stencil, then shades nonzero coverage. Neither the depth buffer nor stencil is an exported solid. Studio and offscreen renders share the same projection, material and lighting code.

## Project creation

[Template Chooser](../ProCAD/Launch/TemplateChooser.swift) owns one transient dark AppKit window. Opening it hides Welcome, if present. Cancel restores that window and leaves existing documents untouched. [ProjectTemplate](../ProCAD/Model/ProjectTemplate.swift) builds a fresh recipe with independent IDs for every new project. On creation, ProDocument takes over window management and Studio evaluates the recipe through the regular regeneration path. The optional template identifier preserves a specialized starting workspace even when the document is empty. Existing documents without the identifier retain category-based workspace selection.

## Live plan editing

The [drawing session](../ProCAD/Drafting/DraftingSession.swift) uses a fixed canvas transform during placement. The printable view computes its own scale and title block. [Live Plan](../ProCAD/Drafting/LivePlan.swift) uses the same placement functions to construct a temporary preview and commit a document edit. It evaluates a single pending candidate at a time, replacing queued pointer requests. A generation and document revision guard each publication. Cancellation clears pending state when a tool is dismissed. The Metal canvas subscribes directly to preview changes. Only committed scenes reach the drawing projection, undo history, saved document, exports and cost calculations.

A wall-mounted door or pane references a host ID and opening UUID. When either the placement or wall changes, the next candidate regenerates the fitted part, keeping its material and stable ID. Host deletion removes dependent fittings. The document reader rejects orphaned or duplicate mount records and discrepancies in placement or size. Existing independent glazing remains independent. Furniture placed in plan carries an assembly flag for whole-object operations in the drawing editor.

## Projection and grading

Linework transforms the original planar faces in binary64. It clips to the retained side of a section plane, decomposes nonconvex faces, and orders section crossings between successive breakpoints. Parity forms cap trapezoids, including voids. The camera convention for a floor plan samples immediately below the chosen height. A projected bounding hierarchy prunes possible occluders. Convex half-plane splitting removes nearer regions. Edge clipping combines convex footprint and affine depth tests. Intersecting nonparallel faces can contribute a crease, which also goes through the edge visibility pass. Equal-depth fills use stable cut and body priority. Curved details use the fine chordal representation and are identified on the drawing. The result exists for presentation only.

The Bluebook inspector modifies sheet intent in the same undo history as the geometry. An attachment keeps a stable reference to a host and its endpoint, corner or opening. Changing an annotation never changes a kernel node. A missing reference stops publication. The canvas and exporter share a positive-Y paper transform and renderer. Model-space linework is exported separately from the title block.

Tally stores a trace type and 2D coordinates. ProCore remeasures the original points on decoding and point edits. Length uses compensated summation. Area shares the profile preflight used by extrusion. The region label uses the incenter of an interior triangle. The takeoff can create an independent assembly through the same evaluation and undo path as a manual edit. A saved group ID links back to the resulting assembly. Existing members prevent unintended repeat conversion. Manual estimates stay separate from automated takeoffs.

Contour stores existing and proposed height pairs on one rectangular grid. The southwest to northeast diagonal defines both surfaces. Each triangle has a unique XY interior and an affine Z. Solid construction pairs the top triangles with a common bottom plane and perimeter faces. A separate sum of triangle footprint times mean height checks boundary volume. Integrating the positive and negative portions of the linear height difference separately prevents cut and fill from canceling on a mixed cell. Contours use a half-open edge test and deduplicate shared segments.

## Client presentation

Traverse sweeps a clearance region through oriented rectangles representing walls, gaps and obstructions. A bounded grid planner with expanded obstacle bins finds routes. Straight segments are checked again before travel. Promenade eases movement between saved views and turns at clear corners. A matched movie repeats one trajectory with identical visible geometry. Reel draws into shared Core Video surfaces backed by Metal. Encoder backpressure, cancellation and temporary output files bound resource use and protect an older destination.

Radiance builds a triangle acceleration structure when the ordered list of visible body generations changes. A scene-relative Float conversion is checked for triangle collapse. A camera or finish change reuses the accelerator. The integrator samples sun, environment, downward sources, specular and diffuse bounces and glass interfaces. It accumulates linear radiance before filtering with first-surface normals, depth, material identity and albedo. The UI issues a fresh revision on changes, cancels obsolete passes and rejects delayed previews. Large films release their attachments after success, error or cancellation. Skyline has separate resources and never participates in model regeneration.

## References for contributors

- [Swift model definitions](../ProCAD/Model/Recipe.swift), [regeneration and undo](../ProCAD/Workspace/Studio.swift), [document lifetime](../ProCAD/ProCADApp.swift)
- [ProCore construction](../ProCore/src/forge.rs), [topology](../ProCore/src/boundary.rs), [CSG](../ProCore/src/ortho.rs), [mesh derivatives](../ProCore/src/facet.rs)
- [Bridge implementation](../ProCore/src/bridge.rs), [Swift ownership](../ProCAD/Model/ProCore.swift), [Metal pipeline](../ProCAD/ProVision/Renderer.swift)
- [Limits](Limits.md), [benchmarks](Performance.md) and [repeatable validation](../Scripts/check.sh)
