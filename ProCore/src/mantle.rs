//! Mantle. Trim networks on ordered rational surfaces over a common
//! injective XY projection. UV arrangements and area integration operate
//! directly on the supports. Triangulation is a separate display operation.
use super::{
    Axis, H, Surface,
    lamina::{Budget, integrate},
};
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    profile::Profile,
    require,
    strata::{self, Strata},
    trim::{self, Arc2, Span, Wall},
};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

#[derive(Clone, Debug)]
pub(crate) struct Mantle {
    pub sheets: Vec<Arc<Surface>>,
    pub domain: Strata,
    pub areas: Vec<f64>,
    pub lengths: Vec<Vec<f64>>,
}

/// An oriented face in the parameter space of one support. The first
/// loop is exterior. Inner loops are oriented in the opposite direction.
#[derive(Debug, Clone)]
pub struct TrimFace {
    pub support: usize,
    pub up: bool,
    /// Split vertices only. Consult boundaries for the actual edge geometry.
    pub loops: Vec<Vec<V2>>,
    pub boundaries: Vec<Vec<TrimEdge>>,
}

/// Curve in the unit parameter square. An arc with equal endpoints is a
/// full circle. All other arcs travel in the indicated direction to end.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum TrimEdge {
    Line {
        start: V2,
        end: V2,
    },
    Arc {
        start: V2,
        end: V2,
        center: V2,
        ccw: bool,
    },
}
impl TrimEdge {
    fn from_span(e: Span) -> Self {
        if let Some(c) = e.arc {
            Self::Arc {
                start: e.a,
                end: e.b,
                center: c.center,
                ccw: c.ccw,
            }
        } else {
            Self::Line {
                start: e.a,
                end: e.b,
            }
        }
    }
    fn expand(self, path: &mut Vec<Span>) -> Result<()> {
        let valid = |p: V2| (0.0..=1.).contains(&p.x) && (0.0..=1.).contains(&p.y);
        match self {
            Self::Line { start, end } => {
                require(
                    valid(start) && valid(end) && (end - start).len() > ABS_TOL,
                    "Invalid UV line.",
                )?;
                path.push(Span::line(start, end));
            }
            Self::Arc {
                start,
                end,
                center,
                ccw,
            } => {
                use std::f64::consts::TAU;
                let a = start - center;
                let r = a.len();
                require(
                    valid(start)
                        && valid(end)
                        && center.valid()
                        && r > ABS_TOL
                        && (r - (end - center).len()).abs() <= 32. * f64::EPSILON * r.max(1.),
                    "Invalid trim arc radius.",
                )?;
                let angle = |v: V2| {
                    ((if ccw { 1. } else { -1. }) * a.cross(v))
                        .atan2(a.dot(v))
                        .rem_euclid(TAU)
                };
                let sweep = if start == end {
                    TAU
                } else {
                    angle(end - center)
                };
                require(sweep * r > ABS_TOL, "Unresolved trim sweep.")?;
                let mut stops = vec![(0., start), (sweep, end)];
                for d in [
                    V2::new(r, 0.),
                    V2::new(0., r),
                    V2::new(-r, 0.),
                    V2::new(0., -r),
                ] {
                    let t = angle(d);
                    if t > 0.
                        && t < sweep
                        && (t.min(sweep - t) * r) > 32. * f64::EPSILON * r.max(1.)
                    {
                        require(valid(center + d), "Arc exits the trim support.")?;
                        stops.push((t, center + d));
                    }
                }
                stops.sort_by(|a, b| a.0.total_cmp(&b.0));
                for w in stops.windows(2) {
                    let e = Span {
                        a: w[0].1,
                        b: w[1].1,
                        arc: Some(Arc2 {
                            center,
                            radius: r,
                            ccw,
                        }),
                    };
                    require(
                        e.length() > ABS_TOL && (e.angle().abs() - (w[1].0 - w[0].0)).abs() < 1e-8,
                        "Unresolved trim arc subdivision.",
                    )?;
                    path.push(e);
                }
            }
        }
        Ok(())
    }
}

