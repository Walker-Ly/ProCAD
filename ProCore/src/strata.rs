//! Strata: a closed piecewise-prismatic B-Rep. Curves are shared across all
//! height intervals. Horizontal faces retain their inner wires explicitly.
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
    trim::{self, Arc2, Arrangement, Loop, Span, Wall},
};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Clone, Debug)]
pub(crate) struct Cap {
    pub z: f64,
    pub up: bool,
    pub outer: Loop,
    pub holes: Vec<Loop>,
}
impl Cap {
    pub fn area(&self) -> f64 {
        self.outer.area + self.holes.iter().map(|w| w.area).sum::<f64>()
    }
}
#[derive(Clone, Debug)]
pub(crate) struct Strata {
    pub shells: usize,
    pub walls: Vec<Wall>,
    pub face_roots: Vec<usize>,
    pub caps: Vec<Cap>,
}
impl Strata {
    pub fn bytes(&self) -> usize {
        self.walls.capacity() * size_of::<Wall>()
            + self.face_roots.capacity() * size_of::<usize>()
            + self.caps.capacity() * size_of::<Cap>()
            + self
                .caps
                .iter()
                .map(|c| {
                    c.holes.capacity() * size_of::<Loop>()
                        + (c.outer.edges.capacity()
                            + c.holes.iter().map(|l| l.edges.capacity()).sum::<usize>())
                            * size_of::<Span>()
                })
                .sum::<usize>()
    }
}

