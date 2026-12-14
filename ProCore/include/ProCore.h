#ifndef PROCORE_H
#define PROCORE_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

// ProCore Bridge v1. Every non-null handle returned by a create/evaluate
// function owns one allocation and must be released exactly once. Views and
// nested pointers are immutable borrows until their scene is released.
// Input arrays are borrowed only for the duration of the synchronous call.
// Read-only scene access and independent evaluations may run concurrently.
// Cancellation is the only concurrent mutation. Do not free handles in use.
typedef struct PCScene PCScene;
typedef struct PCCancel PCCancel;
typedef struct { double x, y; } PCPoint;
typedef struct { double x, y, z; } PCVector;
typedef struct {
    uint32_t kind, a, b, c, d;
    double value;
} PCRule;
// kind 0 block, 1 cylinder, 2 fillet, 3 chamfer, 4 shell,
// 5 extrude, 6 revolve, 7 loft, 8 sweep, 9 union, 10 cut, 11 intersect.
// 12 wall: point pairs (start, sill), (width, height) in local XZ.
// 13 I-section along local X: parameter is web thickness and shift.x is flange thickness.
// 14 stepped crown molding along X, with its back at local +Y.
// 15 gable and 16 single pitch roofs: X ridge length, Y total run,
// Z rise and parameter vertical thickness. 17 solid triangular end.
// 18 tree and 19 shrub planting envelopes: size.x == size.y is spread.
// 20 terrain: shift counts columns and rows. Point pairs are existing
// and proposed vertical offsets from the placement, ordered X then Y.
// Parameter 0 or 1 selects existing or proposed. Z size is base depth.
// 21 oriented cylinder: local axis = (shift.x, shift.y, size.y),
// radius = size.x, height = size.z, bore radius = parameter.
// 22 rigid transform: left = source ID, size = rotation axis, angle in radians,
// origin = translation after rotation around world zero. Scale must be 1.
// 23 selected fillets. left = source ID. Four points per world-space edge,
// (start.x,start.y), (start.z,end.x), (end.y,end.z), (radius,0).
// 24 NURBS solid. size.xy = degrees, shift = control counts in U,V.
// parameter = base Z. Supply U knots then V knots as (value,0), then
// two points per control (x,y), (z,weight) in U-fast row order.
// 25 all-edge rolling fillet. left = source ID, parameter = radius.
// Kinds 23 through 25 use identity placement, no rules and no right operand.
// 26 sphere with center = origin and radius = size.x before scale.
// 27 rim fillet. left = revolution ID, identity placement, no right operand.
// Two points per rim (radius, axial station), (fillet radius,0) in the
// source meridian after scaling. The station is relative to its base.
// 28 linear variable blend. Same as 23, final point = (start radius,end radius).
// 29 prism corner and end rolls. Same as 23, parameter = common end radius.
// 30 trimmed pair of rational patches. size.xy = U,V degrees.
// shift=(0,0) for Bezier, otherwise supply control counts in shift.xy
// and prefix U knots then V knots as (value,0). Unit UV domains.
// Each U-fast control triple is (x,y),(lower Z,upper Z),(weight,0).
// Then one or more loops: (count,0) followed by count (u,v) pairs.
// Loops close implicitly, nesting alternates material and void.
// 28–30 require identity placement, no rules and no right operand.
// 31 cubic radius law. Same endpoint triple as 23 followed by
// (r0,r1),(r2,r3) in Bernstein order, from edge start to end.
// 32 curved trims. Same controls and knots as 30. Each (edgeCount,0)
// is followed by triples (u,v),(centerU,centerV),(type,0). Each edge
// ends at the next start. Type 0 is a line with zero center, +1 and -1
// are CCW and CW arcs. A one-arc loop describes a full circle.
// 33 implicit trim. Same controls and knots as 30. Replace the loop
// list by one (signed scalar,0) per U-fast control. Keep the positive region.
// 31–33 require identity placement, no right operand or rules.
// All recipe values are millimeters except angle (radians) and ratios.
typedef struct {
    uint64_t id, left, right;
    PCVector origin, size;
    double angle, scale, parameter;
    PCPoint shift;
    uint32_t kind, pointStart, pointCount, ruleStart, ruleCount;
} PCFeature;
typedef struct {
    const PCFeature *features;
    const PCPoint *points;
    const PCRule *rules;
    uint32_t featureCount, pointCount, ruleCount, workers;
} PCRequest;
typedef struct { uint32_t node; char message[256]; } PCError;
typedef struct { float position[3], normal[3]; uint32_t face; } PCVertex;
typedef struct { float position[3]; uint32_t edge; } PCGuide;
typedef struct { PCVector normal; double area; } PCFace;
typedef struct { PCVector a, b; double length; } PCEdge;
typedef struct {
    const PCVertex *vertices;
    const uint32_t *indices;
    const PCGuide *lines;
    uint32_t vertexCount, indexCount, lineCount;
} PCMesh;
typedef struct {
    uint64_t id, generation;
    PCVector minPoint, maxPoint, origin;
    double area, volume, residual;
    PCMesh fine, draft;
    const PCFace *faces;
    const PCEdge *edges;
    const PCVector *corners;
    const PCPoint *solved;
    uint32_t faceCount, edgeCount, cornerCount, solvedCount;
    uint32_t orthogonal, rotational, planar;
} PCBody;
typedef struct {
    const PCBody *bodies;
    uint32_t count, rebuilt;
    uint64_t bytes;
} PCView;
typedef struct {
    PCVector origin, direction;
    double radius, maxZ;
    uint32_t filter; // 0 body, 1 face, 2 edge, 3 vertex
} PCRay;
typedef struct { PCVector position; uint32_t body, element; } PCHit;