impl Solid {
    /// Close two ordered rational patches along simple UV loops. Use even-odd
    /// nesting for voids, material islands and disconnected components.
    pub fn trimmed_nurbs(
        lower: Surface,
        upper: Surface,
        loops: Vec<Vec<V2>>,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        let n = loops.iter().map(Vec::len).sum::<usize>();
        require(
            (3..=2048).contains(&n) && loops.len() <= 256,
            "Invalid NURBS trim loop count.",
        )?;
        let sheets = vec![Arc::new(lower), Arc::new(upper)];
        let bounds = validate(&sheets)?;
        let mut paths: Vec<Vec<Span>> = Vec::new();
        for points in loops {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            require(
                points
                    .iter()
                    .all(|p| (0.0..=1.).contains(&p.x) && (0.0..=1.).contains(&p.y)),
                "Trim outside unit UV domain.",
            )?;
            let p = Profile::new(points)?.into_points();
            let mut path = Vec::new();
            for i in 0..p.len() {
                let e = Span::line(p[i], p[(i + 1) % p.len()]);
                for q in paths.iter().flatten() {
                    require(
                        !segments_touch(e.a, e.b, q.a, q.b, ABS_TOL),
                        "Intersecting or touching trim boundaries.",
                    )?;
                }
                path.push(e);
            }
            paths.push(path);
        }
        Self::from_paths(sheets, bounds, paths, cancel)
    }

    pub fn curved_nurbs(
        lower: Surface,
        upper: Surface,
        loops: Vec<Vec<TrimEdge>>,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        require(
            (1..=256).contains(&loops.len()) && loops.iter().map(Vec::len).sum::<usize>() <= 2048,
            "Invalid curve network size.",
        )?;
        let sheets = vec![Arc::new(lower), Arc::new(upper)];
        let bounds = validate(&sheets)?;
        let mut paths: Vec<Vec<Span>> = Vec::new();
        let mut count = 0;
        for outline in loops {
            let mut path = Vec::new();
            for edge in outline {
                edge.expand(&mut path)?;
            }
            count += path.len();
            require(
                path.len() >= 2 && count <= 2048,
                "Invalid trim subdivision count.",
            )?;
            for (i, &s) in path.iter().enumerate() {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                require(s.b == path[(i + 1) % path.len()].a, "Open trim wire.")?;
                for (j, &t) in path[..i].iter().enumerate() {
                    let prev = j + 1 == i;
                    let next = j == 0 && i + 1 == path.len();
                    let joints = trim::cuts(s, t, ABS_TOL)?;
                    require(
                        joints.iter().all(|&p| {
                            prev && (p - s.a).len() <= ABS_TOL || next && (p - s.b).len() <= ABS_TOL
                        }),
                        "Self-intersecting curved trim.",
                    )?;
                    if !prev && !next {
                        separate(s, t)?;
                    }
                }
                for &t in paths.iter().flatten() {
                    separate(s, t)?;
                }
            }
            paths.push(path);
        }
        Self::from_paths(sheets, bounds, paths, cancel)
    }
    fn from_paths(
        sheets: Vec<Arc<Surface>>,
        bounds: Bounds,
        paths: Vec<Vec<Span>>,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        let mut walls = Vec::new();
        for (i, path) in paths.iter().enumerate() {
            let inside = paths
                .iter()
                .enumerate()
                .filter(|(j, _)| *j != i)
                .flat_map(|(_, p)| p)
                .fold(false, |parity, e| parity ^ e.crosses(path[0].a));
            let mut sum = Sum::default();
            for &e in path {
                sum.add(e.integral(path[0].a));
            }
            let reverse = (sum.get() < 0.) != inside;
            for &edge in path {
                walls.push(Wall {
                    edge: if reverse { edge.reverse() } else { edge },
                    low: 0.,
                    high: 1.,
                });
            }
        }
        let (domain, _, _, _) = strata::partition(&walls, &[], Boolean::Union, ABS_TOL, cancel)?;
        Mantle::finish(sheets, domain, bounds, cancel)
    }
    pub fn trim_faces(&self) -> Result<Vec<TrimFace>> {
        let Shape::Mantle(m) = &self.shape else {
            return Err(Error::new("No polygonal NURBS trims."));
        };
        Ok(m.domain
            .caps
            .iter()
            .map(|c| TrimFace {
                support: c.z as usize,
                up: c.up,
                boundaries: std::iter::once(&c.outer)
                    .chain(&c.holes)
                    .map(|w| {
                        if c.up {
                            w.edges.iter().copied().map(TrimEdge::from_span).collect()
                        } else {
                            w.edges
                                .iter()
                                .rev()
                                .map(|e| TrimEdge::from_span(e.reverse()))
                                .collect()
                        }
                    })
                    .collect(),
                loops: std::iter::once(&c.outer)
                    .chain(&c.holes)
                    .map(|w| {
                        let mut p: Vec<_> = w.edges.iter().map(|e| e.a).collect();
                        if !c.up {
                            p.reverse();
                        }
                        p
                    })
                    .collect(),
            })
            .collect())
    }
}
fn separate(a: Span, b: Span) -> Result<()> {
    require(
        a.distance(b.a) > ABS_TOL
            && a.distance(b.b) > ABS_TOL
            && b.distance(a.a) > ABS_TOL
            && b.distance(a.b) > ABS_TOL
            && trim::cuts(a, b, ABS_TOL)?.is_empty(),
        "Touching or intersecting UV wires.",
    )
}
fn binom(n: usize, i: usize) -> f64 {
    (1..=i).fold(1., |v, j| v * (n + 1 - j) as f64 / j as f64)
}

