//! Bridge. See include/ProCore.h for ownership, threading and array contracts.
//! Raw pointers are restricted to this module and the Accelerate call in Gauge.
use crate::{
    Error, Result,
    datum::*,
    facet::*,
    forge::Boolean,
    gauge::{Kind, Rule},
    relay::*,
    require,
    spatial::*,
};
use std::{
    ffi::c_char,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr, slice,
    sync::atomic::{AtomicBool, Ordering},
};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct InputRule {
    kind: u32,
    a: u32,
    b: u32,
    c: u32,
    d: u32,
    value: f64,
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct Feature {
    id: u64,
    left: u64,
    right: u64,
    origin: V3,
    size: V3,
    angle: f64,
    scale: f64,
    parameter: f64,
    shift: V2,
    kind: u32,
    point_start: u32,
    point_count: u32,
    rule_start: u32,
    rule_count: u32,
}
#[repr(C)]
pub struct Request {
    features: *const Feature,
    points: *const V2,
    rules: *const InputRule,
    feature_count: u32,
    point_count: u32,
    rule_count: u32,
    workers: u32,
}
#[repr(C)]
pub struct Failure {
    node: u32,
    message: [c_char; 256],
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Span {
    vertices: *const Vertex,
    indices: *const u32,
    lines: *const Guide,
    vertex_count: u32,
    index_count: u32,
    line_count: u32,
}
impl From<&Mesh> for Span {
    fn from(m: &Mesh) -> Self {
        Self {
            vertices: m.vertices.as_ptr(),
            indices: m.indices.as_ptr(),
            lines: m.lines.as_ptr(),
            vertex_count: m.vertices.len() as u32,
            index_count: m.indices.len() as u32,
            line_count: m.lines.len() as u32,
        }
    }
}
#[repr(C)]
pub struct BodyView {
    id: u64,
    generation: u64,
    lo: V3,
    hi: V3,
    origin: V3,
    area: f64,
    volume: f64,
    residual: f64,
    fine: Span,
    draft: Span,
    faces: *const FaceInfo,
    edges: *const EdgeInfo,
    corners: *const V3,
    solved: *const V2,
    face_count: u32,
    edge_count: u32,
    corner_count: u32,
    solved_count: u32,
    orthogonal: u32,
    rotational: u32,
    planar: u32,
}
#[repr(C)]
pub struct View {
    bodies: *const BodyView,
    count: u32,
    rebuilt: u32,
    bytes: u64,
}
#[repr(C)]
pub struct Query {
    origin: V3,
    direction: V3,
    radius: f64,
    max_z: f64,
    filter: u32,
}
#[repr(C)]
pub struct Selection {
    position: V3,
    body: u32,
    element: u32,
}

/// Owns every Arc backing the pointers in views. Neither collection changes
/// after construction. Only the Scene is accessed by scoped worker threads.
pub struct Handle {
    scene: Scene,
    views: Vec<BodyView>,
}
impl Handle {
    fn new(scene: Scene) -> Self {
        let views = scene
            .nodes
            .iter()
            .zip(&scene.bodies)
            .map(|(node, b)| {
                let m = &b.mesh;
                let bounds = b.solid.bounds();
                BodyView {
                    id: node.id,
                    generation: b.generation,
                    lo: bounds.lo,
                    hi: bounds.hi,
                    origin: m.origin,
                    area: b.solid.area(),
                    volume: b.solid.volume(),
                    residual: b.residual,
                    fine: m.into(),
                    draft: b.draft.as_ref().unwrap_or(m).into(),
                    faces: m.faces.as_ptr(),
                    edges: m.edges.as_ptr(),
                    corners: m.corners.as_ptr(),
                    solved: b.solved.as_ptr(),
                    face_count: m.faces.len() as u32,
                    edge_count: m.edges.len() as u32,
                    corner_count: m.corners.len() as u32,
                    solved_count: b.solved.len() as u32,
                    orthogonal: b.solid.is_orthogonal() as u32,
                    rotational: b.solid.rotational_csg() as u32,
                    planar: b.solid.planar().is_some() as u32,
                }
            })
            .collect();
        Self { scene, views }
    }
}

impl InputRule {
    fn decode(self) -> Result<Rule> {
        use Kind::*;
        let kinds = [
            X,
            Y,
            Horizontal,
            Vertical,
            Distance,
            Dx,
            Dy,
            Equal,
            Parallel,
            Perpendicular,
        ];
        let kind = *kinds
            .get(self.kind as usize)
            .ok_or(Error::new("Unknown constraint."))?;
        Ok(Rule {
            kind,
            indices: [self.a, self.b, self.c, self.d].map(|i| i as usize),
            value: self.value,
        })
    }
}
impl Feature {
    fn decode(self, points: &[V2], rules: &[InputRule]) -> Result<Node> {
        let pose = Placement {
            origin: self.origin,
            angle: self.angle,
            scale: self.scale,
        };
        let parameter = self.parameter;
        let size = self.size;
        let height = size.z;
        require(
            size.valid() && self.shift.valid() && valid(parameter),
            "Non-finite or out-of-range parameters.",
        )?;
        require(
            (5..=8).contains(&self.kind)
                || (matches!(self.kind, 12 | 20 | 23 | 24 | 27..=33) && self.rule_count == 0)
                || (self.point_count == 0 && self.rule_count == 0),
            "Unexpected sketch data.",
        )?;
        if matches!(self.kind, 21 | 22) {
            require(
                self.right == 0 && (self.kind == 22 || self.left == 0),
                "Unexpected feature reference.",
            )?;
        }
        let recipe = match self.kind {
            0 => Recipe::Block(size),
            1 => Recipe::Cylinder {
                radius: size.x,
                height,
                bore: parameter,
            },
            26 => {
                require(
                    self.left == 0 && self.right == 0,
                    "Unexpected sphere reference.",
                )?;
                Recipe::Sphere(size.x)
            }
            27 => {
                let start = self.point_start as usize;
                let data = points
                    .get(start..start + self.point_count as usize)
                    .ok_or(Error::new("Invalid rim span."))?;
                require(
                    self.left != 0
                        && self.right == 0
                        && !data.is_empty()
                        && data.len().is_multiple_of(2)
                        && data
                            .chunks_exact(2)
                            .all(|v| v[0].valid() && v[1].valid() && v[1].y == 0.),
                    "Invalid rim selection.",
                )?;
                Recipe::RimFillet {
                    source: self.left,
                    rims: data.chunks_exact(2).map(|v| (v[0], v[1].x)).collect(),
                }
            }
            25 => {
                require(
                    self.left != 0 && self.right == 0,
                    "Invalid rolling fillet reference.",
                )?;
                Recipe::Rolling {
                    source: self.left,
                    radius: parameter,
                }
            }
            31 => {
                let start = self.point_start as usize;
                let raw = points
                    .get(start..start + self.point_count as usize)
                    .ok_or(Error::new("Missing cubic controls."))?;
                require(
                    self.left != 0
                        && self.right == 0
                        && !raw.is_empty()
                        && raw.len().is_multiple_of(5)
                        && raw.iter().all(|v| v.valid()),
                    "Malformed cubic blend.",
                )?;
                Recipe::CubicFillet {
                    source: self.left,
                    edges: raw
                        .chunks_exact(5)
                        .map(|v| crate::blend::CubicBlend {
                            start: v[0].at(v[1].x),
                            end: V3::new(v[1].y, v[2].x, v[2].y),
                            radii: [v[3].x, v[3].y, v[4].x, v[4].y],
                        })
                        .collect(),
                }
            }
            30 | 32 | 33 => {
                use crate::spline::{Axis, Surface};
                let start = self.point_start as usize;
                let data = points
                    .get(start..start + self.point_count as usize)
                    .ok_or(Error::new("Missing trim data."))?;
                require(
                    self.left == 0
                        && self.right == 0
                        && data.iter().all(|v| v.valid())
                        && [size.x, size.y]
                            .iter()
                            .all(|v| (1.0..=8.).contains(v) && v.fract() == 0.),
                    "Invalid trim patch.",
                )?;
                let (du, dv) = (size.x as usize, size.y as usize);
                let (u, v, data) = if self.shift == V2::ZERO {
                    (Axis::bezier(du + 1)?, Axis::bezier(dv + 1)?, data)
                } else {
                    require(
                        [self.shift.x, self.shift.y]
                            .iter()
                            .all(|x| (2.0..=1024.).contains(x) && x.fract() == 0.),
                        "Expected integer NURBS control counts.",
                    )?;
                    let end_u = self.shift.x as usize + du + 1;
                    let end_v = end_u + self.shift.y as usize + dv + 1;
                    require(
                        data.len() > end_v && data[..end_v].iter().all(|k| k.y == 0.),
                        "Malformed trim knots.",
                    )?;
                    let axis = |d, p: &[V2]| Axis::new(d, p.iter().map(|q| q.x).collect());
                    (
                        axis(du, &data[..end_u])?,
                        axis(dv, &data[end_u..end_v])?,
                        &data[end_v..],
                    )
                };
                let nx = if self.shift == V2::ZERO {
                    du + 1
                } else {
                    self.shift.x as usize
                };
                let ny = if self.shift == V2::ZERO {
                    dv + 1
                } else {
                    self.shift.y as usize
                };
                let controls = 3 * nx * ny;
                require(data.len() > controls, "Missing trim loops.")?;
                let mut lower = Vec::new();
                let mut upper = Vec::new();
                let mut weights = Vec::new();
                for v in data[..controls].chunks_exact(3) {
                    require(v[2].y == 0., "Malformed trim control.")?;
                    lower.push(v[0].at(v[1].x));
                    upper.push(v[0].at(v[1].y));
                    weights.push(v[2].x);
                }
                if self.kind == 33 {
                    let field = &data[controls..];
                    require(
                        field.len() == nx * ny && field.iter().all(|p| p.y == 0.),
                        "Missing implicit coefficients.",
                    )?;
                    require(
                        pose == Placement::default(),
                        "Use identity placement for an implicit trim.",
                    )?;
                    return Ok(Node {
                        id: self.id,
                        pose,
                        recipe: Recipe::FieldTrim {
                            lower: Surface::new(u.clone(), v.clone(), &lower, &weights)?,
                            upper: Surface::new(u, v, &upper, &weights)?,
                            values: field.iter().map(|q| q.x).collect(),
                        },
                    });
                }
                let mut loops = Vec::new();
                let mut curves = Vec::new();
                let mut tail = &data[controls..];
                while let Some((&header, rest)) = tail.split_first() {
                    if self.kind == 32 {
                        use crate::spline::mantle::TrimEdge;
                        require(
                            header.y == 0.
                                && header.x.fract() == 0.
                                && header.x >= 1.
                                && 3. * header.x <= rest.len() as f64,
                            "Invalid curved trim count.",
                        )?;
                        let (items, more) = rest.split_at(3 * header.x as usize);
                        let mut path = Vec::new();
                        for (i, triple) in items.chunks_exact(3).enumerate() {
                            let start = triple[0];
                            let end = items[(i * 3 + 3) % items.len()];
                            let center = triple[1];
                            require(triple[2].y == 0., "Invalid trim code.")?;
                            path.push(match triple[2].x {
                                0. if center == V2::ZERO => TrimEdge::Line { start, end },
                                sign if sign.abs() == 1. => TrimEdge::Arc {
                                    start,
                                    end,
                                    center,
                                    ccw: sign > 0.,
                                },
                                _ => return Err(Error::new("Unknown trim curve type.")),
                            });
                        }
                        curves.push(path);
                        tail = more;
                        continue;
                    }
                    require(
                        header.y == 0.
                            && header.x.fract() == 0.
                            && header.x >= 3.
                            && header.x <= rest.len() as f64,
                        "Invalid trim loop length.",
                    )?;
                    let (points, more) = rest.split_at(header.x as usize);
                    loops.push(points.to_vec());
                    tail = more;
                }
                let sheet = |p: &[V3]| Surface::new(u.clone(), v.clone(), p, &weights);
                if self.kind == 32 {
                    Recipe::CurvedTrim {
                        lower: sheet(&lower)?,
                        upper: sheet(&upper)?,
                        loops: curves,
                    }
                } else {
                    Recipe::Trimmed {
                        lower: sheet(&lower)?,
                        upper: sheet(&upper)?,
                        loops,
                    }
                }
            }
            23 | 24 | 28 | 29 => {
                let start = self.point_start as usize;
                let data = points
                    .get(start..start + self.point_count as usize)
                    .ok_or(Error::new("Invalid surface or blend data."))?;
                require(
                    self.right == 0 && data.iter().all(|p| p.valid()),
                    "Invalid geometry feature data.",
                )?;
                if self.kind == 28 {
                    require(
                        self.left != 0 && !data.is_empty() && data.len().is_multiple_of(4),
                        "Malformed variable blend.",
                    )?;
                    Recipe::VariableFillet {
                        source: self.left,
                        edges: data
                            .chunks_exact(4)
                            .map(|v| crate::blend::VariableBlend {
                                start: v[0].at(v[1].x),
                                end: V3::new(v[1].y, v[2].x, v[2].y),
                                start_radius: v[3].x,
                                end_radius: v[3].y,
                            })
                            .collect(),
                    }
                } else if self.kind == 23 || self.kind == 29 {
                    require(
                        self.left != 0
                            && !data.is_empty()
                            && data.len().is_multiple_of(4)
                            && data.chunks_exact(4).all(|v| v[3].y == 0.),
                        "Expected endpoint pairs and radius.",
                    )?;
                    let edges = data
                        .chunks_exact(4)
                        .map(|v| crate::blend::EdgeBlend {
                            start: v[0].at(v[1].x),
                            end: V3::new(v[1].y, v[2].x, v[2].y),
                            radius: v[3].x,
                        })
                        .collect();
                    if self.kind == 29 {
                        require(parameter > 0., "Positive end radius required.")?;
                        Recipe::RimRoll {
                            source: self.left,
                            edges,
                            radius: parameter,
                        }
                    } else {
                        Recipe::EdgeFillet {
                            source: self.left,
                            edges,
                        }
                    }
                } else {
                    use crate::spline::{Axis, Surface};
                    require(
                        self.left == 0
                            && [size.x, size.y, self.shift.x, self.shift.y]
                                .iter()
                                .all(|&x| (1.0..=1024.).contains(&x) && x.fract() == 0.),
                        "Invalid NURBS dimensions.",
                    )?;
                    let (nx, ny) = (self.shift.x as usize, self.shift.y as usize);
                    let (du, dv) = (size.x as usize, size.y as usize);
                    let ku = nx + du + 1;
                    let knots = ku + ny + dv + 1;
                    require(
                        data.len() == knots + 2 * nx * ny
                            && data[..knots].iter().all(|p| p.y == 0.),
                        "Malformed NURBS control or knot spans.",
                    )?;
                    let axis = |d, p: &[V2]| Axis::new(d, p.iter().map(|q| q.x).collect());
                    let (u, v) = (axis(du, &data[..ku])?, axis(dv, &data[ku..knots])?);
                    let (control, weights): (Vec<_>, Vec<_>) = data[knots..]
                        .chunks_exact(2)
                        .map(|p| (p[0].at(p[1].x), p[1].y))
                        .unzip();
                    Recipe::Nurbs {
                        roof: Surface::new(u, v, &control, &weights)?,
                        base: parameter,
                    }
                }
            }
            22 => Recipe::Transform {
                source: self.left,
                axis: size,
            },
            21 => Recipe::AxisCylinder {
                axis: V3::new(self.shift.x, self.shift.y, size.y),
                radius: size.x,
                height,
                bore: parameter,
            },
            2 => Recipe::Fillet(size, parameter),
            3 => Recipe::Chamfer(size, parameter),
            4 => Recipe::Shell(size, parameter),
            5..=8 => {
                let method = match self.kind {
                    5 => Method::Extrude { height },
                    6 => Method::Revolve,
                    7 => Method::Loft {
                        height,
                        shift: self.shift,
                        scale: parameter,
                    },
                    _ => Method::Sweep {
                        height,
                        bend: self.shift,
                    },
                };
                let start = self.point_start as usize;
                let r = self.rule_start as usize;
                let points = points
                    .get(start..start + self.point_count as usize)
                    .ok_or(Error::new("Invalid profile span."))?
                    .to_vec();
                let rules = rules
                    .get(r..r + self.rule_count as usize)
                    .ok_or(Error::new("Invalid constraint span."))?
                    .iter()
                    .map(|rule| rule.decode())
                    .collect::<Result<_>>()?;
                Recipe::Profile {
                    points,
                    rules,
                    method,
                }
            }
            9..=11 => Recipe::Combine {
                left: self.left,
                right: self.right,
                operation: [Boolean::Union, Boolean::Difference, Boolean::Intersection]
                    [self.kind as usize - 9],
            },
            12 => {
                let start = self.point_start as usize;
                require(
                    self.point_count.is_multiple_of(2) && self.point_count <= 128,
                    "Malformed wall opening array.",
                )?;
                let data = points
                    .get(start..start + self.point_count as usize)
                    .ok_or(Error::new("Invalid opening span."))?;
                let cuts = data
                    .as_chunks::<2>()
                    .0
                    .iter()
                    .map(|[a, b]| crate::forge::Opening {
                        start: a.x,
                        sill: a.y,
                        width: b.x,
                        height: b.y,
                    })
                    .collect();
                Recipe::Wall(size, cuts)
            }
            13 => Recipe::Girder(size, parameter, self.shift.x),
            14 => Recipe::Crown(size),
            15 | 16 => Recipe::Pitched(size, parameter, self.kind == 15),
            17 => Recipe::GableEnd(size),
            18 | 19 => Recipe::Planting(size, self.kind == 19),
            20 => {
                let start = self.point_start as usize;
                let n = self.point_count as usize;
                let grid = crate::grade::MAX_GRID as f64;
                require(
                    [self.shift.x, self.shift.y]
                        .into_iter()
                        .all(|v| (2.0..=grid).contains(&v) && v.fract() == 0.)
                        && (parameter == 0. || parameter == 1.)
                        && n == (self.shift.x * self.shift.y) as usize,
                    "Malformed terrain grid.",
                )?;
                let heights = points
                    .get(start..start + n)
                    .ok_or(Error::new("Invalid terrain elevation span."))?;
                Recipe::Terrain(crate::grade::Grid {
                    columns: self.shift.x as usize,
                    rows: self.shift.y as usize,
                    elevations: heights.to_vec(),
                    size,
                    proposed: parameter == 1.,
                })
            }
            _ => return Err(Error::new("Unknown feature type.")),
        };
        Ok(Node {
            id: self.id,
            pose,
            recipe,
        })
    }
}

// SAFETY: caller supplies an initialized readable array valid for 'a.
// Zero-length arrays permit null, avoiding slice::from_raw_parts(null,0).
unsafe fn input<'a, T>(p: *const T, n: u32, limit: usize) -> Result<&'a [T]> {
    if n == 0 {
        return Ok(&[]);
    }
    require(
        !p.is_null() && p.is_aligned() && n as usize <= limit,
        "Invalid input buffer or array limit exceeded.",
    )?;
    Ok(unsafe { slice::from_raw_parts(p, n as usize) })
}
pub(crate) fn guarded<T>(err: *mut Failure, work: impl FnOnce() -> Result<T>) -> Option<T> {
    match catch_unwind(AssertUnwindSafe(work))
        .unwrap_or_else(|_| Err(Error::new("Internal kernel failure. Edit was discarded.")))
    {
        Ok(value) => Some(value),
        Err(e) => {
            // SAFETY: the caller provides an optional, uniquely writable status.
            if let Some(out) = unsafe { err.as_mut() } {
                out.node = e.node.map_or(u32::MAX, |i| i as u32);
                out.message.fill(0);
                for (slot, b) in out.message[..255].iter_mut().zip(e.message.bytes()) {
                    *slot = b as c_char;
                }
            }
            None
        }
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn pc_abi_version() -> u32 {
    1
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_trace(
    points: *const V2,
    count: u32,
    kind: u32,
    out: *mut crate::profile::Trace,
    error: *mut Failure,
) -> bool {
    guarded(error, || {
        require(
            !out.is_null() && out.is_aligned(),
            "Invalid measurement output.",
        )?;
        // SAFETY: The caller provides a borrowed input span and an exclusive
        // output slot. Nothing is retained after measuring the trace.
        let samples = unsafe { input(points, count, crate::profile::MAX_TRACE) }?;
        let result = crate::profile::trace(samples, kind)?;
        unsafe { out.write(result) };
        Ok(())
    })
    .is_some()
}
#[unsafe(no_mangle)]
pub extern "C" fn pc_cancel_create() -> *mut AtomicBool {
    Box::into_raw(Box::new(AtomicBool::new(false)))
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_cancel_request(token: *const AtomicBool) {
    // SAFETY: token is borrowed and live until after this operation returns.
    if let Some(flag) = unsafe { token.as_ref() } {
        flag.store(true, Ordering::Relaxed);
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_cancel_free(token: *mut AtomicBool) {
    // SAFETY: the owner releases a token once, after every borrower has returned.
    if !token.is_null() {
        drop(unsafe { Box::from_raw(token) });
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_evaluate(
    req: *const Request,
    prior: *const Handle,
    token: *const AtomicBool,
    error: *mut Failure,
) -> *mut Handle {
    guarded(error, || {
        // SAFETY: the caller keeps the request, token and prior scene alive
        // across this synchronous call, including all scoped worker joins.
        let req = unsafe { req.as_ref() }.ok_or(Error::new("Missing request."))?;
        let prior = unsafe { prior.as_ref() }.map(|h| &h.scene);
        let cancel = unsafe { token.as_ref() }.ok_or(Error::new("Missing cancellation token."))?;
        let features = unsafe { input(req.features, req.feature_count, MAX_NODES) }?;
        let points = unsafe { input(req.points, req.point_count, 1_000_000) }?;
        let rules = unsafe { input(req.rules, req.rule_count, 262144) }?;
        let mut count = 0usize;
        let mut rule_count = 0usize;
        let mut nodes = Vec::with_capacity(features.len());
        for (i, f) in features.iter().enumerate() {
            count += f.point_count as usize;
            rule_count += f.rule_count as usize;
            require(
                count <= points.len()
                    && rule_count <= rules.len()
                    && f.point_count <= 2048
                    && f.rule_count <= 512,
                "Feature data exceeds declared limits.",
            )
            .map_err(|e| e.at(i))?;
            nodes.push(f.decode(points, rules).map_err(|e| e.at(i))?);
        }
        let scene = Scene::evaluate(nodes, prior, cancel, req.workers as usize)?;
        Ok(Box::into_raw(Box::new(Handle::new(scene))))
    })
    .unwrap_or(ptr::null_mut())
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_scene_free(scene: *mut Handle) {
    // SAFETY: the caller is the sole owner. No pointers to nested buffers
    // may be used beyond this point.
    if !scene.is_null() {
        drop(unsafe { Box::from_raw(scene) });
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_view(handle: *const Handle) -> View {
    // SAFETY: caller keeps handle alive for all accesses to the returned view.
    match unsafe { handle.as_ref() } {
        Some(h) => View {
            bodies: h.views.as_ptr(),
            count: h.views.len() as u32,
            rebuilt: h.scene.rebuilt as u32,
            bytes: h.scene.memory as u64,
        },
        None => View {
            bodies: ptr::null(),
            count: 0,
            rebuilt: 0,
            bytes: 0,
        },
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_pick(
    handle: *const Handle,
    ray: Query,
    mask: *const u8,
    count: u32,
    out: *mut Selection,
) -> bool {
    guarded(ptr::null_mut(), || {
        // SAFETY: scene and visibility array remain live, output is exclusive.
        let (Some(h), Some(dst)) = (unsafe { handle.as_ref() }, unsafe { out.as_mut() }) else {
            return Ok(false);
        };
        let visible = unsafe { input(mask, count, MAX_NODES) }?;
        let Some(&filter) =
            [Filter::Body, Filter::Face, Filter::Edge, Filter::Vertex].get(ray.filter as usize)
        else {
            return Ok(false);
        };
        let ray = Ray {
            origin: ray.origin,
            direction: ray.direction,
            radius: ray.radius,
            max_z: ray.max_z,
        };
        if let Some(hit) = h.scene.pick(ray, visible, filter) {
            *dst = Selection {
                position: hit.position,
                body: hit.body as u32,
                element: hit.element,
            };
            Ok(true)
        } else {
            Ok(false)
        }
    })
    .unwrap_or(false)
}

#[repr(C)]
pub struct Bytes {
    data: *mut u8,
    length: usize,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_export(
    handle: *const Handle,
    kind: u32,
    tolerance: f64,
    mask: *const u8,
    count: u32,
    error: *mut Failure,
) -> Bytes {
    use crate::exchange::{Format, export};
    guarded(error, || {
        // SAFETY: same scene and visibility contract as pc_pick.
        let scene = unsafe { handle.as_ref() }.ok_or(Error::new("Missing scene."))?;
        let flags = unsafe { input(mask, count, MAX_NODES) }?;
        let format = *[Format::Stl, Format::Obj, Format::Step]
            .get(kind as usize)
            .ok_or(Error::new("Unsupported export type."))?;
        let buffer = export(&scene.scene, flags, format, tolerance)?.into_boxed_slice();
        let length = buffer.len();
        Ok(Bytes {
            data: Box::into_raw(buffer).cast(),
            length,
        })
    })
    .unwrap_or(Bytes {
        data: ptr::null_mut(),
        length: 0,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_bytes_free(bytes: Bytes) {
    if !bytes.data.is_null() {
        // SAFETY: only the matching immutable-length buffer returned by
        // pc_export can be passed, exactly once, by its current owner.
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(bytes.data, bytes.length)) });
    }
}

#[repr(C)]
pub struct ClashView {
    owner: *mut crate::coordination::Report,
    pairs: *const crate::coordination::Clash,
    excluded: *const u32,
    pair_count: u32,
    excluded_count: u32,
    checked: u32,
    unresolved: u32,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_clashes(
    handle: *const Handle,
    mask: *const u8,
    count: u32,
    token: *const AtomicBool,
    error: *mut Failure,
) -> ClashView {
    guarded(error, || {
        // SAFETY: scene, token and mask are borrowed only during this call.
        let h = unsafe { handle.as_ref() }.ok_or(Error::new("Missing scene."))?;
        let cancel = unsafe { token.as_ref() }.ok_or(Error::new("Missing cancellation token."))?;
        let flags = unsafe { input(mask, count, MAX_NODES) }?;
        let report = Box::new(h.scene.clashes(flags, cancel)?);
        Ok(ClashView {
            pairs: report.pairs.as_ptr(),
            excluded: report.excluded.as_ptr(),
            pair_count: report.pairs.len() as u32,
            excluded_count: report.excluded.len() as u32,
            checked: report.checked,
            unresolved: report.unresolved,
            owner: Box::into_raw(report),
        })
    })
    .unwrap_or(ClashView {
        owner: ptr::null_mut(),
        pairs: ptr::null(),
        excluded: ptr::null(),
        pair_count: 0,
        excluded_count: 0,
        checked: 0,
        unresolved: 0,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_clashes_free(report: ClashView) {
    // SAFETY: original owning value from pc_clashes is consumed exactly once.
    if !report.owner.is_null() {
        drop(unsafe { Box::from_raw(report.owner) });
    }
}

#[repr(C)]
pub struct Scan {
    segments: *mut crate::scan::Segment,
    count: usize,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_scan(
    pixels: *const u8,
    width: u32,
    height: u32,
    threshold: u8,
    error: *mut Failure,
) -> Scan {
    guarded(error, || {
        require(
            (8..=2048).contains(&width) && (8..=2048).contains(&height),
            "Invalid scan dimensions.",
        )?;
        // SAFETY: the caller borrows at least width * height packed gray pixels.
        let data = unsafe { input(pixels, width * height, 2048 * 2048) }?;
        let segments = crate::scan::detect(data, width as usize, height as usize, threshold, true)?
            .into_boxed_slice();
        let count = segments.len();
        Ok(Scan {
            segments: Box::into_raw(segments).cast(),
            count,
        })
    })
    .unwrap_or(Scan {
        segments: ptr::null_mut(),
        count: 0,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_scan_free(scan: Scan) {
    // SAFETY: a single matching release of pc_scan's unchanged pair.
    if !scan.segments.is_null() {
        drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(scan.segments, scan.count)) });
    }
}
#[repr(C)]
pub struct LoadedProfile {
    points: *mut V2,
    count: usize,
    z: f64,
    height: f64,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_read_prism(
    data: *const u8,
    size: u32,
    kind: u32,
    error: *mut Failure,
) -> LoadedProfile {
    guarded(error, || {
        // SAFETY: caller borrows size initialized bytes for the duration.
        let bytes = unsafe { input(data, size, 16 * 1024 * 1024) }?;
        let prism = match kind {
            0 => crate::prism::stl(bytes)?,
            2 => crate::prism::step(bytes)?,
            _ => return Err(Error::new("Unsupported part format.")),
        };
        let points = prism.points.into_boxed_slice();
        let count = points.len();
        Ok(LoadedProfile {
            points: Box::into_raw(points).cast(),
            count,
            z: prism.z,
            height: prism.height,
        })
    })
    .unwrap_or(LoadedProfile {
        points: ptr::null_mut(),
        count: 0,
        z: 0.,
        height: 0.,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_profile_free(profile: LoadedProfile) {
    // SAFETY: the original slice address and count are released exactly once.
    if !profile.points.is_null() {
        drop(unsafe {
            Box::from_raw(ptr::slice_from_raw_parts_mut(profile.points, profile.count))
        });
    }
}

#[repr(C)]
pub struct RoomView {
    area: f64,
    perimeter: f64,
    center: V2,
    points: *const V2,
    count: usize,
}
pub struct Rooms {
    _storage: Vec<crate::rooms::Room>,
    views: Vec<RoomView>,
}
#[repr(C)]
pub struct RoomSet {
    owner: *mut Rooms,
    views: *const RoomView,
    count: usize,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_rooms(
    handle: *const Handle,
    mask: *const u8,
    count: u32,
    error: *mut Failure,
) -> RoomSet {
    guarded(error, || {
        // SAFETY: scene and mask are borrowed during this call.
        let h = unsafe { handle.as_ref() }.ok_or(Error::new("Missing scene."))?;
        let flags = unsafe { input(mask, count, MAX_NODES) }?;
        let rooms = h.scene.rooms(flags)?;
        let views = rooms
            .iter()
            .map(|r| RoomView {
                area: r.area,
                perimeter: r.perimeter,
                center: r.center,
                points: r.loop_xy.as_ptr(),
                count: r.loop_xy.len(),
            })
            .collect();
        let b = Box::new(Rooms {
            _storage: rooms,
            views,
        });
        Ok(RoomSet {
            views: b.views.as_ptr(),
            count: b.views.len(),
            owner: Box::into_raw(b),
        })
    })
    .unwrap_or(RoomSet {
        owner: ptr::null_mut(),
        views: ptr::null(),
        count: 0,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_rooms_free(rooms: RoomSet) {
    // SAFETY: owner is exactly the original Box produced by pc_rooms.
    if !rooms.owner.is_null() {
        drop(unsafe { Box::from_raw(rooms.owner) });
    }
}

#[repr(C)]
pub struct Linework {
    owner: *mut crate::orthographic::Drawing,
    paths: *const crate::orthographic::Path,
    points: *const V2,
    path_count: u32,
    point_count: u32,
    curved: u32,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_project(
    handle: *const Handle,
    mask: *const u8,
    count: u32,
    side: u32,
    limit: f64,
    token: *const AtomicBool,
    error: *mut Failure,
) -> Linework {
    guarded(error, || {
        // SAFETY: handle, mask and cancellation token are immutable borrows
        // held by the caller until this function returns.
        let h = unsafe { handle.as_ref() }.ok_or(Error::new("Missing scene."))?;
        let cancel = unsafe { token.as_ref() }.ok_or(Error::new("Missing cancellation token."))?;
        let flags = unsafe { input(mask, count, MAX_NODES) }?;
        let drawing = Box::new(h.scene.drawing(flags, side, limit, cancel)?);
        Ok(Linework {
            paths: drawing.paths.as_ptr(),
            points: drawing.points.as_ptr(),
            path_count: drawing.paths.len() as u32,
            point_count: drawing.points.len() as u32,
            curved: drawing.curved,
            owner: Box::into_raw(drawing),
        })
    })
    .unwrap_or(Linework {
        owner: ptr::null_mut(),
        paths: ptr::null(),
        points: ptr::null(),
        path_count: 0,
        point_count: 0,
        curved: 0,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_project_free(output: Linework) {
    if !output.owner.is_null() {
        // SAFETY: caller passes the original owning value at most once.
        drop(unsafe { Box::from_raw(output.owner) });
    }
}

#[repr(C)]
pub struct GradeView {
    owner: *mut crate::grade::Study,
    contours: *const crate::grade::Isoline,
    count: usize,
    stats: crate::grade::Measurements,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_grade(
    handle: *const Handle,
    body: u32,
    interval: f64,
    token: *const AtomicBool,
    error: *mut Failure,
) -> GradeView {
    guarded(error, || {
        // SAFETY: scene and token are immutable borrows for this call.
        let h = unsafe { handle.as_ref() }.ok_or(Error::new("Missing scene."))?;
        let cancel = unsafe { token.as_ref() }.ok_or(Error::new("Missing cancellation token."))?;
        let report = Box::new(h.scene.grade(body as usize, interval, cancel)?);
        Ok(GradeView {
            stats: report.stats,
            contours: report.contours.as_ptr(),
            count: report.contours.len(),
            owner: Box::into_raw(report),
        })
    })
    .unwrap_or(GradeView {
        owner: ptr::null_mut(),
        contours: ptr::null(),
        count: 0,
        stats: Default::default(),
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_grade_free(report: GradeView) {
    if !report.owner.is_null() {
        // SAFETY: consumes the single owning return value of pc_grade.
        drop(unsafe { Box::from_raw(report.owner) });
    }
}

// Keystone receives borrowed exact shapes in one batch. Only the descriptor
// array is new. Half-edges and coordinates stay in the immutable scene.
#[repr(C)]
pub struct Definition {
    kind: u32,
    shells: u32,
    vertex_count: u32,
    edge_count: u32,
    face_count: u32,
    profile_count: u32,
    vertices: *const V3,
    edges: *const crate::boundary::HalfEdge,
    faces: *const crate::boundary::Face,
    profile: *const V2,
    origin: V3,
    size: V3,
    angle: f64,
    radius: f64,
}
#[repr(C)]
pub struct Definitions {
    items: *const Definition,
    count: usize,
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_definitions(handle: *const Handle, error: *mut Failure) -> Definitions {
    use crate::forge::Shape;
    guarded(error, || {
        // SAFETY: the caller retains this handle throughout the lifetime of the view.
        let owner = unsafe { handle.as_ref() }.ok_or(Error::new("Missing scene."))?;
        let mut items = Vec::with_capacity(owner.scene.bodies.len());
        for body in &owner.scene.bodies {
            let mut item = Definition {
                kind: 0,
                shells: body.solid.shell_count() as u32,
                vertex_count: 0,
                edge_count: 0,
                face_count: 0,
                profile_count: 0,
                vertices: ptr::null(),
                edges: ptr::null(),
                faces: ptr::null(),
                profile: ptr::null(),
                origin: V3::ZERO,
                size: V3::ZERO,
                angle: 0.,
                radius: 0.,
            };
            match &body.solid.shape {
                Shape::Isoline(_)
                | Shape::Mantle(_)
                | Shape::Flow(_)
                | Shape::Orbit(_)
                | Shape::Oculus(_)
                | Shape::Rolling(_)
                | Shape::Lamina(_)
                | Shape::Shells(_)
                | Shape::Located { .. }
                | Shape::Ports(_)
                | Shape::Strata(_)
                | Shape::Lathe(_)
                | Shape::Crossing(_) => item.kind = 4,
                Shape::Planar { boundary: b, .. } => {
                    item.vertices = b.vertices().as_ptr();
                    item.vertex_count = b.vertices().len() as u32;
                    item.edges = b.half_edges().as_ptr();
                    item.edge_count = b.half_edges().len() as u32;
                    item.faces = b.faces().as_ptr();
                    item.face_count = b.faces().len() as u32;
                }
                Shape::Revolution { center, profile } => {
                    item.kind = 1;
                    item.origin = *center;
                    item.profile = profile.as_ptr();
                    item.profile_count = profile.len() as u32;
                }
                Shape::Rounded {
                    pose,
                    half,
                    height,
                    radius,
                } => {
                    item.kind = 2;
                    item.origin = pose.origin;
                    item.angle = pose.angle;
                    item.size = V3::new(half.x * 2., half.y * 2., *height) * pose.scale;
                    item.radius = radius * pose.scale;
                }
                Shape::Bored {
                    center,
                    radius,
                    base,
                    top,
                } => {
                    item.kind = 3;
                    item.origin = center.at(*base);
                    item.size.z = top - base;
                    item.radius = *radius;
                }
            }
            items.push(item);
        }
        let count = items.len();
        let items = Box::into_raw(items.into_boxed_slice()).cast::<Definition>();
        Ok(Definitions { items, count })
    })
    .unwrap_or(Definitions {
        items: ptr::null(),
        count: 0,
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pc_definitions_free(view: Definitions) {
    if !view.items.is_null() {
        // SAFETY: unchanged owning array from pc_definitions, consumed once.
        drop(unsafe {
            Box::from_raw(ptr::slice_from_raw_parts_mut(
                view.items.cast_mut(),
                view.count,
            ))
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn analytic_boolean_ffi() {
        let base = Feature {
            scale: 1.,
            ..Feature::default()
        };
        let mut nodes = [
            Feature {
                id: 1,
                kind: 1,
                size: V3::new(2., 0., 12.),
                origin: -V3::Z * 6.,
                ..base
            },
            Feature {
                id: 2,
                kind: 21,
                size: V3::new(2., 0., 12.),
                origin: -V3::X * 6.,
                shift: V2::new(1., 0.),
                ..base
            },
            Feature {
                id: 3,
                kind: 11,
                left: 1,
                right: 2,
                ..base
            },
            Feature {
                id: 4,
                kind: 22,
                left: 3,
                size: V3::Y,
                angle: 0.35,
                origin: V3::X * 8.,
                ..base
            },
        ];
        let request = |nodes: &[Feature]| Request {
            features: nodes.as_ptr(),
            points: ptr::null(),
            rules: ptr::null(),
            feature_count: nodes.len() as u32,
            point_count: 0,
            rule_count: 0,
            workers: 2,
        };
        let mut error = Failure {
            node: u32::MAX,
            message: [0; 256],
        };
        let mask = [0u8, 0, 0, 1];
        // SAFETY: each request borrows live arrays until evaluation returns.
        // All borrowed views are inspected before freeing their owners.
        unsafe {
            let token = pc_cancel_create();
            let a = pc_evaluate(&request(&nodes), ptr::null(), token, &mut error);
            assert!(
                !a.is_null(),
                "feature {}: {:?}",
                error.node,
                std::ffi::CStr::from_ptr(error.message.as_ptr())
            );
            assert_eq!(pc_view(a).rebuilt, 4);
            nodes[3].angle = 0.7;
            let b = pc_evaluate(&request(&nodes), a, token, &mut error);
            assert!(!b.is_null());
            pc_scene_free(a);
            let view = pc_view(b);
            assert_eq!((view.count, view.rebuilt), (4, 1));
            let bodies = slice::from_raw_parts(view.bodies, 4);
            assert!((bodies[3].volume - 128. / 3.).abs() < 1e-8);
            let defs = pc_definitions(b, &mut error);
            assert_eq!(defs.count, 4);
            let d = &*defs.items.add(3);
            assert_eq!((d.kind, d.shells), (4, 1));
            assert!(d.vertices.is_null());
            pc_definitions_free(defs);
            let ray = Query {
                origin: V3::new(8., 0., 10.),
                direction: -V3::Z,
                radius: 0.01,
                max_z: f64::INFINITY,
                filter: 1,
            };
            let mut hit = Selection {
                position: V3::ZERO,
                body: 0,
                element: 0,
            };
            assert!(pc_pick(b, ray, mask.as_ptr(), 4, &mut hit));
            assert_eq!(hit.body, 3);
            for kind in [0, 1, 2] {
                let buffer = pc_export(b, kind, 0.002, mask.as_ptr(), 4, &mut error);
                assert_eq!(buffer.length > 0, kind != 2);
                pc_bytes_free(buffer);
            }
            nodes[1].shift = V2::ZERO;
            assert!(pc_evaluate(&request(&nodes), b, token, &mut error).is_null());
            assert_eq!(error.node, 1);
            nodes[1].shift = V2::new(1., 0.);
            pc_cancel_request(token);
            assert!(pc_evaluate(&request(&nodes), b, token, &mut error).is_null());
            assert_eq!(pc_view(b).count, 4);
            pc_cancel_free(token);
            pc_scene_free(b);
        }
    }
    #[test]
    fn surface_and_fillet_recipes() {
        let base = Feature {
            scale: 1.,
            ..Default::default()
        };
        let mut points = vec![
            V2::new(-2., -1.),
            V2::new(0., -2.),
            V2::new(-1., 3.),
            V2::new(0.3, 0.),
        ];
        points.extend([0., 0., 0., 1., 1., 1., 0., 0., 1., 1.].map(|k| V2::new(k, 0.)));
        for (i, z) in [2., 3., 2., 4., 5., 4.].into_iter().enumerate() {
            points.extend([
                V2::new(-2. + 2. * (i % 3) as f64, -1. + 2. * (i / 3) as f64),
                V2::new(z, 1.),
            ]);
        }
        let features = [
            Feature {
                id: 1,
                kind: 0,
                size: V3::new(4., 2., 3.),
                ..base
            },
            Feature {
                id: 2,
                kind: 23,
                left: 1,
                point_count: 4,
                ..base
            },
            Feature {
                id: 3,
                kind: 24,
                size: V3::new(2., 1., 0.),
                shift: V2::new(3., 2.),
                point_start: 4,
                point_count: 22,
                ..base
            },
            Feature {
                id: 4,
                kind: 25,
                left: 1,
                parameter: 0.2,
                ..base
            },
            Feature {
                id: 5,
                kind: 11,
                left: 1,
                right: 3,
                ..base
            },
        ];
        let req = |points: &[V2]| Request {
            features: features.as_ptr(),
            points: points.as_ptr(),
            rules: ptr::null(),
            feature_count: 5,
            point_count: points.len() as u32,
            rule_count: 0,
            workers: 2,
        };
        let mut error = Failure {
            node: 0,
            message: [0; 256],
        };
        // SAFETY: Request arrays live through evaluation. The prior scene
        // owns its buffers until the last observation below.
        unsafe {
            let token = pc_cancel_create();
            let scene = pc_evaluate(&req(&points), ptr::null(), token, &mut error);
            assert!(
                !scene.is_null(),
                "feature {}: {:?}",
                error.node,
                std::ffi::CStr::from_ptr(error.message.as_ptr())
            );
            let view = pc_view(scene);
            assert_eq!(view.count, 5);
            let bodies = slice::from_raw_parts(view.bodies, 5);
            assert_eq!(bodies[3].face_count, 26);
            assert!((bodies[4].volume - 24. + 8. * 7. / 60.).abs() < 1e-8);
            points[3].x = 0.2;
            let next = pc_evaluate(&req(&points), scene, token, &mut error);
            assert!(!next.is_null());
            assert_eq!(pc_view(next).rebuilt, 1);
            pc_scene_free(next);
            points[15].y = 0.;
            assert!(pc_evaluate(&req(&points), scene, token, &mut error).is_null());
            assert_eq!(error.node, 2);
            assert_eq!(pc_view(scene).count, 5);
            pc_scene_free(scene);
            pc_cancel_free(token);
        }
    }
    #[test]
    fn rotational_recipes() {
        let base = Feature {
            scale: 1.,
            ..Feature::default()
        };
        let points = [V2::new(2., 6.), V2::new(0.3, 0.)];
        let features = [
            Feature {
                id: 1,
                kind: 1,
                size: V3::new(2., 0., 6.),
                ..base
            },
            Feature {
                id: 2,
                kind: 27,
                left: 1,
                point_count: 2,
                ..base
            },
            Feature {
                id: 3,
                kind: 26,
                size: V3::new(2.5, 0., 0.),
                origin: V3::Z * 3.,
                ..base
            },
            Feature {
                id: 4,
                kind: 11,
                left: 2,
                right: 3,
                ..base
            },
        ];
        let r = Request {
            features: features.as_ptr(),
            points: points.as_ptr(),
            rules: ptr::null(),
            feature_count: 4,
            point_count: 2,
            rule_count: 0,
            workers: 2,
        };
        let mut error = Failure {
            node: 0,
            message: [0; 256],
        };
        // SAFETY: All request and view buffers outlive their reads.
        unsafe {
            let token = pc_cancel_create();
            let scene = pc_evaluate(&r, ptr::null(), token, &mut error);
            assert!(
                !scene.is_null(),
                "feature {}: {:?}",
                error.node,
                std::ffi::CStr::from_ptr(error.message.as_ptr())
            );
            let view = pc_view(scene);
            assert_eq!(view.count, 4);
            let bodies = slice::from_raw_parts(view.bodies, 4);
            assert!(bodies[1].volume < bodies[0].volume);
            // Sphere minus the coaxial napkin ring with half-height 1.5.
            let expected = 4. * std::f64::consts::PI / 3. * (2.5_f64.powi(3) - 1.5_f64.powi(3));
            assert!((bodies[3].volume - expected).abs() < 1e-8);
            pc_scene_free(scene);
            pc_cancel_free(token);
        }
    }
    #[test]
    fn variable_and_trimmed_ffi() {
        let base = Feature {
            scale: 1.,
            ..Default::default()
        };
        let features = [
            Feature {
                id: 1,
                kind: 0,
                size: V3::new(10., 10., 6.),
                ..base
            },
            Feature {
                id: 2,
                kind: 28,
                left: 1,
                point_count: 4,
                ..base
            },
            Feature {
                id: 3,
                kind: 29,
                left: 1,
                point_start: 4,
                point_count: 16,
                parameter: 0.3,
                ..base
            },
            Feature {
                id: 4,
                kind: 30,
                size: V3::new(1., 1., 0.),
                point_start: 20,
                point_count: 22,
                ..base
            },
        ];
        let mut points = vec![
            V2::new(-5., -5.),
            V2::new(0., -5.),
            V2::new(-5., 6.),
            V2::new(0.5, 1.),
        ];
        for (x, y) in [(-5., -5.), (5., -5.), (5., 5.), (-5., 5.)] {
            points.extend([
                V2::new(x, y),
                V2::new(0., x),
                V2::new(y, 6.),
                V2::new(1., 0.),
            ]);
        }
        for (x, y) in [(0., 0.), (4., 0.), (0., 4.), (4., 4.)] {
            points.extend([V2::new(x, y), V2::new(0., 5.), V2::new(1., 0.)]);
        }
        for (a, b) in [(0., 1.), (0.25, 0.75)] {
            points.extend([
                V2::new(4., 0.),
                V2::new(a, a),
                V2::new(b, a),
                V2::new(b, b),
                V2::new(a, b),
            ]);
        }
        let req = |p: &[V2]| Request {
            features: features.as_ptr(),
            points: p.as_ptr(),
            rules: ptr::null(),
            feature_count: 4,
            point_count: p.len() as u32,
            rule_count: 0,
            workers: 2,
        };
        let mut error = Failure {
            node: 0,
            message: [0; 256],
        };
        // SAFETY: All requests and borrowed views are used within their owner lifetime.
        unsafe {
            let token = pc_cancel_create();
            let a = pc_evaluate(&req(&points), ptr::null(), token, &mut error);
            assert!(
                !a.is_null(),
                "feature {}: {:?}",
                error.node,
                std::ffi::CStr::from_ptr(error.message.as_ptr())
            );
            let view = pc_view(a);
            assert_eq!(view.count, 4);
            let bodies = slice::from_raw_parts(view.bodies, 4);
            assert!(bodies[1].volume < 600. && bodies[2].volume < bodies[1].volume);
            assert!((bodies[3].volume - 60.).abs() < 1e-8);
            points[3].y = 1.2;
            let b = pc_evaluate(&req(&points), a, token, &mut error);
            assert_eq!(pc_view(b).rebuilt, 1);
            pc_scene_free(b);
            points[32].x = 42.;
            assert!(pc_evaluate(&req(&points), a, token, &mut error).is_null());
            assert_eq!(error.node, 3);
            pc_scene_free(a);
            pc_cancel_free(token);
        }
    }
    #[test]
    fn cubic_arc_and_field_ffi() {
        let base = Feature {
            scale: 1.,
            ..Default::default()
        };
        let features = [
            Feature {
                id: 1,
                kind: 0,
                size: V3::new(12., 10., 8.),
                ..base
            },
            Feature {
                id: 2,
                kind: 31,
                left: 1,
                point_count: 5,
                ..base
            },
            Feature {
                id: 3,
                kind: 32,
                size: V3::new(1., 1., 0.),
                point_start: 5,
                point_count: 16,
                ..base
            },
            Feature {
                id: 4,
                kind: 33,
                size: V3::new(2., 2., 0.),
                point_start: 21,
                point_count: 36,
                ..base
            },
        ];
        let mut p = vec![
            V2::new(6., 5.),
            V2::new(0., 6.),
            V2::new(5., 8.),
            V2::new(1., 3.),
            V2::new(3., 1.),
        ];
        for (x, y) in [(0., 0.), (4., 0.), (0., 4.), (4., 4.)] {
            p.extend([V2::new(x, y), V2::new(0., 2.), V2::new(1., 0.)]);
        }
        p.extend([
            V2::new(1., 0.),
            V2::new(0.75, 0.5),
            V2::new(0.5, 0.5),
            V2::new(1., 0.),
        ]);
        for i in 0..9 {
            p.extend([
                V2::new((i % 3) as f64 * 2., (i / 3) as f64 * 2.),
                V2::new(0., 2.),
                V2::new(1., 0.),
            ]);
        }
        let q = [0.25, -0.25, 0.25];
        p.extend((0..9).map(|i| V2::new(0.0625 - q[i % 3] - q[i / 3], 0.)));
        let req = |p: &[V2]| Request {
            features: features.as_ptr(),
            feature_count: 4,
            points: p.as_ptr(),
            point_count: p.len() as u32,
            rules: ptr::null(),
            rule_count: 0,
            workers: 2,
        };
        let mut error = Failure {
            node: 0,
            message: [0; 256],
        };
        // SAFETY: All input arrays live through the synchronous evaluations.
        // No borrowed view is used after releasing its owning handle.
        unsafe {
            let token = pc_cancel_create();
            let a = pc_evaluate(&req(&p), ptr::null(), token, &mut error);
            assert!(
                !a.is_null(),
                "feature {} {:?}",
                error.node,
                std::ffi::CStr::from_ptr(error.message.as_ptr())
            );
            let view = pc_view(a);
            let bodies = slice::from_raw_parts(view.bodies, 4);
            for body in &bodies[2..] {
                assert!((body.volume - 2. * std::f64::consts::PI).abs() < 1e-7);
                assert!(body.fine.index_count > body.draft.index_count);
            }
            p[3].y = 2.;
            let b = pc_evaluate(&req(&p), a, token, &mut error);
            assert_eq!(pc_view(b).rebuilt, 1);
            pc_scene_free(b);
            p[20].x = 2.;
            assert!(pc_evaluate(&req(&p), a, token, &mut error).is_null());
            assert_eq!(error.node, 2);
            pc_scene_free(a);
            pc_cancel_free(token);
        }
    }
}