pub(crate) fn eligible(s: &Solid) -> bool {
    match &s.shape {
        Shape::Planar { boundary, .. } => boundary.faces().iter().all(|f| {
            let start = boundary.vertices()[boundary.half_edges()[f.first as usize].start as usize];
            if boundary
                .loop_of(f)
                .all(|i| boundary.vertices()[i as usize].z == start.z)
            {
                return true;
            }
            f.count == 4
                && boundary
                    .loop_of(f)
                    .filter(|&i| boundary.vertices()[i as usize].xy() == start.xy())
                    .count()
                    == 2
                && f.normal.z == 0.
        }),
        Shape::Lathe(v) => v.axis == V3::Z,
        Shape::Bored { .. }
        | Shape::Revolution { .. }
        | Shape::Strata(_)
        | Shape::Rounded { .. } => true,
        _ => false,
    }
}
pub(crate) fn vertical(s: &Solid) -> Result<Vec<Wall>> {
    let bounds = s.bounds();
    let mut walls = Vec::new();
    let mut add = |edge: Span, low: f64, high: f64| walls.push(Wall { edge, low, high });
    match &s.shape {
        Shape::Lathe(v) if v.axis == V3::Z => {
            for wire in &v.wires {
                for (i, a) in wire.iter().enumerate() {
                    let b = wire[(i + 1) % wire.len()];
                    require(
                        a.x == b.x || a.y == b.y,
                        "Conical surfaces require a common axis.",
                    )?;
                    if a.x == 0. || a.y == b.y {
                        continue;
                    }
                    for span in trim::ring(v.origin.xy(), a.x, b.y > a.y) {
                        add(span, v.origin.z + a.y.min(b.y), v.origin.z + a.y.max(b.y));
                    }
                }
            }
        }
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
        | Shape::Lathe(_)
        | Shape::Crossing(_) => {
            return Err(Error::new("Incompatible rotation axis or curved profile."));
        }
        Shape::Strata(v) => return Ok(v.walls.clone()),
        Shape::Planar { boundary, .. } => {
            for f in boundary.faces() {
                let points = || boundary.loop_of(f).map(|i| boundary.vertices()[i as usize]);
                let z = points().next().unwrap().z;
                if points().all(|p| p.z == z) {
                    continue;
                }
                require(f.count == 4, "The trim requires vertical prismatic faces.")?;
                let p: Vec<_> = points().collect();
                let i = (0..4)
                    .find(|&i| p[i].z == p[(i + 1) % 4].z && p[i].z < p[(i + 2) % 4].z)
                    .ok_or(Error::new("Non-vertical planar patch."))?;
                let [a, b, c, d] = [0, 1, 2, 3].map(|j| p[(i + j) % 4]);
                require(
                    a.xy() == d.xy() && b.xy() == c.xy() && c.z == d.z,
                    "Non-prismatic side face.",
                )?;
                add(Span::line(a.xy(), b.xy()), a.z, d.z);
            }
        }
        Shape::Bored {
            center,
            radius,
            base,
            top,
        } => {
            let a = bounds.lo.xy();
            let b = bounds.hi.xy();
            let p = [a, V2::new(b.x, a.y), b, V2::new(a.x, b.y)];
            for i in 0..4 {
                add(Span::line(p[i], p[(i + 1) % 4]), bounds.lo.z, bounds.hi.z);
            }
            for span in trim::ring(*center, *radius, false) {
                add(span, *base, *top)
            }
        }
        Shape::Revolution { center, profile } => {
            require(
                s.rotational_csg(),
                "Non-parallel ruled surfaces require a common axis.",
            )?;
            for (i, a) in profile.iter().enumerate() {
                let b = profile[(i + 1) % profile.len()];
                if a.x == 0. || a.y == b.y {
                    continue;
                }
                for span in trim::ring(center.xy(), a.x, b.y > a.y) {
                    add(span, center.z + a.y.min(b.y), center.z + a.y.max(b.y));
                }
            }
        }
        Shape::Rounded {
            pose, half, radius, ..
        } => {
            let x = half.x - radius;
            let y = half.y - radius;
            let centers = [
                V2::new(x, y),
                V2::new(-x, y),
                V2::new(-x, -y),
                V2::new(x, -y),
            ];
            let axes = [
                V2::new(1., 0.),
                V2::new(0., 1.),
                V2::new(-1., 0.),
                V2::new(0., -1.),
            ];
            let map = |p: V2| pose.apply(p.at(0.)).xy();
            let r = radius * pose.scale;
            for i in 0..4 {
                let j = (i + 1) % 4;
                let c = map(centers[i]);
                let a = map(centers[i] + axes[i] * *radius);
                let b = map(centers[i] + axes[j] * *radius);
                let mut prev = a;
                for axis in axes {
                    let mid = axis * r;
                    if (a - c).cross(mid) > 0.
                        && mid.cross(b - c) > 0.
                        && (a - (c + mid)).len() > bounds.tol()
                        && (b - (c + mid)).len() > bounds.tol()
                    {
                        add(
                            Span {
                                a: prev,
                                b: c + mid,
                                arc: Some(Arc2 {
                                    center: c,
                                    radius: r,
                                    ccw: true,
                                }),
                            },
                            bounds.lo.z,
                            bounds.hi.z,
                        );
                        prev = c + mid;
                    }
                }
                add(
                    Span {
                        a: prev,
                        b,
                        arc: Some(Arc2 {
                            center: c,
                            radius: r,
                            ccw: true,
                        }),
                    },
                    bounds.lo.z,
                    bounds.hi.z,
                );
                add(
                    Span::line(b, map(centers[j] + axes[j] * *radius)),
                    bounds.lo.z,
                    bounds.hi.z,
                );
            }
        }
    }
    Ok(walls)
}
fn caps(wires: Vec<Loop>, z: f64, up: bool) -> Result<Vec<Cap>> {
    let (outer, holes): (Vec<_>, Vec<_>) = wires.into_iter().partition(|w| w.area > 0.);
    let mut faces: Vec<Cap> = outer
        .into_iter()
        .map(|outer| Cap {
            z,
            up,
            outer,
            holes: Vec::new(),
        })
        .collect();
    for hole in holes {
        let p = hole.edges[0].point(0.5);
        let containing = faces
            .iter_mut()
            .filter(|f| f.outer.contains(p))
            .min_by(|a, b| a.outer.area.total_cmp(&b.outer.area));
        containing
            .ok_or(Error::new("Trim hole has no containing face."))?
            .holes
            .push(hole);
    }
    Ok(faces)
}
pub(crate) fn combine(a: &Solid, b: &Solid, op: Boolean, cancel: &AtomicBool) -> Result<Solid> {
    let tol = a.bounds().tol().max(b.bounds().tol());
    let left = vertical(a)?;
    let right = vertical(b)?;
    from_walls(&left, &right, op, tol, cancel)
}
pub(crate) fn from_walls(
    left: &[Wall],
    right: &[Wall],
    op: Boolean,
    tol: f64,
    cancel: &AtomicBool,
) -> Result<Solid> {
    let (shape, bounds, area, volume) = partition(left, right, op, tol, cancel)?;
    Ok(Solid {
        shape: Shape::Strata(shape),
        bounds,
        area,
        volume,
    })
}
pub(crate) fn partition(
    left: &[Wall],
    right: &[Wall],
    op: Boolean,
    tol: f64,
    cancel: &AtomicBool,
) -> Result<(Strata, Bounds, f64, f64)> {
    let partition = Arrangement::new(left, right, op, tol, cancel)?;
    let mut shape = Strata {
        shells: 0,
        walls: Vec::new(),
        face_roots: Vec::new(),
        caps: Vec::new(),
    };
    let mut area = Sum::default();
    let mut volume = Sum::default();
    let mut bounds: Option<Bounds> = None;
    let mut upper = Sum::default();
    let zero = vec![0; partition.edges.len()];
    let mut prev = &zero;
    let origin = partition.levels[0];
    for (i, &z) in partition.levels.iter().enumerate() {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let next = partition.states.get(i).unwrap_or(&zero);
        if let Some(&high) = partition.levels.get(i + 1) {
            let wires = partition.contours(next, tol)?;
            let mut section = Sum::default();
            for wire in wires {
                section.add(wire.area);
                for edge in wire.edges {
                    let pair = Bounds::of(&[edge.a.at(z), edge.b.at(high)])?;
                    bounds = Some(bounds.map_or(pair, |b| b.union(pair)));
                    area.add(edge.length() * (high - z));
                    shape.walls.push(Wall { edge, low: z, high });
                }
            }
            require(section.get() >= 0., "Inverted section winding.")?;
            volume.add(section.get() * (high - z));
        }
        for up in [true, false] {
            let (x, y) = if up { (prev, next) } else { (next, prev) };
            let transition: Vec<_> = x.iter().zip(y).map(|(l, r)| l & !r).collect();
            let wires = partition.contours(&transition, tol)?;
            for face in caps(wires, z, up)? {
                let measure = face.area();
                require(measure > tol * tol, "A horizontal face collapsed.")?;
                upper.add((z - origin) * measure * if up { 1. } else { -1. });
                area.add(measure);
                shape.caps.push(face);
            }
        }
        prev = next;
    }
    let bounds = bounds.ok_or(Error::new("Boolean result is empty."))?;
    let volume = volume.get();
    let area = area.get();
    require(
        volume > area * tol / 8. && (volume - upper.get()).abs() <= area * tol + volume * 1e-10,
        "Inconsistent boundary flux or unresolved trim volume.",
    )?;
    require(
        shape.walls.len() <= 100_000,
        "Trim surface budget exceeded.",
    )?;
    shape.shells = shape.check_topology()?;
    Ok((shape, bounds, area, volume))
}