// For H/W, multiply the derivative numerator by u(1-u). The Bernstein
// products for a pair of controls i,k have multiplier (i-k). Opposite
// ordered pairs combine to give (i-k)(P_i-P_k) w_i w_k. Strict column
// dominance of every positive coefficient proves the integrated Jacobian
// along any segment is nonsingular, so distinct parameters cannot coincide.
pub(super) fn projection(s: &Surface, eps: f64) -> Result<()> {
    let (m, n) = (s.u.degree, s.v.degree);
    require(
        m <= 8
            && n <= 8
            && s.control.len() <= 4096
            && s.u.domain() == (0., 1.)
            && s.v.domain() == (0., 1.),
        "Trim supports need unit domains and degrees 1–8.",
    )?;
    let spans = |axis: &Axis| -> Result<Vec<usize>> {
        require(
            (axis.degree + 1..axis.count).all(|i| axis.knots[i] > axis.knots[i + 1 - axis.degree]),
            "Trim supports require continuous first derivatives.",
        )?;
        Ok((axis.degree..axis.count)
            .filter(|&i| axis.knots[i + 1] > axis.knots[i])
            .collect())
    };
    let us = spans(&s.u)?;
    let vs = spans(&s.v)?;
    require(
        us.len() * vs.len() <= 256,
        "NURBS projection span budget exceeded.",
    )?;
    for &u in &us {
        for &v in &vs {
            let mut controls = Vec::with_capacity((m + 1) * (n + 1));
            for j in 0..=n {
                for i in 0..=m {
                    let value =
                        s.v.blossom(
                            v,
                            |y| {
                                s.u.blossom(
                                    u,
                                    |x| s.control[y * s.u.count + x],
                                    |r| s.u.knots[u + usize::from(r > m - i)],
                                )
                                .0
                            },
                            |r| s.v.knots[v + usize::from(r > n - j)],
                        )
                        .0;
                    controls.push(value);
                }
            }
            certify_net(&controls, m, n, eps)?;
        }
    }
    Ok(())
}
fn certify_net(control: &[H], m: usize, n: usize, eps: f64) -> Result<()> {
    let mut net = vec![[V2::ZERO; 2]; (2 * m + 1) * (2 * n + 1)];
    let mut scale = vec![[0.; 2]; net.len()];
    let points = control
        .iter()
        .map(|p| p.project().map(V3::xy))
        .collect::<Result<Vec<_>>>()?;
    for (i, &p) in points.iter().enumerate() {
        let (a, b) = (i % (m + 1), i / (m + 1));
        for (j, &q) in points[..i].iter().enumerate() {
            let (c, d) = (j % (m + 1), j / (m + 1));
            let weight =
                binom(m, a) * binom(m, c) * binom(n, b) * binom(n, d) * control[i].w * control[j].w;
            let index = (b + d) * (2 * m + 1) + a + c;
            for (k, delta) in [a as f64 - c as f64, b as f64 - d as f64]
                .into_iter()
                .enumerate()
            {
                net[index][k] += (p - q) * (weight * delta);
                scale[index][k] += weight * delta.abs();
            }
        }
    }
    for (pair, w) in net.iter().zip(scale) {
        if w[0] > 0. {
            require(
                pair[0].x > pair[0].y.abs() + eps * w[0],
                "Uncertified U projection or folded surface.",
            )?;
        }
        if w[1] > 0. {
            require(
                pair[1].y > pair[1].x.abs() + eps * w[1],
                "Uncertified V projection or folded surface.",
            )?;
        }
    }
    Ok(())
}

