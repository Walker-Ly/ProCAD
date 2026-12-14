//! Crossings of finite circular cylinders. x is distance along the common
//! perpendicular. At each x the radial coordinates s,t form a rectangle in
//! the (generally oblique) basis of the two axes. Both faces evaluate the
//! same four analytic intersection branches. No mesh enters the integrals.
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
};
use std::{
    f64::consts::{FRAC_PI_2, TAU},
    sync::atomic::{AtomicBool, Ordering},
};

#[derive(Clone, Copy, Debug)]
pub(crate) struct Tube {
    pub base: V3,
    pub axis: V3,
    pub radius: f64,
    pub height: f64,
}
impl Tube {
    pub fn read(s: &Solid) -> Result<Self> {
        let (center, axis, wires) = s.spindle().ok_or(Error::new("Expected a cylinder."))?;
        let p = &wires[0];
        let r = p.iter().map(|v| v.x).fold(0., f64::max);
        let lo = p.iter().map(|v| v.y).fold(f64::INFINITY, f64::min);
        let hi = p.iter().map(|v| v.y).fold(f64::NEG_INFINITY, f64::max);
        require(
            wires.len() == 1
                && p.len() == 4
                && p.iter().enumerate().all(|(i, a)| {
                    let b = p[(i + 1) % 4];
                    (a.x == 0. || a.x == r)
                        && (a.y == lo || a.y == hi)
                        && (a.x == b.x || a.y == b.y)
                }),
            "Crossing requires two solid circular cylinders.",
        )?;
        Ok(Self {
            base: center + axis * lo,
            axis,
            radius: r,
            height: hi - lo,
        })
    }
}

#[derive(Clone, Debug)]
pub(crate) struct Crossing {
    pub cylinders: [Tube; 2],
    pub op: Boolean,
    pub normal: V3,
    pub origin: V3,
    pub shift: f64,
    pub axial: [f64; 2],
    pub sine: f64,
    pub cosine: f64,
    pub range: [f64; 2],
    pub interior: [f64; 2],
    pub lengths: [f64; 2],
}

impl Crossing {
    pub fn center(&self, i: usize) -> f64 {
        if i == 0 { 0. } else { self.shift }
    }
    pub fn interval(&self, i: usize) -> [f64; 2] {
        let c = self.center(i);
        let r = self.cylinders[i].radius;
        [c - r, c + r]
    }
    pub fn half(&self, i: usize, x: f64) -> f64 {
        let [a, b] = self.interval(i);
        ((x - a).max(0.) * (b - x).max(0.)).sqrt()
    }
    pub fn point(&self, x: f64, s: f64, t: f64) -> V3 {
        self.origin
            + self.normal * x
            + (self.cylinders[1].axis * s + self.cylinders[0].axis * t) / self.sine
    }
    pub fn branch(&self, x: f64, a: f64, b: f64) -> V3 {
        self.point(x, a * self.half(0, x), b * self.half(1, x))
    }
    // x=lo+span*sin²(theta) removes the endpoint square-root singularities.
    // Integrands: volume, two interior areas, lengths of the two branch pairs.
    fn values(&self, theta: f64) -> [f64; 5] {
        let [lo, hi] = self.range;
        let span = hi - lo;
        let (s, c) = if theta == FRAC_PI_2 {
            (1., 0.)
        } else {
            theta.sin_cos()
        };
        let dx = 2. * span * s * c;
        let x = lo + span * s * s;
        let radial = |i| {
            let [l, h] = self.interval(i);
            let u = lo - l + span * s * s;
            let v = h - hi + span * c * c;
            let ratio = 2.
                * (if l == lo { 1. } else { span * s * s / u }).sqrt()
                * (if h == hi { 1. } else { span * c * c / v }).sqrt();
            ((u * v).sqrt(), ratio, -(x - self.center(i)) * ratio)
        };
        let (a, ua, da) = radial(0);
        let (b, ub, db) = radial(1);
        let speed = |sign: f64| {
            (dx * dx + ((da + self.cosine * db * sign) / self.sine).powi(2) + db * db).sqrt()
        };
        [
            4. * a * b * dx / self.sine,
            4. * self.cylinders[0].radius * b * ua / self.sine,
            4. * self.cylinders[1].radius * a * ub / self.sine,
            speed(1.),
            speed(-1.),
        ]
    }
    fn integrals(&self, cancel: &AtomicBool) -> Result<[f64; 5]> {
        let mut stack = vec![(0., FRAC_PI_2, 0)];
        let mut total = [Sum::default(); 5];
        let mut steps = 0;
        while let Some((l, h, depth)) = stack.pop() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            steps += 1;
            require(
                depth <= 25 && steps < 80000,
                "Crossing integration did not converge.",
            )?;
            let w = (h - l) / 4.;
            let [a, b, c, d, e] = [l, l + w, l + 2. * w, l + 3. * w, h].map(|v| self.values(v));
            let mut estimate = [0.; 5];
            let mut done = true;
            for j in 0..5 {
                let coarse = 2. * w / 3. * (a[j] + 4. * c[j] + e[j]);
                let fine = w / 3. * (a[j] + 4. * b[j] + 2. * c[j] + 4. * d[j] + e[j]);
                let delta = (fine - coarse) / 15.;
                estimate[j] = fine + delta;
                done &= delta.abs() <= 2e-11 * fine.abs() + 1e-14 * w;
            }
            if done {
                for i in 0..5 {
                    total[i].add(estimate[i]);
                }
            } else {
                let mid = (l + h) / 2.;
                stack.extend([(l, mid, depth + 1), (mid, h, depth + 1)]);
            }
        }
        Ok(total.map(Sum::get))
    }
    fn overlap_bounds(&self, eps: f64) -> Bounds {
        // Maximize a concave support function for each of the six directions.
        let support = |direction: V3| {
            let f = |x| {
                self.normal.dot(direction) * x
                    + (self.cylinders[1].axis.dot(direction).abs() * self.half(0, x)
                        + self.cylinders[0].axis.dot(direction).abs() * self.half(1, x))
                        / self.sine
            };
            let [mut l, mut h] = self.range;
            for _ in 0..100 {
                let d = (h - l) / 3.;
                if f(l + d) < f(h - d) { l += d } else { h -= d }
            }
            self.origin.dot(direction) + f(l).max(f(h)) + eps
        };
        Bounds {
            lo: -V3::new(support(-V3::X), support(-V3::Y), support(-V3::Z)),
            hi: V3::new(support(V3::X), support(V3::Y), support(V3::Z)),
        }
    }
}

