//! Exact oblique elliptical trims on convex polyhedra. Each accepted port
//! is bounded by two planes. Their order must be strict over the whole disk.
use crate::{
    Error, Result,
    boundary::Boundary,
    crossing::Tube,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
};
use std::{
    f64::consts::{PI, TAU},
    sync::atomic::{AtomicBool, Ordering},
};

#[derive(Clone, Copy, Debug)]
pub(crate) struct End {
    pub t: f64,
    pub normal: V3,
    pub host: Option<usize>,
}
#[derive(Clone, Copy, Debug)]
pub(crate) struct Segment {
    pub tube: Tube,
    pub ends: [End; 2],
    pub inward: bool,
}
#[derive(Clone, Debug)]
pub(crate) struct Ports {
    pub stock: Option<Boundary>,
    pub segments: Vec<Segment>,
}
impl Ports {
    pub fn bytes(&self) -> usize {
        self.stock.as_ref().map_or(0, Boundary::byte_size)
            + self.segments.capacity() * size_of::<Segment>()
    }
    pub fn shells(&self) -> usize {
        if self.stock.is_none() {
            return self.segments.len();
        }
        1 + self
            .segments
            .iter()
            .filter(|s| s.ends.iter().all(|e| e.host.is_none()))
            .count()
    }
}
impl Segment {
    pub fn center(&self, k: usize) -> V3 {
        self.tube.base + self.tube.axis * self.ends[k].t
    }
    pub fn rim(&self, k: usize, radial: V3) -> V3 {
        let n = self.ends[k].normal;
        let u = self.tube.axis;
        self.center(k) + (radial - u * (n.dot(radial) / n.dot(u))) * self.tube.radius
    }
    pub fn stretch(&self, k: usize) -> f64 {
        1. / self.ends[k].normal.dot(self.tube.axis).abs()
    }
    pub fn disk(&self, k: usize) -> f64 {
        PI * self.tube.radius.powi(2) * self.stretch(k)
    }
    pub fn lateral(&self) -> f64 {
        TAU * self.tube.radius * (self.ends[1].t - self.ends[0].t)
    }
    fn volume(&self) -> f64 {
        self.lateral() * self.tube.radius / 2.
    }
    fn range(&self, k: usize, dir: V3) -> f64 {
        let axis = self.tube.axis;
        let n = self.ends[k].normal;
        (dir - n * (axis.dot(dir) / axis.dot(n))).len() * self.tube.radius
    }
    fn bounds(&self) -> Result<Bounds> {
        let mut b = Bounds::point(self.center(0));
        for k in 0..2 {
            let r = [V3::X, V3::Y, V3::Z].map(|dir| self.range(k, dir));
            let delta = V3::new(r[0], r[1], r[2]);
            b = b.union(Bounds::of(&[
                self.center(k) - delta,
                self.center(k) + delta,
            ])?);
        }
        Ok(b)
    }
    // A separating projection is sufficient. Reject uncertain pairs.
    fn separated(&self, b: &Self, tol: f64) -> bool {
        let d = self.center(0) - b.center(0);
        let a = self.tube.axis;
        let u = b.tube.axis;
        [a, u, a.cross(u), d - a * d.dot(a), d - u * d.dot(u)]
            .into_iter()
            .any(|dir| {
                let Ok(v) = dir.unit() else { return false };
                let range = |s: &Self| {
                    let mut lo = f64::INFINITY;
                    let mut hi = -lo;
                    for i in 0..2 {
                        let p = (s.center(i) - self.center(0)).dot(v);
                        let r = s.range(i, v);
                        lo = lo.min(p - r);
                        hi = hi.max(p + r);
                    }
                    (lo, hi)
                };
                let (l, h) = range(self);
                let (x, y) = range(b);
                l > y + tol || x > h + tol
            })
    }

    pub fn perimeter(&self, k: usize) -> Result<f64> {
        // Composite Simpson over one smooth quadrant. Double the number
        // of panels until successive perimeter estimates agree.
        let ratio = self.stretch(k);
        let mut prev = 0.;
        for power in 3..=15 {
            let n = 1usize << power;
            let step = PI * 0.5 / n as f64;
            let mut total = Sum::default();
            for i in 0..=n {
                let (s, c) = (step * i as f64).sin_cos();
                let weight = if i == 0 || i == n {
                    1.
                } else if i % 2 == 0 {
                    2.
                } else {
                    4.
                };
                total.add(weight * (s * ratio).hypot(c));
            }
            let len = 4. * step * self.tube.radius * total.get() / 3.;
            if (prev - len).abs() <= len * 1e-11 {
                return Ok(len);
            }
            prev = len;
        }
        Err(Error::new("Ellipse length did not converge."))
    }
}

