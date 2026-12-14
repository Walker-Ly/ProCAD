//! Half-space clipping for convex, arbitrarily placed planar B-Reps.
//! Only the overlapping part of coincident faces needs special ownership.
use crate::{
    Error, Result,
    boundary::{Boundary, Builder},
    datum::*,
    forge::{self, Boolean, Solid},
    require,
};
use std::sync::atomic::{AtomicBool, Ordering};

struct Stock<'a> {
    b: &'a Boundary,
    planes: Vec<(V3, V3)>,
    eps: f64,
}
impl<'a> Stock<'a> {
    fn read(b: &'a Boundary, tol: f64) -> Result<Self> {
        require(
            b.shells() == 1 && b.vertices().len() * b.faces().len() <= 2_000_000,
            "Convex clipping requires one shell within the plane budget.",
        )?;
        let scale = b.bounds().lo.max_abs().max(b.bounds().hi.max_abs()).max(1.);
        let eps = (32. * f64::EPSILON * scale).min(tol / 2.);
        let mut planes = Vec::new();
        for f in b.faces() {
            let anchor = b.vertices()[b.half_edges()[f.first as usize].start as usize];
            require(
                b.vertices()
                    .iter()
                    .all(|&p| (p - anchor).dot(f.normal) <= eps),
                "The arbitrarily oriented planar operand must be convex.",
            )?;
            planes.push((anchor, f.normal))
        }
        Ok(Self { b, planes, eps })
    }
}

fn fragments(
    source: &Stock,
    tool: &Stock,
    op: Boolean,
    second: bool,
    tol: f64,
    cancel: &AtomicBool,
    patches: &mut Vec<Vec<V3>>,
) -> Result<()> {
    let keep_outside = op == Boolean::Union || op == Boolean::Difference && !second;
    let eps = source.eps.max(tool.eps);
    let mut budget = 16_000_000usize;
    for f in source.b.faces() {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let mut p: Vec<_> = source
            .b
            .loop_of(f)
            .map(|i| source.b.vertices()[i as usize])
            .collect();
        let mut coplanar = None;
        for &(anchor, n) in &tool.planes {
            budget = budget
                .checked_sub(p.len())
                .ok_or(Error::new("Plane clipping work limit reached."))?;
            let mut distances = Vec::with_capacity(p.len());
            for &v in &p {
                let d = (v - anchor).dot(n);
                require(
                    d.abs() <= eps || d.abs() > tol,
                    "Unresolved plane clearance.",
                )?;
                distances.push(if d.abs() <= eps { 0. } else { d });
            }
            if distances.iter().all(|&d| d == 0.) {
                require(
                    f.normal.cross(n).len() < ANGLE_TOL,
                    "Unresolved plane intersection.",
                )?;
                coplanar = Some(f.normal.dot(n) > 0.);
                continue;
            }
            if distances.iter().all(|&d| d <= 0.) {
                continue;
            }
            if distances.iter().all(|&d| d >= 0.) {
                if keep_outside {
                    patches.push(std::mem::take(&mut p));
                }
                p.clear();
                break;
            }
            let mut inside = Vec::new();
            let mut outside = Vec::new();
            for i in 0..p.len() {
                let j = (i + 1) % p.len();
                let (a, b) = (distances[i], distances[j]);
                if a <= 0. {
                    inside.push(p[i]);
                }
                if a >= 0. {
                    outside.push(p[i]);
                }
                if a * b < 0. {
                    let v = p[i] + (p[j] - p[i]) * (a / (a - b));
                    inside.push(v);
                    outside.push(v);
                }
            }
            if keep_outside {
                patches.push(outside)
            }
            p = inside;
            require(patches.len() < 8192, "Convex fragment limit reached.")?;
        }
        if p.is_empty() {
            continue;
        }
        let keep = match coplanar {
            Some(same) => {
                !second
                    && if op == Boolean::Difference {
                        !same
                    } else {
                        same
                    }
            }
            None => !keep_outside,
        };
        if keep {
            if second && op == Boolean::Difference {
                p.reverse()
            }
            patches.push(p)
        }
    }
    Ok(())
}

pub(crate) fn combine(
    a: &Boundary,
    b: &Boundary,
    op: Boolean,
    cancel: &AtomicBool,
) -> Result<Solid> {
    let tol = a.bounds().tol().max(b.bounds().tol());
    let (left, right) = (Stock::read(a, tol)?, Stock::read(b, tol)?);
    let mut pieces = Vec::new();
    fragments(&left, &right, op, false, tol, cancel, &mut pieces)?;
    fragments(&right, &left, op, true, tol, cancel, &mut pieces)?;
    require(!pieces.is_empty(), "Planar Boolean result is empty.")?;
    let vertices = pieces.iter().map(Vec::len).sum::<usize>();
    require(
        vertices <= 20_000,
        "Convex boundary exceeds stitching limit.",
    )?;
    let mut builder = Builder::with_capacity(vertices, pieces.len());
    let mut loops = Vec::new();
    let eps = left.eps.max(right.eps) * 2.;
    for face in pieces {
        let mut ids = Vec::new();
        for v in face {
            let id = if let Some(i) = builder
                .vertices
                .iter()
                .position(|&q| (q - v).max_abs() <= tol)
            {
                require(
                    (builder.vertices[i] - v).len() <= eps,
                    "Unresolved neighboring clip vertices.",
                )?;
                i
            } else {
                builder.vertices.push(v);
                builder.vertices.len() - 1
            };
            ids.push(id as u32);
        }
        loops.push(ids);
    }
    require(
        builder.vertices.len() * vertices <= 20_000_000,
        "Clipping stitch work limit reached.",
    )?;
    // Split surviving edges at all known stations before establishing twins.
    for ids in loops {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let mut split = Vec::new();
        for (i, &id) in ids.iter().enumerate() {
            split.push(id);
            let j = ids[(i + 1) % ids.len()];
            let start = builder.vertices[id as usize];
            let d = builder.vertices[j as usize] - start;
            let mut inserts = Vec::new();
            for (k, &p) in builder.vertices.iter().enumerate() {
                if k == id as usize || k == j as usize {
                    continue;
                }
                let v = p - start;
                let t = v.dot(d);
                if t > 0. && t < d.len2() && v.cross(d).len() <= tol * d.len() {
                    require(
                        v.cross(d).len() <= eps * d.len(),
                        "Unresolved clip junction.",
                    )?;
                    inserts.push((t, k as u32));
                }
            }
            inserts.sort_by(|a, b| a.0.total_cmp(&b.0));
            split.extend(inserts.into_iter().map(|v| v.1));
        }
        builder.face(split)
    }
    let shell = builder.finish()?;
    let v = shell.volume();
    let error = tol * (a.area() + b.area() + shell.area());
    let (lo, hi) = match op {
        Boolean::Union => (a.volume().max(b.volume()), a.volume() + b.volume()),
        Boolean::Difference => ((a.volume() - b.volume()).max(0.), a.volume()),
        Boolean::Intersection => (0., a.volume().min(b.volume())),
    };
    require(
        v >= lo - error && v <= hi + error,
        "Planar Boolean volume violates operand bounds.",
    )?;
    Ok(forge::planar(shell, None))
}