pub(super) fn validate(sheets: &[Arc<Surface>]) -> Result<Bounds> {
    require(
        (2..=32).contains(&sheets.len()),
        "Use 2–32 ordered trim supports.",
    )?;
    let first = &sheets[0];
    let mut bounds = Bounds::point(first.control[0].project()?);
    for s in sheets {
        require(
            first.u == s.u
                && first.v == s.v
                && first
                    .control
                    .iter()
                    .zip(&s.control)
                    .all(|(p, q)| p.w == q.w && p.xyz.xy() == q.xyz.xy()),
            "Trim supports must share XY control coordinates, knots and weights.",
        )?;
        for c in &s.control {
            bounds.include(c.project()?);
        }
    }
    let tol = bounds.tol();
    projection(first, tol)?;
    for pair in sheets.windows(2) {
        require(
            pair[0]
                .control
                .iter()
                .zip(&pair[1].control)
                .all(|(p, q)| q.xyz.z - p.xyz.z > tol * p.w),
            "Unresolved support order or intersecting NURBS layers.",
        )?;
    }
    Ok(bounds)
}

// For a polynomial chart the Greville coefficients reproduce affine
// maps exactly. Straight traces pull back to lines under any affine map.
// Circular traces require a similarity so their pullbacks remain circles.
struct Projection {
    origin: V2,
    x: V2,
    y: V2,
}
impl Projection {
    fn affine(s: &Surface) -> Result<Option<Self>> {
        let p = s.at(0., 0.)?.xy();
        let x = s.at(1., 0.)?.xy() - p;
        let y = s.at(0., 1.)?.xy() - p;
        let tol = 32. * f64::EPSILON * p.max_abs().max(x.len()).max(y.len()).max(1.);
        if x.cross(y) <= tol * x.len().max(y.len()) {
            return Ok(None);
        }
        let station = |a: &Axis, i: usize| {
            a.knots[i + 1..=i + a.degree].iter().sum::<f64>() / a.degree as f64
        };
        for (k, h) in s.control.iter().enumerate() {
            let q = p + x * station(&s.u, k % s.u.count) + y * station(&s.v, k / s.u.count);
            if h.w != s.control[0].w || (q - h.project()?.xy()).len() > tol {
                return Ok(None);
            }
        }
        Ok(Some(Self { origin: p, x, y }))
    }
    fn uv(&self, p: V2) -> V2 {
        let q = p - self.origin;
        V2::new(q.cross(self.y), self.x.cross(q)) / self.x.cross(self.y)
    }
    fn disk(&self, center: V2, radius: f64) -> Result<(V2, f64)> {
        let len = self.x.len();
        require(
            (len - self.y.len()).abs() <= 32. * f64::EPSILON * len
                && self.x.dot(self.y).abs() <= 32. * f64::EPSILON * len * len,
            "Circular tool would require an elliptical UV trim.",
        )?;
        Ok((self.uv(center), radius / len))
    }
}
fn rectangle() -> Vec<Wall> {
    let p = [V2::ZERO, V2::new(1., 0.), V2::new(1., 1.), V2::new(0., 1.)];
    (0..4)
        .map(|i| Wall {
            edge: Span::line(p[i], p[(i + 1) % 4]),
            low: 0.,
            high: 1.,
        })
        .collect()
}
struct Operand {
    sheets: Vec<Arc<Surface>>,
    walls: Vec<Wall>,
}
impl Operand {
    fn surface(s: &Solid) -> Result<Option<Self>> {
        match &s.shape {
            Shape::Mantle(m) => Ok(Some(Self {
                sheets: m.sheets.clone(),
                walls: m.domain.walls.clone(),
            })),
            Shape::Lamina(m) => Ok(Some(Self {
                sheets: m.full_supports()?,
                walls: rectangle(),
            })),
            Shape::Oculus(o) if o.outside && !o.above => {
                let projection = Projection::affine(&o.roof)?
                    .ok_or(Error::new("Cannot reparameterize this bore."))?;
                let (center, r) = projection.disk(o.center, o.radius)?;
                let mut walls = rectangle();
                walls.extend(trim::ring(center, r, false).into_iter().map(|edge| Wall {
                    edge,
                    low: 0.,
                    high: 1.,
                }));
                Ok(Some(Self {
                    sheets: vec![Arc::new(o.roof.level(o.stock.lo.z)), o.roof.clone()],
                    walls,
                }))
            }
            _ => Ok(None),
        }
    }
    fn tool(s: &Solid, support: &Surface) -> Result<Self> {
        require(strata::eligible(s), "Unsupported NURBS tool profile.")?;
        let affine = Projection::affine(support)?;
        let cartesian = support.cartesian()?;
        let paths = strata::vertical(s)?;
        require(paths.len() <= 2048, "Too many tool edges for a trim.")?;
        let mut levels: Vec<_> = paths.iter().flat_map(|w| [w.low, w.high]).collect();
        levels.sort_by(f64::total_cmp);
        levels.dedup();
        require(levels.len() <= 32, "Too many tool elevations.")?;
        let uv = |p: V2| -> Result<V2> {
            if let Some(m) = &affine {
                return Ok(m.uv(p));
            }
            Ok(V2::new(
                support.invert(p.x, false)?,
                support.invert(p.y, true)?,
            ))
        };
        let mut walls = Vec::new();
        for w in paths {
            let e = w.edge;
            require(
                affine.is_some()
                    || (cartesian && e.arc.is_none() && (e.a.x == e.b.x || e.a.y == e.b.y)),
                "This tool requires an affine XY projection.",
            )?;
            let (start, end) = (uv(e.a)?, uv(e.b)?);
            let mut spans = Vec::new();
            if let Some(c) = e.arc {
                let (center, r) = affine
                    .as_ref()
                    .ok_or(Error::new("Expected affine projection."))?
                    .disk(c.center, c.radius)?;
                TrimEdge::Arc {
                    start,
                    end,
                    center,
                    ccw: c.ccw,
                }
                .expand(&mut spans)?;
                // Reuse the analytic tool radius for every quadrant.
                for s in &mut spans {
                    s.arc.as_mut().unwrap().radius = r;
                }
            } else {
                TrimEdge::Line { start, end }.expand(&mut spans)?;
            }
            let low = levels.iter().position(|&v| v == w.low).unwrap() as f64;
            let high = levels.iter().position(|&v| v == w.high).unwrap() as f64;
            walls.extend(spans.into_iter().map(|edge| Wall { edge, low, high }));
        }
        let sheets = levels.iter().map(|&z| Arc::new(support.level(z))).collect();
        Ok(Self { sheets, walls })
    }
    fn remap(&mut self, sheets: &[Arc<Surface>]) {
        let map: Vec<_> = self
            .sheets
            .iter()
            .map(|s| sheets.iter().position(|v| s == v).unwrap() as f64)
            .collect();
        for w in &mut self.walls {
            w.low = map[w.low as usize];
            w.high = map[w.high as usize];
        }
    }
}
pub(crate) fn mixed(
    left: &Solid,
    right: &Solid,
    op: Boolean,
    cancel: &AtomicBool,
) -> Result<Solid> {
    let (mut a, mut b) = match (Operand::surface(left)?, Operand::surface(right)?) {
        (Some(a), Some(b)) => (a, b),
        (Some(a), None) => {
            let b = Operand::tool(right, &a.sheets[0])?;
            (a, b)
        }
        (None, Some(b)) => {
            let a = Operand::tool(left, &b.sheets[0])?;
            (a, b)
        }
        _ => return Err(Error::new("No NURBS operand.")),
    };
    let mut sheets = a.sheets.clone();
    for s in &b.sheets {
        if !sheets.contains(s) {
            sheets.push(s.clone());
        }
    }
    sheets.sort_by(|s, t| s.control[0].xyz.z.total_cmp(&t.control[0].xyz.z));
    let bounds = validate(&sheets)?;
    a.remap(&sheets);
    b.remap(&sheets);
    let (domain, _, _, _) = strata::partition(&a.walls, &b.walls, op, ABS_TOL, cancel)?;
    Mantle::finish(sheets, domain, bounds, cancel)
}

