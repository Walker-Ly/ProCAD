//! Analytic planar arrangements. Each input span is a line or a circular
//! arc in one quadrant. Splitting keeps that monotonicity for ray crossings.
use crate::{Error, Result, datum::*, forge::Boolean, require};
use std::{
    collections::BTreeMap,
    sync::atomic::{AtomicBool, Ordering},
};

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Arc2 {
    pub center: V2,
    pub radius: f64,
    pub ccw: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Span {
    pub a: V2,
    pub b: V2,
    pub arc: Option<Arc2>,
}

impl Span {
    pub fn line(a: V2, b: V2) -> Self {
        Self { a, b, arc: None }
    }
    // Adjacent patches with matching orientation share a physical face.
    pub fn same_support(self, other: Self) -> bool {
        match (self.arc, other.arc) {
            (Some(a), Some(b)) => a == b,
            (None, None) => {
                let a = self.b - self.a;
                let b = other.b - other.a;
                a.dot(b) > 0. && a.cross(b).abs() <= ANGLE_TOL * a.len() * b.len()
            }
            _ => false,
        }
    }
    pub fn reverse(self) -> Self {
        Self {
            a: self.b,
            b: self.a,
            arc: self.arc.map(|c| Arc2 { ccw: !c.ccw, ..c }),
        }
    }
    pub fn angle(self) -> f64 {
        if let Some(c) = self.arc {
            let a = self.a - c.center;
            let b = self.b - c.center;
            a.cross(b).atan2(a.dot(b))
        } else {
            0.
        }
    }
    pub fn length(self) -> f64 {
        self.arc.map_or_else(
            || (self.b - self.a).len(),
            |c| self.angle().abs() * c.radius,
        )
    }
    pub fn point(self, t: f64) -> V2 {
        if t == 0. {
            return self.a;
        }
        if t == 1. {
            return self.b;
        }
        match self.arc {
            Some(c) => c.center + (self.a - c.center).rotated((self.angle() * t).sin_cos()),
            None => self.a + (self.b - self.a) * t,
        }
    }
    pub fn derivative(self, t: f64) -> V2 {
        match self.arc {
            Some(c) => (self.point(t) - c.center).perp() * self.angle(),
            None => self.b - self.a,
        }
    }
    pub fn tangent(self, p: V2) -> V2 {
        match self.arc {
            Some(c) => (p - c.center).perp() * (if c.ccw { 1. } else { -1. }),
            None => self.b - self.a,
        }
    }
    // Green's theorem, translated to a nearby reference to avoid cancellation.
    pub fn integral(self, origin: V2) -> f64 {
        let theta = self.angle();
        let segment = if theta.abs() < 0.01 {
            theta.powi(3) * (1. / 6. - theta * theta * (1. / 120. - theta * theta / 5040.))
        } else {
            theta - theta.sin()
        };
        0.5 * (orient(origin, self.a, self.b)
            + self.arc.map_or(0., |c| c.radius * c.radius * segment))
    }
    fn within(self, p: V2, tol: f64) -> bool {
        let lo = self.a.min(self.b);
        let hi = self.a.max(self.b);
        p.x >= lo.x - tol && p.x <= hi.x + tol && p.y >= lo.y - tol && p.y <= hi.y + tol
    }
    pub(crate) fn distance(self, p: V2) -> f64 {
        let Some(c) = self.arc else {
            return point_segment_distance(p, self.a, self.b);
        };
        let delta = p - c.center;
        if delta.len2() > 0. {
            let q = c.center + delta * (c.radius / delta.len());
            if self.within(q, 0.) {
                return (delta.len() - c.radius).abs();
            }
        }
        (p - self.a).len().min((p - self.b).len())
    }
    pub fn crosses(self, p: V2) -> bool {
        if (self.a.y > p.y) == (self.b.y > p.y) {
            return false;
        }
        if let Some(c) = self.arc {
            let dy = (p.y - c.center.y).abs();
            let x = ((c.radius - dy).max(0.) * (c.radius + dy)).sqrt();
            let right = (self.a.x - c.center.x) + (self.b.x - c.center.x) > 0.;
            return (if right { x } else { -x }) > p.x - c.center.x;
        }
        (orient(self.a, self.b, p) > 0.) == (self.b.y > self.a.y)
    }
}
pub(crate) fn ring(center: V2, r: f64, ccw: bool) -> Vec<Span> {
    let x = V2::new(r, 0.);
    let y = x.perp();
    let p = [center + x, center + y, center - x, center - y];
    (0..4)
        .map(|i| {
            let s = Span {
                a: p[i],
                b: p[(i + 1) % 4],
                arc: Some(Arc2 {
                    center,
                    radius: r,
                    ccw: true,
                }),
            };
            if ccw { s } else { s.reverse() }
        })
        .collect()
}

#[derive(Clone, Debug)]
pub(crate) struct Loop {
    pub edges: Vec<Span>,
    pub area: f64,
}
impl Loop {
    pub fn contains(&self, p: V2) -> bool {
        self.edges
            .iter()
            .fold(false, |inside, e| inside ^ e.crosses(p))
    }
}
#[derive(Clone, Copy, Debug)]
pub(crate) struct Wall {
    pub edge: Span,
    pub low: f64,
    pub high: f64,
}

pub(crate) fn cuts(s: Span, t: Span, eps: f64) -> Result<Vec<V2>> {
    let mut points = Vec::new();
    let mut push = |p: V2| {
        if s.within(p, eps) && t.within(p, eps) {
            points.push(p);
        }
    };
    let mut tangent = false;
    match (s.arc, t.arc) {
        (None, None) => {
            let x = s.b - s.a;
            let y = t.b - t.a;
            let d = orient(V2::ZERO, x, y);
            if d == 0. {
                if orient(s.a, s.b, t.a) == 0. && orient(s.a, s.b, t.b) == 0. {
                    for p in [s.a, s.b, t.a, t.b] {
                        push(p)
                    }
                }
            } else {
                let a = orient(t.a, t.b, s.a) / d;
                let b = orient(s.a, s.b, t.a) / (-d);
                if a >= -eps / x.len()
                    && a <= 1. + eps / x.len()
                    && b >= -eps / y.len()
                    && b <= 1. + eps / y.len()
                {
                    let p = s.a + x * a;
                    require(
                        (p - (t.a + y * b)).len() <= eps,
                        "Ill-conditioned line intersection.",
                    )?;
                    push(p);
                }
            }
        }
        (Some(c), Some(k)) => {
            let v = k.center - c.center;
            let d = v.len();
            if c.center == k.center && c.radius == k.radius {
                for p in [s.a, s.b, t.a, t.b] {
                    push(p)
                }
            } else if d <= c.radius + k.radius + eps && d + eps >= (c.radius - k.radius).abs() {
                require(d > eps, "Unresolved concentric arcs.")?;
                let along = 0.5 * (d + (c.radius - k.radius) * (c.radius + k.radius) / d);
                let mid = c.center + v * (along / d);
                let h2 = (c.radius - along.abs()) * (c.radius + along.abs());
                if h2 <= eps * c.radius {
                    tangent = true;
                    push(mid);
                } else {
                    let off = v.perp() * (h2.sqrt() / d);
                    push(mid + off);
                    push(mid - off);
                }
            }
        }
        _ => {
            let (c, l) = if let Some(c) = s.arc {
                (c, t)
            } else {
                (t.arc.unwrap(), s)
            };
            let u = (l.b - l.a).unit()?;
            let h = (c.center - l.a).dot(u.perp());
            let mid = c.center - u.perp() * h;
            if (c.radius - h.abs()).abs() <= eps {
                tangent = true;
                push(mid)
            } else if h.abs() < c.radius {
                let offset = u * ((c.radius - h.abs()) * (c.radius + h.abs())).sqrt();
                push(mid + offset);
                push(mid - offset);
            }
        }
    }
    for &p in &points {
        require(
            p.valid() && s.distance(p) <= eps && t.distance(p) <= eps,
            "Unresolved trim intersection.",
        )?;
        if tangent {
            require(
                [s.a, s.b].contains(&p) && [t.a, t.b].contains(&p)
                    || [s.a, s.b]
                        .iter()
                        .any(|a| [t.a, t.b].contains(a) && (*a - p).len() <= eps),
                "Tangency or unresolved clearance at a trim.",
            )?;
        }
    }
    Ok(points)
}

fn bits(p: V2) -> [u64; 2] {
    [p.x, p.y].map(|x| if x == 0. { 0 } else { x.to_bits() })
}
pub(crate) fn loops(edges: Vec<Span>, tol: f64) -> Result<Vec<Loop>> {
    let mut index = BTreeMap::new();
    for (i, e) in edges.iter().enumerate() {
        require(
            index.insert(bits(e.a), i).is_none(),
            "Non-manifold contact at a trim vertex.",
        )?;
    }
    let mut result = Vec::new();
    for e in &edges {
        if !index.contains_key(&bits(e.a)) {
            continue;
        }
        let mut p = e.a;
        let mut area = Sum::default();
        let mut path = Vec::new();
        let mut perimeter = 0.;
        loop {
            let i = index
                .remove(&bits(p))
                .ok_or(Error::new("Unpaired trim endpoint."))?;
            let span = edges[i];
            area.add(span.integral(e.a));
            perimeter += span.length();
            path.push(span);
            p = span.b;
            if p == e.a {
                break;
            }
        }
        for i in 0..path.len() {
            let a = path[i];
            let b = path[(i + 1) % path.len()];
            let u = a.tangent(a.b).unit()?;
            let v = b.tangent(b.a).unit()?;
            require(
                u.dot(v) >= 0. || u.cross(v).abs() > ANGLE_TOL,
                "Pinched trim loop.",
            )?;
        }
        require(
            area.get().abs() > tol * perimeter * 0.5,
            "Unresolved trim area.",
        )?;
        result.push(Loop {
            edges: path,
            area: area.get(),
        });
    }
    Ok(result)
}

// All heights share one partition of the XY traces, including joints on
// internal shelves. The two bits record occupancy to the left and right.
pub(crate) struct Arrangement {
    pub edges: Vec<Span>,
    pub levels: Vec<f64>,
    pub states: Vec<Vec<u8>>,
}
impl Arrangement {
    pub fn new(
        left: &[Wall],
        right: &[Wall],
        op: Boolean,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        let all: Vec<_> = left.iter().chain(right).copied().collect();
        require(
            !all.is_empty() && all.len() <= 2048,
            "Trim arrangement exceeds 2048 input spans.",
        )?;
        let mut levels: Vec<_> = all.iter().flat_map(|s| [s.low, s.high]).collect();
        levels.sort_by(f64::total_cmp);
        levels.dedup();
        require(
            levels.windows(2).all(|z| z[1] - z[0] > tol),
            "Unresolved trim planes.",
        )?;
        let scale = all.iter().fold(1.0_f64, |scale, w| {
            scale.max(w.edge.a.max_abs()).max(w.edge.b.max_abs())
        });
        let roundoff = (32. * f64::EPSILON * scale).min(tol * 0.5);
        let mut nodes = Vec::<V2>::new();
        let snap = |p: V2, nodes: &mut Vec<V2>| -> Result<usize> {
            require(p.valid(), "Trim coordinate outside model range.")?;
            for (i, &q) in nodes.iter().enumerate() {
                if (p - q).max_abs() <= tol {
                    require(
                        (p - q).len() <= roundoff,
                        "Distinct trim points below resolution.",
                    )?;
                    return Ok(i);
                }
            }
            require(nodes.len() < 8192, "Trim vertex limit exceeded.")?;
            nodes.push(p);
            Ok(nodes.len() - 1)
        };
        let mut splits = Vec::new();
        for w in &all {
            splits.push(vec![
                snap(w.edge.a, &mut nodes)?,
                snap(w.edge.b, &mut nodes)?,
            ]);
        }
        let mut work = 0;
        for (i, a) in all.iter().enumerate() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            for (j, b) in all[..i].iter().enumerate() {
                let s = a.edge;
                let t = b.edge;
                let lo = s.a.min(s.b).max(t.a.min(t.b));
                let hi = s.a.max(s.b).min(t.a.max(t.b));
                if lo.x > hi.x + tol || lo.y > hi.y + tol {
                    continue;
                }
                for distance in [
                    s.distance(t.a),
                    s.distance(t.b),
                    t.distance(s.a),
                    t.distance(s.b),
                ] {
                    require(
                        distance > tol || distance <= roundoff,
                        "Unresolved clearance between trim spans.",
                    )?;
                }
                for p in cuts(s, t, tol)? {
                    work += 1;
                    require(work < 100_000, "Too many trim intersections.")?;
                    let id = snap(p, &mut nodes)?;
                    splits[i].push(id);
                    splits[j].push(id);
                }
            }
        }
        let mut atoms = BTreeMap::new();
        for (w, mut ids) in all.iter().zip(splits) {
            let e = w.edge;
            let t = |i: usize| (nodes[i] - e.a).dot(e.b - e.a);
            ids.sort_by(|&a, &b| t(a).total_cmp(&t(b)));
            ids.dedup();
            require(ids.len() >= 2, "Trim edge collapsed.")?;
            for pair in ids.windows(2) {
                let mut s = Span {
                    a: nodes[pair[0]],
                    b: nodes[pair[1]],
                    arc: e.arc,
                };
                if pair[1] < pair[0] {
                    s = s.reverse()
                }
                require(s.length() > tol, "Unresolved trim subdivision.")?;
                let circle = s.arc.map(|c| (bits(c.center), c.radius.to_bits()));
                atoms.insert((pair[0].min(pair[1]), pair[0].max(pair[1]), circle), s);
            }
        }
        let edges: Vec<_> = atoms.into_values().collect();
        require(
            edges.len() * levels.len() * all.len() <= 32_000_000,
            "Trim arrangement exceeds classification budget.",
        )?;
        let mut states = Vec::new();
        for z in levels.windows(2) {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let mut row = Vec::new();
            for &e in &edges {
                let p = e.point(0.5);
                let classify = |walls: &[Wall]| -> Result<u8> {
                    let mut sides = 0;
                    let mut inside = false;
                    for w in walls {
                        if w.low > z[0] || w.high < z[1] {
                            continue;
                        }
                        let s = w.edge;
                        if s.distance(p) <= tol {
                            let same = match (s.arc, e.arc) {
                                (None, None) => {
                                    s.distance(e.a) <= roundoff && s.distance(e.b) <= roundoff
                                }
                                (Some(a), Some(b)) => a.center == b.center && a.radius == b.radius,
                                _ => false,
                            };
                            require(same, "Coincident or unresolved trim curves.")?;
                            sides |= if s.tangent(p).dot(e.tangent(p)) > 0. {
                                1
                            } else {
                                2
                            };
                        } else {
                            inside ^= s.crosses(p)
                        }
                    }
                    Ok(if sides > 0 {
                        sides
                    } else if inside {
                        3
                    } else {
                        0
                    })
                };
                let (a, b) = (classify(left)?, classify(right)?);
                row.push(match op {
                    Boolean::Union => a | b,
                    Boolean::Intersection => a & b,
                    Boolean::Difference => a & !b,
                });
            }
            states.push(row);
        }
        Ok(Self {
            edges,
            levels,
            states,
        })
    }
    pub fn contours(&self, states: &[u8], tol: f64) -> Result<Vec<Loop>> {
        loops(
            self.edges
                .iter()
                .zip(states)
                .filter_map(|(&s, &v)| match v {
                    1 => Some(s),
                    2 => Some(s.reverse()),
                    _ => None,
                })
                .collect(),
            tol,
        )
    }
}
