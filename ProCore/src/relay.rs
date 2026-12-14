//! Relay. Immutable feature snapshots. A transaction reuses identical nodes
//! only when every ordered parent was reused. Rendering style is not geometry.
use crate::{
    Error, Result,
    datum::*,
    facet::Mesh,
    forge::*,
    gauge::{self, Rule},
    require,
    spatial::Tree,
};
use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
    },
    thread,
};

pub const MAX_NODES: usize = 8192;
const MEMORY_BUDGET: usize = 384 * 1024 * 1024;
static GENERATION: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Debug, PartialEq)]
pub struct Node {
    pub id: u64,
    pub pose: Placement,
    pub recipe: Recipe,
}
#[derive(Clone, Debug, PartialEq)]
pub enum Recipe {
    Sphere(f64),
    CubicFillet {
        source: u64,
        edges: Vec<crate::blend::CubicBlend>,
    },
    FieldTrim {
        lower: crate::spline::Surface,
        upper: crate::spline::Surface,
        values: Vec<f64>,
    },
    CurvedTrim {
        lower: crate::spline::Surface,
        upper: crate::spline::Surface,
        loops: Vec<Vec<crate::spline::mantle::TrimEdge>>,
    },
    VariableFillet {
        source: u64,
        edges: Vec<crate::blend::VariableBlend>,
    },
    RimRoll {
        source: u64,
        edges: Vec<crate::blend::EdgeBlend>,
        radius: f64,
    },
    Trimmed {
        lower: crate::spline::Surface,
        upper: crate::spline::Surface,
        loops: Vec<Vec<V2>>,
    },
    RimFillet {
        source: u64,
        rims: Vec<(V2, f64)>,
    },
    Rolling {
        source: u64,
        radius: f64,
    },
    EdgeFillet {
        source: u64,
        edges: Vec<crate::blend::EdgeBlend>,
    },
    Nurbs {
        roof: crate::spline::Surface,
        base: f64,
    },
    Transform {
        source: u64,
        axis: V3,
    },
    Block(V3),
    Crown(V3),
    Pitched(V3, f64, bool),
    GableEnd(V3),
    Planting(V3, bool),
    Terrain(crate::grade::Grid),
    Wall(V3, Vec<Opening>),
    Girder(V3, f64, f64),
    AxisCylinder {
        axis: V3,
        radius: f64,
        height: f64,
        bore: f64,
    },
    Cylinder {
        radius: f64,
        height: f64,
        bore: f64,
    },
    Fillet(V3, f64),
    Chamfer(V3, f64),
    Shell(V3, f64),
    Profile {
        points: Vec<V2>,
        rules: Vec<Rule>,
        method: Method,
    },
    Combine {
        left: u64,
        right: u64,
        operation: Boolean,
    },
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Method {
    Extrude { height: f64 },
    Revolve,
    Loft { height: f64, shift: V2, scale: f64 },
    Sweep { height: f64, bend: V2 },
}
#[derive(Debug)]
pub struct Body {
    pub generation: u64,
    pub solid: Solid,
    pub mesh: Mesh,
    pub draft: Option<Mesh>,
    pub solved: Vec<V2>,
    pub residual: f64,
}
impl Body {
    pub fn memory(&self) -> usize {
        self.solid.byte_size()
            + self.mesh.byte_size()
            + self.draft.as_ref().map_or(0, Mesh::byte_size)
            + self.solved.capacity() * size_of::<V2>()
    }
}
#[derive(Debug)]
pub struct Scene {
    pub nodes: Vec<Node>,
    pub bodies: Vec<Arc<Body>>,
    pub rebuilt: usize,
    pub memory: usize,
    pub(crate) tree: Tree,
}
enum Inputs<T> {
    None,
    Source(T),
    Pair(T, T),
}
struct Job {
    index: usize,
    parents: Inputs<usize>,
}
impl Node {
    fn compute(&self, parents: Inputs<&Body>, cancel: &AtomicBool) -> Result<Arc<Body>> {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        self.pose.check()?;
        let mut solved = Vec::new();
        let mut residual = 0.;
        let pose = self.pose;
        let solid = match &self.recipe {
            Recipe::Trimmed {
                lower,
                upper,
                loops,
            } => {
                require(
                    pose == Placement::default(),
                    "Use the supports to position a trimmed solid.",
                )?;
                Solid::trimmed_nurbs(lower.clone(), upper.clone(), loops.clone(), cancel)?
            }
            Recipe::CubicFillet { edges, .. } => {
                require(
                    pose == Placement::default(),
                    "Apply placement to the blend source.",
                )?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing cubic blend source."));
                };
                body.solid.fillet_cubic(edges, cancel)?
            }
            Recipe::FieldTrim {
                lower,
                upper,
                values,
            } => {
                require(
                    pose == Placement::default(),
                    "Use the supports to position a trimmed solid.",
                )?;
                Solid::implicit_nurbs(lower.clone(), upper.clone(), values, cancel)?
            }
            Recipe::CurvedTrim {
                lower,
                upper,
                loops,
            } => {
                require(
                    pose == Placement::default(),
                    "Use the supports to position a trimmed solid.",
                )?;
                Solid::curved_nurbs(lower.clone(), upper.clone(), loops.clone(), cancel)?
            }
            Recipe::VariableFillet { edges, .. } => {
                require(
                    pose == Placement::default(),
                    "Apply placement to the blend source.",
                )?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing blend source."));
                };
                body.solid.fillet_variable(edges, cancel)?
            }
            Recipe::RimRoll { edges, radius, .. } => {
                require(
                    pose == Placement::default(),
                    "Apply placement to the blend source.",
                )?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing blend source."));
                };
                body.solid.fillet_corners(edges, *radius, cancel)?
            }
            Recipe::Nurbs { roof, base } => {
                require(
                    pose == Placement::default(),
                    "Place NURBS control points in world coordinates.",
                )?;
                Solid::under_surface(roof.clone(), *base, cancel)?
            }
            Recipe::Sphere(r) => Solid::sphere(pose.origin, r * pose.scale)?,
            Recipe::RimFillet { rims, .. } => {
                require(
                    pose == Placement::default(),
                    "Apply placement to the revolution.",
                )?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing rim input."));
                };
                body.solid.fillet_rims(rims, cancel)?
            }
            Recipe::Rolling { radius, .. } => {
                require(
                    pose == Placement::default(),
                    "Apply placement to the blend source.",
                )?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing blend input."));
                };
                body.solid.fillet_all(*radius, cancel)?
            }
            Recipe::EdgeFillet { edges, .. } => {
                require(
                    pose == Placement::default(),
                    "Apply placement to the blend source.",
                )?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing blend input."));
                };
                body.solid.fillet_edges(edges, cancel)?
            }
            Recipe::Transform { axis, .. } => {
                require(pose.scale == 1., "Rigid transforms require unit scale.")?;
                let Inputs::Source(body) = parents else {
                    return Err(Error::new("Missing transform input."));
                };
                body.solid
                    .transformed(crate::rigid::Frame::new(*axis, pose.angle, pose.origin)?)?
            }
            Recipe::Terrain(grid) => grid.solid(pose, cancel)?,
            Recipe::Wall(size, openings) => Solid::wall(*size, openings, pose, cancel)?,
            Recipe::Girder(size, web, flange) => Solid::girder(*size, *web, *flange, pose, cancel)?,
            Recipe::Crown(size) => Solid::crown(*size, pose)?,
            Recipe::Pitched(size, thickness, gable) => {
                Solid::pitched(*size, *thickness, *gable, pose)?
            }
            Recipe::GableEnd(size) => Solid::gable_end(*size, pose)?,
            Recipe::Planting(size, shrub) => Solid::planting(*size, *shrub, pose)?,
            Recipe::Block(size) => Solid::block(*size, pose)?,
            Recipe::AxisCylinder {
                axis,
                radius,
                height,
                bore,
            } => Solid::cylinder_along(
                pose.origin,
                pose.normal(*axis),
                radius * pose.scale,
                height * pose.scale,
                bore * pose.scale,
            )?,
            Recipe::Cylinder {
                radius,
                height,
                bore,
            } => Solid::cylinder(*radius, *height, *bore, pose)?,
            Recipe::Fillet(size, r) => Solid::fillet(*size, *r, pose)?,
            Recipe::Shell(size, t) => Solid::shell(*size, *t, pose)?,
            Recipe::Chamfer(size, t) => Solid::chamfer(*size, *t, pose)?,
            Recipe::Combine { operation, .. } => {
                require(
                    self.pose == Placement::default(),
                    "Edit placement on Boolean inputs.",
                )?;
                let Inputs::Pair(a, b) = parents else {
                    return Err(Error::new("Missing Boolean inputs."));
                };
                a.solid.combine(&b.solid, *operation, cancel)?
            }
            Recipe::Profile {
                points,
                rules,
                method,
            } => {
                solved = if rules.is_empty() {
                    points.clone()
                } else {
                    let solution = gauge::solve(points, rules)?;
                    residual = solution.max_error;
                    solution.points
                };
                match *method {
                    Method::Extrude { height } => Solid::extrude(solved.clone(), height, pose)?,
                    Method::Revolve => Solid::revolve(solved.clone(), pose)?,
                    Method::Loft {
                        height,
                        shift,
                        scale,
                    } => Solid::loft(
                        solved.clone(),
                        &[
                            Section {
                                offset: V3::ZERO,
                                scale: 1.,
                            },
                            Section {
                                offset: shift.at(height),
                                scale,
                            },
                        ],
                        pose,
                    )?,
                    Method::Sweep { height, bend } => Solid::sweep(
                        solved.clone(),
                        &[V3::ZERO, bend.at(0.5 * height), V3::Z * height],
                        pose,
                    )?,
                }
            }
        };
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let span = solid.bounds().span().max_abs();
        let mesh = Mesh::build_cancellable(&solid, (span * 0.00012).max(ABS_TOL), cancel)?;
        let draft = if solid.planar().is_none() && mesh.indices.len() > 360 {
            Some(Mesh::build_cancellable(
                &solid,
                (span * 0.0035).max(ABS_TOL),
                cancel,
            )?)
        } else {
            None
        };
        Ok(Arc::new(Body {
            generation: GENERATION.fetch_add(1, Ordering::Relaxed),
            solid,
            mesh,
            draft,
            solved,
            residual,
        }))
    }
}
impl Scene {
    pub fn evaluate(
        nodes: Vec<Node>,
        prior: Option<&Self>,
        cancel: &AtomicBool,
        workers: usize,
    ) -> Result<Self> {
        require(nodes.len() <= MAX_NODES, "Document exceeds 8192 features.")?;
        let count = nodes.len();
        let mut index = HashMap::<u64, usize>::with_capacity(count);
        let prior_indices: HashMap<_, _> = prior
            .into_iter()
            .flat_map(|s| s.nodes.iter().enumerate().map(|(i, node)| (node.id, i)))
            .collect();
        let mut outputs = vec![None::<Arc<Body>>; count];
        let mut levels: Vec<Vec<Job>> = Vec::new();
        let mut depth = Vec::<usize>::with_capacity(count);
        let mut memory = 0;
        let mut rebuilt = 0;
        for (i, node) in nodes.iter().enumerate() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let mut level = 0;
            let mut unchanged = true;
            let parents = if let Recipe::Transform { source, .. }
            | Recipe::CubicFillet { source, .. }
            | Recipe::VariableFillet { source, .. }
            | Recipe::RimRoll { source, .. }
            | Recipe::RimFillet { source, .. }
            | Recipe::Rolling { source, .. }
            | Recipe::EdgeFillet { source, .. } = node.recipe
            {
                let i = *index
                    .get(&source)
                    .ok_or(Error::new("Missing or forward source feature.").at(i))?;
                level = 1 + depth[i];
                unchanged = outputs[i].is_some();
                Inputs::Source(i)
            } else if let Recipe::Combine { left, right, .. } = node.recipe {
                let lookup = |id| {
                    index
                        .get(&id)
                        .copied()
                        .ok_or(Error::new("Missing or forward feature reference.").at(i))
                };
                let (a, b) = (lookup(left)?, lookup(right)?);
                require(a != b, "Choose two different Boolean inputs.").map_err(|e| e.at(i))?;
                level = 1 + depth[a].max(depth[b]);
                unchanged = outputs[a].is_some() && outputs[b].is_some();
                Inputs::Pair(a, b)
            } else {
                Inputs::None
            };
            require(
                node.id != 0 && index.insert(node.id, i).is_none(),
                "Invalid or duplicate feature identifier.",
            )
            .map_err(|e| e.at(i))?;
            depth.push(level);
            if unchanged
                && let (Some(old), Some(&j)) = (prior, prior_indices.get(&node.id))
                && node == &old.nodes[j]
            {
                outputs[i] = Some(old.bodies[j].clone());
                memory += old.bodies[j].memory();
                continue;
            }
            if levels.len() <= level {
                levels.resize_with(level + 1, Vec::new)
            }
            levels[level].push(Job { index: i, parents });
            rebuilt += 1;
        }
        let used = AtomicUsize::new(memory);
        let width = workers.clamp(1, 4);
        // One scoped worker group per dependency level. A shared byte
        // budget limits retention, independent of how wide a level is.
        for batch in &levels {
            let compute = |job: &Job| {
                let input = |i: usize| outputs[i].as_deref().unwrap();
                let parents = match job.parents {
                    Inputs::None => Inputs::None,
                    Inputs::Source(i) => Inputs::Source(input(i)),
                    Inputs::Pair(a, b) => Inputs::Pair(input(a), input(b)),
                };
                let body = nodes[job.index]
                    .compute(parents, cancel)
                    .map_err(|e| e.at(job.index))?;
                let size = body.memory();
                require(
                    used.fetch_add(size, Ordering::Relaxed) + size <= MEMORY_BUDGET,
                    "Geometry memory budget exceeded. Split this document.",
                )?;
                Ok(body)
            };
            let expensive = batch.iter().any(|j| {
                matches!(
                    nodes[j.index].recipe,
                    Recipe::Combine { .. }
                        | Recipe::Profile { .. }
                        | Recipe::Nurbs { .. }
                        | Recipe::Trimmed { .. }
                        | Recipe::RimRoll { .. }
                        | Recipe::CubicFillet { .. }
                        | Recipe::FieldTrim { .. }
                        | Recipe::CurvedTrim { .. }
                        | Recipe::VariableFillet { .. }
                        | Recipe::EdgeFillet { .. }
                )
            });
            let active = if batch.len() >= 24 || (expensive && batch.len() >= 4) {
                width.min(batch.len())
            } else {
                1
            };
            let results = if active == 1 {
                batch.iter().map(compute).collect::<Result<Vec<_>>>()?
            } else {
                thread::scope(|scope| -> Result<Vec<_>> {
                    let mut tasks = Vec::with_capacity(active);
                    for group in batch.chunks(batch.len().div_ceil(active)) {
                        let handle = thread::Builder::new()
                            .spawn_scoped(scope, move || {
                                group.iter().map(compute).collect::<Result<Vec<_>>>()
                            })
                            .map_err(|_| Error::new("Cannot start geometry worker."))?;
                        tasks.push(handle);
                    }
                    let mut results = Vec::with_capacity(batch.len());
                    for task in tasks {
                        results.extend(
                            task.join()
                                .map_err(|_| Error::new("Geometry worker failed."))??,
                        );
                    }
                    Ok(results)
                })?
            };
            for (job, body) in batch.iter().zip(results) {
                outputs[job.index] = Some(body);
            }
        }
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let bodies: Vec<_> = outputs
            .into_iter()
            .collect::<Option<_>>()
            .ok_or(Error::new("Incomplete evaluation."))?;
        let tree = Tree::new(&bodies);
        let memory = used.into_inner();
        Ok(Self {
            nodes,
            bodies,
            rebuilt,
            memory,
            tree,
        })
    }
}