impl Mantle {
    pub fn min_steps(&self) -> usize {
        let mut n = 2;
        for axis in [&self.sheets[0].u, &self.sheets[0].v] {
            for w in axis.knots.windows(2).filter(|w| w[0] != w[1]) {
                n = n.max((axis.degree as f64 / (w[1] - w[0])).ceil() as usize);
            }
        }
        n
    }
    pub fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.domain.bytes()
            + self.areas.capacity() * 8
            + self.lengths.capacity() * size_of::<Vec<f64>>()
            + self.lengths.iter().map(|l| l.capacity() * 8).sum::<usize>()
            + self
                .sheets
                .iter()
                .map(|s| {
                    size_of::<Surface>()
                        + s.control.capacity() * size_of::<H>()
                        + 8 * (s.u.knots.capacity() + s.v.knots.capacity())
                })
                .sum::<usize>()
    }
    fn finish(
        sheets: Vec<Arc<Surface>>,
        domain: Strata,
        bounds: Bounds,
        cancel: &AtomicBool,
    ) -> Result<Solid> {
        let mut budget = Budget {
            remaining: 2_000_000,
            cancel,
        };
        let mut areas = Vec::new();
        let mut lengths = Vec::new();
        let mut total = Sum::default();
        let mut volume = Sum::default();
        let reference = bounds.lo.z;
        let mut knots = Vec::new();
        for (k, axis) in [&sheets[0].u, &sheets[0].v].into_iter().enumerate() {
            for &z in &axis.knots[axis.degree + 1..axis.count] {
                if knots.last() != Some(&(k, z)) {
                    knots.push((k, z));
                }
            }
        }
        for w in &domain.walls {
            let low = &sheets[w.low as usize];
            let high = &sheets[w.high as usize];
            let area = along(&mut budget, &knots, w.edge, |t| {
                let uv = w.edge.point(t);
                let d = w.edge.derivative(t);
                let (p, x, y) = low.differential(uv.x, uv.y)?;
                let q = high.at(uv.x, uv.y)?;
                Ok((q.z - p.z) * (x * d.x + y * d.y).xy().len())
            })?;
            require(area > bounds.tol().powi(2), "Collapsed ruled trim face.")?;
            total.add(area);
            areas.push(area);
        }
        for cap in &domain.caps {
            let sheet = &sheets[cap.z as usize];
            let mut area = Sum::default();
            let mut flux = Sum::default();
            let mut edges = Vec::new();
            // A signed fan works for nonconvex faces and holes. Duffy's
            // change of variables maps each triangle onto the unit square.
            let anchor = cap.outer.edges[0].a;
            let curved = std::iter::once(&cap.outer)
                .chain(&cap.holes)
                .flat_map(|w| &w.edges)
                .any(|e| e.arc.is_some());
            for path in std::iter::once(&cap.outer).chain(&cap.holes) {
                for &e in &path.edges {
                    let det = orient(anchor, e.a, e.b);
                    let length = along(&mut budget, &knots, e, |t| {
                        let uv = e.point(t);
                        let d = e.derivative(t);
                        let (_, x, y) = sheet.differential(uv.x, uv.y)?;
                        Ok((x * d.x + y * d.y).len())
                    })?;
                    edges.push(length);
                    if curved {
                        let [a, v] = green(&mut budget, &knots, sheet, e, anchor.x, reference)?;
                        area.add(a);
                        flux.add(v);
                        continue;
                    }
                    if det == 0. {
                        continue;
                    }
                    for [anchor, p, q] in cells([anchor, e.a, e.b], &knots) {
                        let det = orient(anchor, p, q);
                        if det == 0. {
                            continue;
                        }
                        let e = Span::line(p, q);
                        let [a, v] = integrate(&mut budget, 0., 1., 0, &|x, b| {
                            let q = e.point(x) - anchor;
                            integrate(b, 0., 1., 0, &|t, _| {
                                let uv = anchor + q * t;
                                let (p, du, dv) = sheet.differential(uv.x, uv.y)?;
                                let j = du.cross(dv);
                                require(j.z > 0., "Inverted NURBS projection.")?;
                                Ok([j.len() * t, (p.z - reference) * j.z * t])
                            })
                        })?;
                        area.add(det * a);
                        flux.add(det * v);
                    }
                }
            }
            require(
                area.get() > bounds.tol().powi(2),
                "Collapsed NURBS trim face.",
            )?;
            areas.push(area.get());
            lengths.push(edges);
            total.add(area.get());
            volume.add(if cap.up { flux.get() } else { -flux.get() });
        }
        let (area, volume) = (total.get(), volume.get());
        require(
            volume.is_finite()
                && area.is_finite()
                && volume > bounds.tol() * area / 8.
                && volume <= bounds.volume() + bounds.tol() * area,
            "Invalid trimmed NURBS measures.",
        )?;
        Ok(Solid {
            bounds,
            area,
            volume,
            shape: Shape::Mantle(Box::new(Self {
                sheets,
                domain,
                areas,
                lengths,
            })),
        })
    }
}