pub(crate) fn combine(a: &Solid, b: &Solid, op: Boolean, cancel: &AtomicBool) -> Result<Solid> {
    let cylinders = [Tube::read(a)?, Tube::read(b)?];
    let [p, q] = cylinders;
    let u = p.axis;
    let v = q.axis;
    let cosine = u.dot(v);
    let sine = u.cross(v).len();
    require(sine > 1e-6, "Unresolved angle between axes.")?;
    let normal = u.cross(v) / sine;
    let delta = q.base - p.base;
    let eps = a.bounds().tol().max(b.bounds().tol());
    let ta = delta.dot(v.cross(normal)) / sine;
    let tb = delta.dot(u.cross(normal)) / sine;
    let origin = p.base + u * ta;
    let shift = delta.dot(normal);
    require(
        (origin + normal * shift - (q.base + v * tb)).len() < eps,
        "Unresolved common perpendicular.",
    )?;
    let mut shape = Crossing {
        cylinders,
        op,
        normal,
        origin,
        shift,
        axial: [ta, tb],
        sine,
        cosine,
        range: [0.; 2],
        interior: [0.; 2],
        lengths: [0.; 2],
    };
    let [al, ah] = shape.interval(0);
    let [bl, bh] = shape.interval(1);
    let lo = al.max(bl);
    let hi = ah.min(bh);
    require(hi - lo > eps, "Crossing has no resolved positive overlap.")?;
    for (i, tube) in cylinders.iter().enumerate() {
        let center = shape.axial[i];
        require(
            center.min(tube.height - center) * sine
                > cylinders[1 - i].radius + cosine.abs() * tube.radius + eps,
            "Extend both cylinders beyond the entire intersection. End-cap crossings are unsupported.",
        )?;
    }
    for (x, y) in [(al, bl), (ah, bh)] {
        require(
            x == y || (x - y).abs() > eps,
            "Unresolved tangency at a crossing.",
        )?;
        require(
            x != y || op != Boolean::Difference,
            "Subtraction would create a pinched contact.",
        )?;
    }
    shape.range = [lo, hi];
    let [overlap, sa, sb, l0, l1] = shape.integrals(cancel)?;
    shape.interior = [sa, sb];
    shape.lengths = [l0, l1];
    require(
        overlap > 0.
            && overlap < a.volume().min(b.volume())
            && sa > 0.
            && sb > 0.
            && sa < TAU * p.radius * p.height
            && sb < TAU * q.radius * q.height,
        "Invalid cylinder overlap measures.",
    )?;
    let (volume, area, bounds) = match op {
        Boolean::Union => (
            a.volume() + b.volume() - overlap,
            a.area() + b.area() - sa - sb,
            a.bounds().union(b.bounds()),
        ),
        Boolean::Intersection => (overlap, sa + sb, shape.overlap_bounds(eps)),
        Boolean::Difference => (a.volume() - overlap, a.area() - sa + sb, a.bounds()),
    };
    require(
        bounds.lo.valid()
            && bounds.hi.valid()
            && volume.is_finite()
            && area.is_finite()
            && volume > area * eps / 8.,
        "Unresolved cylinder intersection.",
    )?;
    Ok(Solid {
        shape: Shape::Crossing(Box::new(shape)),
        volume,
        area,
        bounds,
    })
}
