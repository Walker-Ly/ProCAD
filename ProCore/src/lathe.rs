//! Oriented surfaces of revolution. Meridian contours are oriented with
//! material on their left. Negative loops bound voids within the section.
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
    trim::{Arrangement, Span, Wall},
};
use std::{f64::consts::PI, sync::atomic::AtomicBool};

#[derive(Clone, Debug)]
pub(crate) struct Lathe {
    pub origin: V3,
    pub axis: V3,
    pub wires: Vec<Vec<V2>>,
    pub shells: usize,
}
pub(crate) fn basis(z: V3) -> Result<(V3, V3)> {
    let x = if z.x.abs() < 0.75 { V3::X } else { V3::Y };
    let y = z.cross(x).unit()?;
    Ok((y.cross(z), y))
}

impl Lathe {
    pub fn bytes(&self) -> usize {
        self.wires.capacity() * size_of::<Vec<V2>>()
            + self
                .wires
                .iter()
                .map(|p| p.capacity() * size_of::<V2>())
                .sum::<usize>()
    }
    pub fn build(origin: V3, axis: V3, wires: Vec<Vec<V2>>) -> Result<Solid> {
        require(
            origin.valid() && axis.valid() && axis.len() > ABS_TOL,
            "Invalid rotation axis.",
        )?;
        let axis = axis.unit()?;
        let mut area = Sum::default();
        let mut volume = Sum::default();
        let mut bounds: Option<Bounds> = None;
        let mut shells = 0;
        let radial = V3::new(
            axis.y.hypot(axis.z),
            axis.x.hypot(axis.z),
            axis.x.hypot(axis.y),
        );
        for p in &wires {
            require(p.len() >= 3, "Degenerate meridian loop.")?;
            let mut contacts = 0;
            for (i, &a) in p.iter().enumerate() {
                let b = p[(i + 1) % p.len()];
                let c = origin + axis * a.y;
                let pair = Bounds::of(&[c - radial * a.x, c + radial * a.x])?;
                let eps = pair.tol();
                bounds = Some(bounds.map_or(pair, |v| v.union(pair)));
                require(
                    (a.x == 0. || a.x > eps) && (b - a).len() > eps,
                    "Unresolved meridian edge or negative radius.",
                )?;
                if a.x == 0. {
                    let prev = p[(i + p.len() - 1) % p.len()];
                    require(prev.x == 0. || b.x == 0., "Isolated axis contact.")?;
                    if b.x > 0. {
                        contacts += 1
                    }
                }
                area.add(PI * (a.x + b.x) * (b - a).len());
                volume.add(PI / 3. * orient(p[0], a, b) * (p[0].x + a.x + b.x));
            }
            shells += contacts.max(1);
        }
        let bounds = bounds.ok_or(Error::new("Boolean result is empty."))?;
        let volume = volume.get();
        let area = area.get();
        require(
            volume > bounds.tol() * area / 8.,
            "Unresolved rotated volume.",
        )?;
        Ok(Solid {
            shape: Shape::Lathe(Self {
                origin,
                axis,
                wires,
                shells,
            }),
            volume,
            area,
            bounds,
        })
    }
}
impl Solid {
    pub fn revolve_about(points: Vec<V2>, origin: V3, axis: V3) -> Result<Self> {
        let profile = crate::profile::Profile::new(points)?.into_points();
        Lathe::build(origin, axis, vec![profile])
    }
    pub fn cylinder_along(base: V3, axis: V3, radius: f64, height: f64, bore: f64) -> Result<Self> {
        require(
            radius > 0. && height > 0. && bore >= 0. && bore < radius,
            "Invalid cylinder dimensions.",
        )?;
        Self::revolve_about(
            vec![
                V2::new(bore, 0.),
                V2::new(radius, 0.),
                V2::new(radius, height),
                V2::new(bore, height),
            ],
            base,
            axis,
        )
    }
    pub(crate) fn spindle(&self) -> Option<(V3, V3, &[Vec<V2>])> {
        match &self.shape {
            Shape::Lathe(v) => Some((v.origin, v.axis, &v.wires)),
            Shape::Revolution { center, profile } => {
                Some((*center, V3::Z, std::slice::from_ref(profile)))
            }
            _ => None,
        }
    }
}