fn axis_value(p: V2, i: usize) -> f64 {
    if i == 0 { p.x } else { p.y }
}

fn along(
    budget: &mut Budget<'_>,
    knots: &[(usize, f64)],
    e: Span,
    fun: impl Fn(f64) -> Result<f64>,
) -> Result<f64> {
    let stops = breaks(knots, e);
    let mut total = Sum::default();
    for w in stops.windows(2) {
        total.add(integrate(budget, w[0], w[1], 0, &|t, _| Ok([fun(t)?]))?[0]);
    }
    Ok(total.get())
}

// Clip the signed integration triangles at every internal knot line. This
// keeps small spans visible to quadrature without introducing model edges.
fn cells(tri: [V2; 3], knots: &[(usize, f64)]) -> Vec<[V2; 3]> {
    if knots.is_empty() {
        return vec![tri];
    }
    let mut polygons = vec![tri.to_vec()];
    for &(k, s) in knots {
        let mut next = Vec::new();
        for poly in polygons {
            if poly.iter().all(|&p| axis_value(p, k) >= s)
                || poly.iter().all(|&p| axis_value(p, k) <= s)
            {
                next.push(poly);
                continue;
            }
            let mut low = Vec::new();
            let mut high = Vec::new();
            for (i, &p) in poly.iter().enumerate() {
                let q = poly[(i + 1) % poly.len()];
                let (a, b) = (axis_value(p, k) - s, axis_value(q, k) - s);
                if a <= 0. {
                    low.push(p);
                }
                if a >= 0. {
                    high.push(p);
                }
                if a * b < 0. {
                    let mut x = p + (q - p) * (a / (a - b));
                    if k == 0 {
                        x.x = s;
                    } else {
                        x.y = s;
                    }
                    low.push(x);
                    high.push(x);
                }
            }
            next.extend([low, high]);
        }
        polygons = next;
    }
    let mut triangles = Vec::new();
    for poly in polygons {
        for i in 2..poly.len() {
            triangles.push([poly[0], poly[i - 1], poly[i]]);
        }
    }
    triangles
}