fn clipped(stock: &Boundary, t: Tube, tol: f64, cancel: &AtomicBool) -> Result<Segment> {
    require(
        stock.shells() == 1 && stock.faces().len() * stock.vertices().len() <= 4_000_000,
        "Expected bounded convex stock.",
    )?;
    let mut ends = [
        End {
            t: 0.,
            normal: -t.axis,
            host: None,
        },
        End {
            t: t.height,
            normal: t.axis,
            host: None,
        },
    ];
    let anchor = |i: usize| {
        stock.vertices()[stock.half_edges()[stock.faces()[i].first as usize].start as usize]
    };
    for (i, f) in stock.faces().iter().enumerate() {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let a = anchor(i);
        require(
            stock
                .vertices()
                .iter()
                .all(|&p| (p - a).dot(f.normal) <= tol),
            "Angled bores require convex stock.",
        )?;
        let dot = t.axis.dot(f.normal);
        if dot.abs() < ANGLE_TOL {
            continue;
        }
        let k = usize::from(dot > 0.);
        let z = (a - t.base).dot(f.normal) / dot;
        let gap = (z - ends[k].t) * dot.signum();
        if gap <= 0. {
            require(gap == 0. || gap.abs() > tol, "Unresolved stock clearance.")?;
            ends[k] = End {
                t: z,
                normal: f.normal,
                host: Some(i),
            };
        }
    }
    let s = Segment {
        tube: t,
        ends,
        inward: false,
    };
    for k in 0..2 {
        let cut = ends[k];
        require(
            cut.normal.dot(t.axis).abs() > 1e-6,
            "Unresolved grazing cut.",
        )?;
        let margin = s.range(k, t.axis);
        let clearance = if k == 0 { cut.t } else { t.height - cut.t };
        require(
            cut.host.is_none() || clearance > margin + tol || (clearance == 0. && margin == 0.),
            "Cylinder end partially crosses a face.",
        )?;
        for (i, f) in stock.faces().iter().enumerate() {
            if cut.host == Some(i) {
                continue;
            }
            let slack = (anchor(i) - s.center(k)).dot(f.normal) - s.range(k, f.normal);
            require(
                slack > tol,
                "Ellipse reaches another face or has unresolved clearance.",
            )?;
        }
    }
    require(
        s.ends[1].t - s.ends[0].t > tol,
        "Cylinder misses the solid.",
    )?;
    Ok(s)
}
pub(crate) fn combine(
    stock: &Solid,
    cutter: &Solid,
    op: Boolean,
    reversed: bool,
    cancel: &AtomicBool,
) -> Result<Solid> {
    let tube = Tube::read(cutter)?;
    let tol = stock.bounds().tol().max(cutter.bounds().tol());
    let rebuilt;
    let bore;
    let (boundary, previous) = match &stock.shape {
        Shape::Bored {
            center,
            radius,
            base,
            top,
        } if op == Boolean::Difference && !reversed => {
            // Recover the original stock and planar hosts without reading display geometry.
            rebuilt = crate::ortho::construct(&[stock.bounds()], &[], Boolean::Union, cancel)?.0;
            let t = Tube {
                base: center.at(*base),
                axis: V3::Z,
                radius: *radius,
                height: top - base,
            };
            let mut existing = clipped(&rebuilt, t, tol, cancel)?;
            existing.inward = true;
            bore = [existing];
            (&rebuilt, bore.as_slice())
        }
        Shape::Planar { boundary, .. } => (boundary, &[][..]),
        Shape::Ports(p)
            if op == Boolean::Difference && !reversed && p.segments.iter().all(|s| s.inward) =>
        {
            (
                p.stock
                    .as_ref()
                    .ok_or(Error::new("Expected planar host."))?,
                p.segments.as_slice(),
            )
        }
        _ => return Err(Error::new("Unsupported stock for a planar port.")),
    };
    let mut cut = clipped(boundary, tube, tol, cancel)?;
    let keep = op != Boolean::Intersection && !(op == Boolean::Difference && reversed);
    let mut segments = previous.to_vec();
    if op == Boolean::Intersection {
        for e in &mut cut.ends {
            e.host = None;
        }
        segments.push(cut);
    } else if op == Boolean::Difference && !reversed {
        require(
            previous.len() < 128 && previous.iter().all(|s| s.separated(&cut, tol)),
            "Intersecting bores or port limit reached.",
        )?;
        cut.inward = true;
        segments.push(cut);
    } else {
        for k in 0..2 {
            let mut plane = cut.ends[k];
            let end = if k == 0 { 0. } else { tube.height };
            if plane.t == end {
                continue;
            }
            require(plane.host.is_some(), "Undefined clipped cylinder end.")?;
            if !keep {
                plane.host = None
            }
            plane.normal = -plane.normal;
            let mut part = cut;
            part.ends[k] = End {
                t: end,
                normal: tube.axis * if k == 0 { -1. } else { 1. },
                host: None,
            };
            part.ends[1 - k] = plane;
            segments.push(part);
        }
    }
    let mut volume = Sum::default();
    let mut area = Sum::default();
    let mut bounds = None;
    if keep {
        area.add(boundary.area());
        volume.add(boundary.volume());
        bounds = Some(boundary.bounds());
    }
    for s in &segments {
        let b = s.bounds()?;
        bounds = Some(bounds.map_or(b, |x| x.union(b)));
        volume.add(if s.inward { -s.volume() } else { s.volume() });
        area.add(s.lateral());
        for k in 0..2 {
            area.add(s.disk(k) * if s.ends[k].host.is_some() { -1. } else { 1. });
        }
    }
    let bounds = bounds.ok_or(Error::new("Boolean result is empty."))?;
    let area = area.get();
    let volume = volume.get();
    require(
        volume > tol * area / 8. && area > tol * tol,
        "Unresolved port volume.",
    )?;
    Ok(Solid {
        shape: Shape::Ports(Ports {
            stock: keep.then(|| boundary.clone()),
            segments,
        }),
        area,
        volume,
        bounds,
    })
}