pub(crate) fn combine(a: &Solid, b: &Solid, op: Boolean, cancel: &AtomicBool) -> Result<Solid> {
    let (o, u, p) = a.spindle().unwrap();
    let (q, v, r) = b.spindle().unwrap();
    let tol = a.bounds().tol().max(b.bounds().tol());
    let offset = (q - o).dot(u);
    let sign = if u.dot(v) > 0. { 1. } else { -1. };
    require(
        (u - v * sign).len() <= 16. * f64::EPSILON && (q - o - u * offset).len() <= tol,
        "Revolutions require a common axis.",
    )?;
    let project = |wires: &[Vec<V2>], dz: f64, flip: f64| -> Vec<Wall> {
        let mut spans = Vec::new();
        for wire in wires {
            let at = |i: usize| V2::new(wire[i].x, dz + wire[i].y * flip);
            for i in 0..wire.len() {
                let s = Span::line(at(i), at((i + 1) % wire.len()));
                spans.push(Wall {
                    edge: if flip < 0. { s.reverse() } else { s },
                    low: 0.,
                    high: 1.,
                });
            }
        }
        spans
    };
    let partition = Arrangement::new(
        &project(p, 0., 1.),
        &project(r, offset, sign),
        op,
        tol,
        cancel,
    )?;
    let loops = partition.contours(&partition.states[0], tol)?;
    let wires = loops
        .iter()
        .map(|w| {
            let n = w.edges.len();
            (0..n)
                .filter_map(|i| {
                    let e = w.edges[i];
                    let prev = w.edges[(i + n - 1) % n];
                    (orient(prev.a, e.a, e.b) != 0.).then_some(e.a)
                })
                .collect()
        })
        .collect();
    Lathe::build(o, u, wires)
}

use crate::trim::{Arc2, Loop};
use std::f64::consts::TAU;

/// Meridian B-Rep with exact circular arcs. A circle on the axis generates
/// a spherical zone. A circle away from the axis generates a toroidal fillet.
#[derive(Clone, Debug)]
pub(crate) struct Orbit {
    pub origin: V3,
    pub axis: V3,
    pub loops: Vec<Loop>,
    pub shells: usize,
    pub max_r: f64,
    ball: Option<f64>,
}
pub(crate) fn measures(e: Span) -> (f64, f64) {
    // Integrals of 2π x ds and π x² dy over the oriented meridian.
    if let Some(c) = e.arc {
        let (a, r) = (c.center.x, c.radius);
        let s = (e.a.y - c.center.y) / r;
        let t = (e.b.y - c.center.y) / r;
        let d = e.angle();
        let cos_s = (e.a.x - a) / r;
        let cos_t = (e.b.x - a) / r;
        let dy = e.b.y - e.a.y;
        let area = TAU * r * (a * d + dy).abs();
        let volume = PI
            * (a * a * dy
                + a * r * r * (d + t * cos_t - s * cos_s)
                + r * r * dy * (1. - (s * s + s * t + t * t) / 3.));
        (area, volume)
    } else {
        let (a, b) = (e.a.x, e.b.x);
        (
            PI * (a + b) * e.length(),
            PI * (a * a + a * b + b * b) * (e.b.y - e.a.y) / 3.,
        )
    }
}