// Every arc has already been split at the coordinate extrema. Each knot
// therefore cuts the edge at most once in each parameter direction.
fn breaks(knots: &[(usize, f64)], e: Span) -> Vec<f64> {
    let mut stops = vec![0., 1.];
    for &(k, s) in knots {
        let (a, b) = (axis_value(e.a, k), axis_value(e.b, k));
        if s <= a.min(b) || s >= a.max(b) {
            continue;
        }
        if e.arc.is_none() {
            stops.push((s - a) / (b - a));
            continue;
        }
        let (mut l, mut h) = (0., 1.);
        for _ in 0..54 {
            let mid = 0.5 * (l + h);
            if (axis_value(e.point(mid), k) < s) == (a < b) {
                l = mid
            } else {
                h = mid
            }
        }
        stops.push(0.5 * (l + h));
    }
    stops.sort_by(f64::total_cmp);
    stops.dedup();
    stops
}

// Green's theorem on the actual p-curve. The antiderivative is integrated
// in u, so the boundary multiplier is dv/dt. Opposite holes cancel.
fn green(
    budget: &mut Budget<'_>,
    knots: &[(usize, f64)],
    sheet: &Surface,
    e: Span,
    anchor: f64,
    z: f64,
) -> Result<[f64; 2]> {
    let mut result = [Sum::default(); 2];
    for pair in breaks(knots, e).windows(2) {
        let values = integrate(budget, pair[0], pair[1], 0, &|t, b| {
            let p = e.point(t);
            let dy = e.derivative(t).y;
            if p.x == anchor || dy == 0. {
                return Ok([0.; 2]);
            }
            let sign = if p.x > anchor { dy } else { -dy };
            let mut a = anchor.min(p.x);
            let end = anchor.max(p.x);
            let mut sweep = [Sum::default(); 2];
            for stop in knots
                .iter()
                .filter(|&&(k, _)| k == 0)
                .map(|&(_, v)| v)
                .chain([end])
            {
                if stop <= a || stop > end {
                    continue;
                }
                let segment = integrate(b, a, stop, 0, &|u, _| {
                    let (q, du, dv) = sheet.differential(u, p.y)?;
                    let j = du.cross(dv);
                    require(j.z > 0., "Inverted trim projection.")?;
                    Ok([j.len(), (q.z - z) * j.z])
                })?;
                for k in 0..2 {
                    sweep[k].add(segment[k]);
                }
                a = stop;
            }
            Ok(sweep.map(|v| sign * v.get()))
        })?;
        for k in 0..2 {
            result[k].add(values[k]);
        }
    }
    Ok(result.map(Sum::get))
}