// A topological edge includes its support. Two arcs with the same two
// endpoints can bound a lens. Matching endpoints alone would fuse the arcs.
type Point = [u64; 3];
type Support = Option<[u64; 3]>;
fn key(p: V3) -> Point {
    [p.x, p.y, p.z].map(|x| if x == 0. { 0 } else { x.to_bits() })
}
fn support(e: Span) -> Support {
    e.arc.map(|c| key(c.center.at(c.radius)))
}

impl Strata {
    fn check_topology(&mut self) -> Result<usize> {
        use std::collections::BTreeMap;
        let mut links = BTreeMap::new();
        let mut starts = BTreeMap::new();
        let mut faces = Vec::new();
        let mut put = |wire: Vec<(V3, Support)>, face: usize| -> Result<()> {
            for i in 0..wire.len() {
                let (a, s) = wire[i];
                let b = wire[(i + 1) % wire.len()].0;
                let p = key(a);
                let q = key(b);
                starts.entry(p).or_insert_with(Vec::new).push(faces.len());
                let next = if i + 1 == wire.len() {
                    faces.len() - i
                } else {
                    faces.len() + 1
                };
                require(
                    links.insert((p, q, s), faces.len()).is_none(),
                    "Duplicate or non-manifold trim edge.",
                )?;
                faces.push((face, next));
            }
            Ok(())
        };
        for (i, w) in self.walls.iter().enumerate() {
            let e = w.edge;
            put(
                vec![
                    (e.a.at(w.low), support(e)),
                    (e.b.at(w.low), None),
                    (e.b.at(w.high), support(e)),
                    (e.a.at(w.high), None),
                ],
                i,
            )?;
        }
        for (i, cap) in self.caps.iter().enumerate() {
            for wire in std::iter::once(&cap.outer).chain(&cap.holes) {
                let mut chain: Vec<_> = wire
                    .edges
                    .iter()
                    .map(|e| (if cap.up { e.a } else { e.b }.at(cap.z), support(*e)))
                    .collect();
                if !cap.up {
                    chain.reverse()
                }
                put(chain, self.walls.len() + i)?;
            }
        }
        let mut twin = vec![0; faces.len()];
        let mut adjacent = vec![Vec::new(); self.walls.len() + self.caps.len()];
        for (&(a, b, s), &i) in &links {
            let j = *links
                .get(&(b, a, s))
                .ok_or(Error::new("Unpaired trim edge."))?;
            twin[i] = j;
            adjacent[faces[i].0].push(faces[j].0);
        }
        for indices in starts.values() {
            let mut e = indices[0];
            for i in 0..indices.len() {
                e = faces[twin[e]].1;
                require(
                    (e == indices[0]) == (i + 1 == indices.len()),
                    "Disconnected vertex fan at a trim junction.",
                )?;
            }
        }
        // Flood through twins on the same support. The first patch in
        // traversal order owns the measurement and selection identifier.
        self.face_roots = vec![usize::MAX; self.walls.len()];
        for root in 0..self.walls.len() {
            if self.face_roots[root] != usize::MAX {
                continue;
            }
            self.face_roots[root] = root;
            let mut stack = vec![root];
            while let Some(i) = stack.pop() {
                for &j in &adjacent[i] {
                    if j < self.walls.len()
                        && self.face_roots[j] == usize::MAX
                        && self.walls[i].edge.same_support(self.walls[j].edge)
                    {
                        self.face_roots[j] = root;
                        stack.push(j);
                    }
                }
            }
        }
        let mut visited = vec![false; adjacent.len()];
        let mut shells = 0;
        for i in 0..visited.len() {
            if visited[i] {
                continue;
            }
            shells += 1;
            let mut stack = vec![i];
            while let Some(j) = stack.pop() {
                if !std::mem::replace(&mut visited[j], true) {
                    stack.extend_from_slice(&adjacent[j]);
                }
            }
        }
        Ok(shells)
    }
}