uint32_t pc_abi_version(void);
PCCancel *pc_cancel_create(void);
void pc_cancel_request(const PCCancel *);
void pc_cancel_free(PCCancel *);
PCScene *pc_evaluate(const PCRequest *, const PCScene *prior, const PCCancel *, PCError *);
void pc_scene_free(PCScene *);
PCView pc_view(const PCScene *);
bool pc_pick(const PCScene *, PCRay ray, const uint8_t *visible, uint32_t count, PCHit *hit);

// PCBytes owns its contiguous export allocation. Release the unchanged pair once.
typedef struct { uint8_t *data; size_t length; } PCBytes;
PCBytes pc_export(const PCScene *, uint32_t kind, double chordTolerance, const uint8_t *mask, uint32_t count, PCError *);
void pc_bytes_free(PCBytes);

// Report pointers belong to owner. Pass the original view once to free it.
typedef struct { uint32_t left, right; double volume; } PCClash;
typedef struct {
    void *owner;
    const PCClash *pairs;
    const uint32_t *excluded;
    uint32_t pairCount, excludedCount, checked, unresolved;
} PCClashView;
PCClashView pc_clashes(const PCScene *, const uint8_t *mask, uint32_t count, const PCCancel *, PCError *);
void pc_clashes_free(PCClashView);

// Linework. Sides are top, front, right, rear, left and bottom (0...5).
// Retain projected depths <= limit. Use 2e9 to disable sectioning.
// Paths reference contiguous slices in points. Kind 0 and 2 are convex
// surface and cut fills. Kind 1 and 3 are visible and cut line segments.
// Borrow both arrays until the owning PCDrawing is released exactly once.
typedef struct { uint32_t body, kind, first, count; double light; } PCPath;
typedef struct {
    void *owner;
    const PCPath *paths;
    const PCPoint *points;
    uint32_t pathCount, pointCount, curved;
} PCDrawing;
PCDrawing pc_project(const PCScene *, const uint8_t *mask, uint32_t count, uint32_t side, double limit, const PCCancel *, PCError *);
void pc_project_free(PCDrawing);

// Tally. kind 0 = open measured run, 1 = implicit closed simple area,
// 2 = count of distinct stations. 1–256 borrowed vertices. Distances
// are in mm, areas in mm². The caller's output is changed only on success.
typedef struct { double length, area; PCPoint label; } PCTrace;
bool pc_trace(const PCPoint *points, uint32_t count, uint32_t kind, PCTrace *out, PCError *);

// Grade study. Dimensions mm, areas mm2, volumes mm3, maximumGrade rise/run.
// Contours are borrowed until pc_grade_free consumes the entire result.
typedef struct { PCPoint a, b; double elevation; } PCContour;
typedef struct { double footprint, area, cut, fill, low, high, maximumGrade; } PCGradeStats;
typedef struct { void *owner; const PCContour *contours; size_t count; PCGradeStats stats; } PCGrade;
PCGrade pc_grade(const PCScene *, uint32_t bodyIndex, double interval, const PCCancel *, PCError *);
void pc_grade_free(PCGrade);

// Keystone borrows exact definitions for IFC. The array of descriptors
// belongs to PCDefinitions. The arrays inside each descriptor are READ ONLY
// and belong to PCScene. Retain the scene through pc_definitions_free.
typedef struct { uint32_t start, twin, next, face; } PCHalfEdge;
typedef struct { uint32_t first, count; PCVector normal; double area; } PCLoop;
typedef struct {
    uint32_t kind, shellCount, vertexCount, edgeCount, faceCount, profileCount;
    const PCVector *vertices;
    const PCHalfEdge *edges;
    const PCLoop *faces;
    const PCPoint *profile;
    PCVector origin, size;
    double angle, radius;
} PCDefinition;
// kind 0 planar B-Rep, 1 full revolution, 2 rounded prism,
// 3 bored box (body bounds define the stock, origin and size.z the bore),
// 4 extended analytic solid without a v1 IFC descriptor. All spans empty.
typedef struct { const PCDefinition *items; size_t count; } PCDefinitions;
PCDefinitions pc_definitions(const PCScene *, PCError *);
void pc_definitions_free(PCDefinitions);

// Packed, top-to-bottom, 8-bit grayscale. Result coordinates are Y up.
typedef struct { double ax, ay, bx, by; } PCSegment;
typedef struct { PCSegment *segments; size_t count; } PCScan;
PCScan pc_scan(const uint8_t *pixels, uint32_t width, uint32_t height, uint8_t threshold, PCError *);
void pc_scan_free(PCScan);

// One closed vertical prism, read as an editable profile. Release once.
typedef struct { PCPoint *points; size_t count; double z, height; } PCProfile;
PCProfile pc_read_prism(const uint8_t *data, uint32_t size, uint32_t kind, PCError *);
void pc_profile_free(PCProfile);

// Room outlines are borrowed from the room set. Release the set once.
typedef struct { double area, perimeter; PCPoint center; const PCPoint *points; size_t count; } PCRoom;
typedef struct { void *owner; const PCRoom *views; size_t count; } PCRoomSet;
PCRoomSet pc_rooms(const PCScene *, const uint8_t *mask, uint32_t count, PCError *);
void pc_rooms_free(PCRoomSet);
#ifdef __cplusplus
}
#endif
#endif