impl Orbit {
    pub fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.loops.capacity() * size_of::<Loop>()
            + self
                .loops
                .iter()
                .map(|w| w.edges.capacity() * size_of::<Span>())
                .sum::<usize>()
    }
    pub fn moved(&self, f: crate::rigid::Frame) -> Result<Solid> {
        Self::make(
            f.point(self.origin),
            f.normal(self.axis),
            self.loops.clone(),
            self.ball,
        )
    }
    fn make(o: V3, z: V3, loops: Vec<Loop>, ball: Option<f64>) -> Result<Solid> {
        require(
            o.valid() && !loops.is_empty(),
            "Empty or invalid rotational result.",
        )?;
        let z = z.unit()?;
        let radial = V3::new(z.y.hypot(z.z), z.x.hypot(z.z), z.x.hypot(z.y));
        let mut area = Sum::default();
        let mut volume = Sum::default();
        let mut shells = 0;
        let mut max_r = 0.0_f64;
        let mut bounds: Option<Bounds> = None;
        for w in &loops {
            let mut paths = 0;
            for (i, &e) in w.edges.iter().enumerate() {
                let p = e.a;
                let b = o + z * p.y;
                let extent = radial * p.x;
                let pair = Bounds::of(&[b - extent, b + extent])?;
                require(
                    p.x == 0. || p.x > pair.tol(),
                    "Unresolved or negative orbit radius.",
                )?;
                if p.x == 0. {
                    let prev = w.edges[(i + w.edges.len() - 1) % w.edges.len()];
                    require(
                        prev.a.x == 0. || e.b.x == 0.,
                        "Pinched surface on the axis.",
                    )?;
                    if e.b.x > 0. {
                        paths += 1
                    }
                }
                bounds = Some(bounds.map_or(pair, |bb| bb.union(pair)));
                if let Some(c) = e.arc {
                    // Each Cartesian support is linear in (radius,height).
                    // Its stationary point on a circle lies along this direction.
                    for k in 0..3 {
                        for sign in [-1., 1.] {
                            let direction = V2::new(radial.axis(k), sign * z.axis(k));
                            let q = c.center + direction * c.radius;
                            let l = e.a.min(e.b);
                            let h = e.a.max(e.b);
                            if q.x >= l.x && q.x <= h.x && q.y >= l.y && q.y <= h.y {
                                let v = o + z * q.y;
                                let extra = Bounds::of(&[v - radial * q.x, v + radial * q.x])?;
                                bounds = Some(bounds.unwrap().union(extra));
                            }
                        }
                    }
                }
                max_r = max_r.max(p.x);
                let (a, v) = measures(e);
                area.add(a);
                volume.add(v);
            }
            shells += paths.max(1);
        }
        let bounds = bounds.ok_or(Error::new("Empty rotational body."))?;
        let area = area.get();
        let volume = volume.get();
        require(
            area.is_finite()
                && volume.is_finite()
                && volume > area * bounds.tol() / 8.
                && volume <= bounds.volume() + area * bounds.tol(),
            "Invalid rotational measures.",
        )?;
        let shape = Self {
            origin: o,
            axis: z,
            loops,
            shells,
            max_r,
            ball,
        };
        Ok(Solid {
            shape: Shape::Orbit(Box::new(shape)),
            volume,
            area,
            bounds,
        })
    }
}
fn sphere_edges(r: f64) -> Vec<Span> {
    let [a, b, c] = [V2::new(0., -r), V2::new(r, 0.), V2::new(0., r)];
    let arc = Some(Arc2 {
        center: V2::ZERO,
        radius: r,
        ccw: true,
    });
    vec![
        Span { a, b, arc },
        Span { a: b, b: c, arc },
        Span::line(c, a),
    ]
}

