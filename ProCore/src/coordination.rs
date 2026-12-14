//! Clearance. Volumetric interference, including yawed members and wall
//! openings. No triangle collision or bounding-box proxy is accepted.
use crate::{
    Result,
    datum::*,
    forge::Solid,
    relay::{Recipe, Scene},
    require,
};
use std::sync::atomic::{AtomicBool, Ordering};

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct Clash {
    pub left: u32,
    pub right: u32,
    pub volume: f64,
}
#[derive(Default, Debug)]
pub struct Report {
    pub pairs: Vec<Clash>,
    pub excluded: Vec<u32>,
    pub checked: u32,
    pub unresolved: u32,
}
struct Cells {
    pose: Placement,
    boxes: Vec<Bounds>,
}
impl Cells {
    fn new(scene: &Scene, i: usize, cancel: &AtomicBool) -> Result<Option<Self>> {
        let node = &scene.nodes[i];
        let solid = &scene.bodies[i].solid;
        if let Ok(boxes) = solid.boxes() {
            return Ok(Some(Self {
                pose: Placement::default(),
                boxes: boxes.to_vec(),
            }));
        }
        let identity = Placement::default();
        let local = match &node.recipe {
            Recipe::Block(size) => Solid::block(*size, identity)?,
            Recipe::Wall(size, o) => Solid::wall(*size, o, identity, cancel)?,
            Recipe::Girder(size, web, flange) => {
                Solid::girder(*size, *web, *flange, identity, cancel)?
            }
            Recipe::Shell(size, t) => Solid::shell(*size, *t, identity)?,
            _ => return Ok(None),
        };
        Ok(Some(Self {
            pose: node.pose,
            boxes: local.boxes()?.to_vec(),
        }))
    }
}
fn xy_box(pose: Placement, b: Bounds) -> [V2; 4] {
    let (lo, hi) = (b.lo, b.hi);
    [lo.xy(), V2::new(hi.x, lo.y), hi.xy(), V2::new(lo.x, hi.y)].map(|p| pose.apply(p.at(0.)).xy())
}

/// Clip a convex quadrilateral by four oriented half planes. At most eight
/// vertices survive. No heap allocation is needed in the narrow phase.
fn plan_area(a: [V2; 4], b: [V2; 4]) -> f64 {
    let mut input = [V2::ZERO; 12];
    let mut output = input;
    input[..4].copy_from_slice(&a);
    let mut n = 4;
    for k in 0..4 {
        let x = b[k];
        let y = b[(k + 1) % 4];
        let mut count = 0;
        let mut prev = input[n - 1];
        let mut h = orient(x, y, prev);
        for &p in &input[..n] {
            let d = orient(x, y, p);
            if (d > 0. && h < 0.) || (d < 0. && h > 0.) {
                output[count] = prev + (p - prev) * (h / (h - d));
                count += 1;
            }
            if d >= 0. {
                output[count] = p;
                count += 1;
            }
            prev = p;
            h = d;
        }
        if count < 3 {
            return 0.;
        }
        n = count;
        std::mem::swap(&mut input, &mut output);
    }
    let mut twice = Sum::default();
    for k in 1..n - 1 {
        twice.add(orient(input[0], input[k], input[k + 1]));
    }
    twice.get().abs() * 0.5
}

enum Overlap {
    Separated,
    Unresolved,
    Volume(f64),
}
fn overlap(a: Bounds, p: Placement, b: Bounds, q: Placement, tol: f64) -> Overlap {
    let z0 = (a.lo.z * p.scale + p.origin.z).max(b.lo.z * q.scale + q.origin.z);
    let z1 = (a.hi.z * p.scale + p.origin.z).min(b.hi.z * q.scale + q.origin.z);
    let dz = z1 - z0;
    if dz <= 0. {
        return Overlap::Separated;
    }
    let (area, width) = if p == Placement::default() && q == Placement::default() {
        let d = a.hi.min(b.hi) - a.lo.max(b.lo);
        if d.x <= 0. || d.y <= 0. {
            return Overlap::Separated;
        }
        (d.x * d.y, d.x.min(d.y))
    } else {
        let (a, b) = (xy_box(p, a), xy_box(q, b));
        let mut width = f64::INFINITY;
        for direction in [p.rotation(), q.rotation()] {
            let (s, c) = direction;
            let x = V2::new(c, s);
            for axis in [x, x.perp()] {
                let interval = |points: &[V2; 4]| {
                    let distances = points.map(|v| (v - a[0]).dot(axis));
                    (
                        distances.into_iter().fold(f64::INFINITY, f64::min),
                        distances.into_iter().fold(f64::NEG_INFINITY, f64::max),
                    )
                };
                let (l, h) = interval(&a);
                let (u, v) = interval(&b);
                let span = h.min(v) - l.max(u);
                if span <= 0. {
                    return Overlap::Separated;
                }
                width = width.min(span);
            }
        }
        (plan_area(a, b), width)
    };
    if !area.is_finite() || width.min(dz) <= tol || area <= tol * tol {
        Overlap::Unresolved
    } else {
        Overlap::Volume(area * dz)
    }
}
impl Scene {
    /// Sweep and prune bounds along X, then intersect disjoint local cells.
    pub fn clashes(&self, mask: &[u8], cancel: &AtomicBool) -> Result<Report> {
        require(
            mask.len() == self.bodies.len(),
            "Invalid interference scope.",
        )?;
        let mut report = Report::default();
        let mut parts = Vec::new();
        for (i, &visible) in mask.iter().enumerate() {
            if visible == 0 {
                continue;
            }
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            if let Some(part) = Cells::new(self, i, cancel)? {
                parts.push((i, self.bodies[i].solid.bounds(), part));
            } else {
                report.excluded.push(i as u32);
            }
        }
        parts.sort_by(|a, b| a.1.lo.x.total_cmp(&b.1.lo.x));
        let mut comparisons = 0_usize;
        for (i, (index, a, l)) in parts.iter().enumerate() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            for (j, b, r) in &parts[i + 1..] {
                if b.lo.x >= a.hi.x {
                    break;
                }
                if b.hi.y <= a.lo.y || b.lo.y >= a.hi.y || b.hi.z <= a.lo.z || b.lo.z >= a.hi.z {
                    continue;
                }
                let tol = a.tol().max(b.tol());
                let mut volume = Sum::default();
                let mut uncertain = false;
                comparisons += l.boxes.len() * r.boxes.len();
                require(
                    comparisons <= 8_000_000,
                    "Interference test exceeds eight million cell pairs. Isolate a smaller scope.",
                )?;
                for &left in &l.boxes {
                    require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                    for &right in &r.boxes {
                        match overlap(left, l.pose, right, r.pose, tol) {
                            Overlap::Separated => {}
                            Overlap::Unresolved => uncertain = true,
                            Overlap::Volume(v) => volume.add(v),
                        }
                    }
                }
                report.checked += 1;
                if uncertain {
                    report.unresolved += 1;
                    continue;
                }
                if volume.get() > 0. {
                    require(
                        report.pairs.len() < 100000,
                        "More than 100,000 interferences. Isolate fewer components.",
                    )?;
                    report.pairs.push(Clash {
                        left: *index as u32,
                        right: *j as u32,
                        volume: volume.get(),
                    });
                }
            }
        }
        report.pairs.sort_by(|a, b| b.volume.total_cmp(&a.volume));
        Ok(report)
    }
}