impl Solid {
    pub fn sphere(center: V3, radius: f64) -> Result<Self> {
        require(
            center.valid() && valid(radius) && radius > ABS_TOL,
            "Invalid sphere.",
        )?;
        let wires = crate::trim::loops(sphere_edges(radius), ABS_TOL)?;
        Orbit::make(center, V3::Z, wires, Some(radius))
    }
    /// Select circular rims by their (radius, axial station) in the
    /// original meridian. Each selection has its own tangent arc radius.
    pub fn fillet_rims(&self, rims: &[(V2, f64)], cancel: &AtomicBool) -> Result<Self> {
        let (o, z, [wire]) = self
            .spindle()
            .ok_or(Error::new("A revolved solid is required."))?
        else {
            return Err(Error::new("Select rims on a single meridian loop."));
        };
        let tol = self.bounds().tol();
        let profile = crate::profile::Profile::checked(wire.clone(), tol)?;
        let mut radii = vec![0.; wire.len()];
        require(
            !rims.is_empty() && rims.len() <= wire.len(),
            "Invalid rim count.",
        )?;
        for &(p, r) in rims {
            let i = profile
                .points()
                .iter()
                .position(|&q| (p - q).len() <= tol)
                .ok_or(Error::new("Missing circular edge."))?;
            require(
                p.x > tol && radii[i] == 0. && valid(r) && r > tol,
                "Invalid circular edge or blend radius.",
            )?;
            radii[i] = r;
        }
        let (walls, _) = crate::blend::blend_profile(
            &profile,
            &radii,
            0.,
            1.,
            tol,
            32. * f64::EPSILON * self.bounds().span().max_abs().max(1.),
            cancel,
        )?;
        let arr = Arrangement::new(&walls, &[], Boolean::Union, tol, cancel)?;
        let loops = arr.contours(&arr.states[0], tol)?;
        require(loops.len() == 1, "Invalid rim trim.")?;
        Orbit::make(o, z, loops, None)
    }
}

pub(crate) fn orbit_boolean(
    a: &Solid,
    b: &Solid,
    op: Boolean,
    cancel: &AtomicBool,
) -> Result<Solid> {
    let read = |s: &Solid| -> Result<(V3, V3, bool, Vec<Span>)> {
        if let Shape::Orbit(q) = &s.shape {
            return Ok((
                q.origin,
                q.axis,
                q.ball.is_some(),
                q.loops
                    .iter()
                    .flat_map(|w| w.edges.iter().copied())
                    .collect(),
            ));
        }
        let (o, z, wires) = s
            .spindle()
            .ok_or(Error::new("Orbit requires a rotational operand."))?;
        let edges = wires
            .iter()
            .flat_map(|w| {
                w.iter()
                    .enumerate()
                    .map(|(i, &a)| Span::line(a, w[(i + 1) % w.len()]))
            })
            .collect();
        Ok((o, z, false, edges))
    };
    let (o, u, ball_a, p) = read(a)?;
    let (q, v, ball_b, r) = read(b)?;
    let d = q - o;
    let tol = a.bounds().tol().max(b.bounds().tol());
    let axis = if !ball_a {
        u
    } else if !ball_b {
        v
    } else if o == q {
        V3::Z
    } else {
        require(d.len() > tol, "Unresolved sphere center separation.")?;
        d.unit()?
    };
    let roundoff = 32. * f64::EPSILON * o.max_abs().max(q.max_abs()).max(1.);
    require(
        d.cross(axis).len() <= roundoff
            && (ball_a || ball_b || u.cross(v).len() <= 16. * f64::EPSILON),
        "Curved meridians require a shared revolution axis.",
    )?;
    let project = |spans: Vec<Span>, dz: f64, flip: bool| -> Vec<Wall> {
        let map = |p: V2| V2::new(p.x, if flip { dz - p.y } else { dz + p.y });
        spans
            .into_iter()
            .map(|e| {
                let (a, b) = if flip {
                    (map(e.b), map(e.a))
                } else {
                    (map(e.a), map(e.b))
                };
                let arc = e.arc.map(|c| Arc2 {
                    center: map(c.center),
                    ..c
                });
                Wall {
                    edge: Span { a, b, arc },
                    low: 0.,
                    high: 1.,
                }
            })
            .collect()
    };
    let arr = Arrangement::new(
        &project(p, 0., false),
        &project(r, d.dot(axis), !ball_b && v.dot(axis) < 0.),
        op,
        tol,
        cancel,
    )?;
    let loops = arr.contours(&arr.states[0], tol)?;
    Orbit::make(o, axis, loops, None)
}
