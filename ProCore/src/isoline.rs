//! Isoline. Transverse intersections of two rational graphs with a common
//! projection. Cell boundaries only bracket implicit edges. The persisted
//! definition evaluates the two supports, independently of display accuracy.
use super::{
    Axis, H, Surface,
    lamina::{Budget, across, integrate},
};
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
};
use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

#[derive(Debug, Clone, Copy)]
pub(crate) struct Edge {
    pub start: V2,
    pub end: V2,
    // 0 solves for u, 1 for v, 2 is a straight outer edge
    pub axis: usize,
    bracket: [f64; 2],
    pub lengths: [f64; 2],
    pub wall_area: f64,
}
impl Edge {
    fn line(start: V2, end: V2) -> Self {
        Self {
            start,
            end,
            axis: 2,
            bracket: [0.; 2],
            lengths: [0.; 2],
            wall_area: 0.,
        }
    }
    pub fn flipped(mut self) -> Self {
        (self.start, self.end) = (self.end, self.start);
        self
    }
}
#[derive(Debug, Clone)]
pub(crate) struct Region {
    pub paths: Vec<Vec<Edge>>,
    pub supports: [usize; 2],
    pub areas: [f64; 2],
}
#[derive(Debug, Clone)]
pub(crate) struct Isoline {
    pub sheets: [Arc<Surface>; 3],
    pub regions: Vec<Region>,
    pub field: bool,
    pub shells: usize,
    eps: f64,
}

fn component(p: V2, k: usize) -> f64 {
    if k == 0 { p.x } else { p.y }
}
fn key(p: V2) -> [u64; 2] {
    [p.x, p.y].map(|x| if x == 0. { 0 } else { x.to_bits() })
}

impl Isoline {
    pub fn min_steps(&self) -> usize {
        let s = &self.sheets[0];
        [&s.u, &s.v]
            .into_iter()
            .flat_map(|a| {
                a.knots
                    .windows(2)
                    .filter(|w| w[1] > w[0])
                    .map(|w| (a.degree as f64 / (w[1] - w[0])).ceil() as usize)
            })
            .max()
            .unwrap_or(2)
            .max(2)
    }
    pub fn bytes(&self) -> usize {
        size_of::<Self>()
            + self
                .sheets
                .iter()
                .map(|s| {
                    size_of::<Surface>()
                        + s.control.capacity() * size_of::<H>()
                        + 8 * (s.u.knots.capacity() + s.v.knots.capacity())
                })
                .sum::<usize>()
            + self.regions.capacity() * size_of::<Region>()
            + self
                .regions
                .iter()
                .map(|r| {
                    r.paths.capacity() * size_of::<Vec<Edge>>()
                        + r.paths
                            .iter()
                            .map(|p| p.capacity() * size_of::<Edge>())
                            .sum::<usize>()
                })
                .sum::<usize>()
    }
    fn difference(&self, p: V2) -> Result<f64> {
        let z = self.sheets[2].at(p.x, p.y)?.z;
        if self.field {
            Ok(z)
        } else {
            Ok(self.sheets[1].at(p.x, p.y)?.z - z)
        }
    }
    fn gradient(&self, p: V2) -> Result<(f64, V2)> {
        let (b, x, y) = self.sheets[2].differential(p.x, p.y)?;
        if self.field {
            return Ok((b.z, V2::new(x.z, y.z)));
        }
        let (a, u, v) = self.sheets[1].differential(p.x, p.y)?;
        Ok((a.z - b.z, V2::new(u.z - x.z, v.z - y.z)))
    }
    fn solve(&self, a: V2, b: V2) -> Result<V2> {
        let (mut l, mut h) = (0., 1.);
        let sign = self.difference(a)? > 0.;
        require(
            (self.difference(b)? > 0.) != sign,
            "No isolated boundary root.",
        )?;
        for _ in 0..58 {
            let t = (l + h) * 0.5;
            let d = self.difference(a + (b - a) * t)?;
            if d == 0. {
                return Ok(a + (b - a) * t);
            }
            if (d > 0.) == sign { l = t } else { h = t }
        }
        let p = a + (b - a) * ((l + h) * 0.5);
        require(
            self.difference(p)?.abs() < self.eps,
            "Unresolved boundary crossing.",
        )?;
        Ok(p)
    }
    /// Local parameter and its exact implicit derivative inside one chart.
    pub fn evaluate(&self, e: Edge, t: f64) -> Result<(V2, V2)> {
        require((0.0..=1.).contains(&t), "Invalid seam parameter.")?;
        let delta = e.end - e.start;
        let mut uv = if t == 0. {
            e.start
        } else if t == 1. {
            e.end
        } else {
            e.start + delta * t
        };
        if e.axis == 2 {
            return Ok((uv, delta));
        }
        let mut range = e.bracket;
        let mut positive = None;
        for _ in 0..64 {
            let (d, g) = self.gradient(uv)?;
            let grad = component(g, e.axis);
            require(grad.abs() > self.eps, "Singular freeform intersection.")?;
            let correction = d / grad;
            if d.abs() < self.eps * 0.1 && (correction.abs() < 1e-13 || t == 0. || t == 1.) {
                let dir = if e.axis == 0 {
                    V2::new(-g.y * delta.y / g.x, delta.y)
                } else {
                    V2::new(delta.x, -g.x * delta.x / g.y)
                };
                return Ok((uv, dir));
            }
            let current = component(uv, e.axis);
            if positive.is_none() {
                positive = Some(grad > 0.);
            }
            let side = usize::from((d > 0.) == positive.unwrap());
            range[side] = current;
            let step = current - correction;
            let next = if step > range[0] && step < range[1] {
                step
            } else {
                0.5 * (range[0] + range[1])
            };
            if e.axis == 0 {
                uv.x = next
            } else {
                uv.y = next
            }
        }
        Err(Error::new("Freeform seam iteration failed."))
    }

    // Restrict the homogeneous difference polynomial to one parameter cell
    // by blossoming. The weights and XY numerators agree on the two sheets.
    fn coefficients(&self, ku: usize, kv: usize, u: [f64; 2], v: [f64; 2]) -> Vec<f64> {
        let s = &self.sheets[1];
        let t = &self.sheets[2];
        let (m, n) = (s.u.degree, s.v.degree);
        let mut intermediate = Vec::new();
        for j in 0..=n {
            for i in 0..=m {
                let c =
                    s.u.blossom(
                        ku,
                        |x| {
                            let k = (kv - n + j) * s.u.count + x;
                            let p = s.control[k];
                            if self.field {
                                t.control[k]
                            } else {
                                H {
                                    xyz: V3::Z * (p.xyz.z - t.control[k].xyz.z),
                                    w: p.w,
                                }
                            }
                        },
                        |k| u[usize::from(k > m - i)],
                    )
                    .0;
                intermediate.push(c);
            }
        }
        let mut net = Vec::new();
        for j in 0..=n {
            for i in 0..=m {
                net.push(
                    s.v.blossom(
                        kv,
                        |y| intermediate[(y + n - kv) * (m + 1) + i],
                        |k| v[usize::from(k > n - j)],
                    )
                    .0
                    .xyz
                    .z,
                );
            }
        }
        net
    }

    // A cell is accepted only if strictly single-sided, or if one partial
    // derivative has constant strict sign and exactly two simple boundary
    // crossings are isolated. No hidden interior component can then exist.
    fn isolate(&self, n: usize, cancel: &AtomicBool) -> Result<Option<Vec<Edge>>> {
        let sheet = &self.sheets[1];
        let (w, h) = (sheet.u.degree + 1, sheet.v.degree + 1);
        let eps = self.eps * sheet.control.iter().map(|p| p.w).fold(0., f64::max);
        let mut arcs = Vec::new();
        let stations = |axis: &Axis| {
            let mut p = axis.knots[axis.degree..=axis.count].to_vec();
            p.dedup();
            p
        };
        let (u, v) = (stations(&sheet.u), stations(&sheet.v));
        require(
            (u.len() - 1) * (v.len() - 1) * n * n <= 16384,
            "Freeform isolation cell limit reached.",
        )?;
        let mut outer = [u.clone(), v.clone(), u, v];
        let mut cache = BTreeMap::new();
        let grid = |axis: &Axis| {
            let mut cells = Vec::new();
            for k in axis.degree..axis.count {
                let (a, b) = (axis.knots[k], axis.knots[k + 1]);
                if a == b {
                    continue;
                }
                let station = |i: usize| {
                    if i == n {
                        b
                    } else {
                        a + (b - a) * (i as f64 / n as f64)
                    }
                };
                for i in 0..n {
                    cells.push((k, [station(i), station(i + 1)]));
                }
            }
            cells
        };
        let columns = grid(&sheet.u);
        for (kv, y) in grid(&sheet.v) {
            for &(ku, x) in &columns {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                let net = self.coefficients(ku, kv, x, y);
                if net.iter().all(|&v| v > eps) || net.iter().all(|&v| v < -eps) {
                    continue;
                }
                let mut roots = Vec::new();
                for k in 0..4 {
                    let (start, step, len) = match k {
                        0 => (0, 1, w),
                        1 => (w - 1, w, h),
                        2 => ((h - 1) * w, 1, w),
                        _ => (0, w, h),
                    };
                    let row = |t: usize| net[start + step * t];
                    if row(0).abs() <= eps || row(len - 1).abs() <= eps {
                        return Ok(None);
                    }
                    let mut changes = 0;
                    let mut sign = row(0) > 0.;
                    for t in 1..len {
                        if row(t).abs() <= eps {
                            return Ok(None);
                        }
                        if (row(t) > 0.) != sign {
                            changes += 1;
                            sign = !sign;
                        }
                    }
                    if changes > 1 {
                        return Ok(None);
                    }
                    if changes == 0 {
                        continue;
                    }
                    let (a, b, border) = match k {
                        0 => (V2::new(x[0], y[0]), V2::new(x[1], y[0]), y[0] == 0.),
                        1 => (V2::new(x[1], y[0]), V2::new(x[1], y[1]), x[1] == 1.),
                        2 => (V2::new(x[0], y[1]), V2::new(x[1], y[1]), y[1] == 1.),
                        _ => (V2::new(x[0], y[0]), V2::new(x[0], y[1]), x[0] == 0.),
                    };
                    let hash = (key(a), key(b));
                    let p = if let Some(&p) = cache.get(&hash) {
                        p
                    } else {
                        let p = self.solve(a, b)?;
                        cache.insert(hash, p);
                        p
                    };
                    if border {
                        outer[k].push(component(p, k % 2));
                    }
                    roots.push(p);
                }
                let monotone = |axis: usize| {
                    let mut sign = None;
                    for b in 0..h - usize::from(axis == 1) {
                        for a in 0..w - usize::from(axis == 0) {
                            let index = b * w + a;
                            let d = net[index + if axis == 0 { 1 } else { w }] - net[index];
                            if d.abs() <= eps || sign.is_some_and(|s| s != (d > 0.)) {
                                return false;
                            }
                            sign = Some(d > 0.);
                        }
                    }
                    true
                };
                if roots.is_empty() && (monotone(0) || monotone(1)) {
                    continue;
                }
                let [a, b] = roots.as_slice() else {
                    return Ok(None);
                };
                let delta = *b - *a;
                let preferred = usize::from(delta.x.abs() > delta.y.abs());
                let Some(axis) = [preferred, 1 - preferred]
                    .into_iter()
                    .find(|&k| component(delta, 1 - k).abs() > 1e-8 && monotone(k))
                else {
                    return Ok(None);
                };
                let mut e = Edge::line(*a, *b);
                e.axis = axis;
                e.bracket = if axis == 0 { x } else { y };
                let (mid, dir) = self.evaluate(e, 0.5)?;
                let (_, g) = self.gradient(mid)?;
                if dir.perp().dot(g) < 0. {
                    e = e.flipped()
                }
                arcs.push(e);
                require(arcs.len() <= 1024, "Freeform seam limit exceeded.")?;
            }
        }
        if arcs.is_empty() && !self.field {
            return Ok(None);
        }
        for (k, stops) in outer.iter_mut().enumerate() {
            stops.sort_by(f64::total_cmp);
            let point = |q| match k {
                0 => V2::new(q, 0.),
                1 => V2::new(1., q),
                2 => V2::new(q, 1.),
                _ => V2::new(0., q),
            };
            for pair in stops.windows(2) {
                let mut e = Edge::line(point(pair[0]), point(pair[1]));
                if k >= 2 {
                    e = e.flipped();
                }
                arcs.push(e);
            }
        }
        Ok(Some(arcs))
    }
}

fn cycles(edges: Vec<Edge>) -> Result<Vec<Vec<Edge>>> {
    let mut outgoing = BTreeMap::new();
    for e in edges {
        require(
            outgoing.insert(key(e.start), e).is_none(),
            "Branched freeform intersection.",
        )?;
    }
    let mut paths = Vec::new();
    while let Some((&first, _)) = outgoing.first_key_value() {
        let mut path = Vec::new();
        let mut next = first;
        loop {
            let edge = outgoing
                .remove(&next)
                .ok_or(Error::new("Open freeform intersection."))?;
            next = key(edge.end);
            path.push(edge);
            if next == first {
                break;
            }
        }
        require(path.len() >= 2, "Collapsed freeform loop.")?;
        paths.push(path);
    }
    Ok(paths)
}
impl Isoline {
    pub fn build(
        sheets: [Arc<Surface>; 3],
        op: Boolean,
        bounds: Bounds,
        cancel: &AtomicBool,
    ) -> Result<Solid> {
        Self::construct(sheets, op, bounds, false, cancel)
    }
    fn construct(
        sheets: [Arc<Surface>; 3],
        op: Boolean,
        bounds: Bounds,
        field: bool,
        cancel: &AtomicBool,
    ) -> Result<Solid> {
        let mut model = Self {
            sheets,
            regions: Vec::new(),
            shells: 0,
            field,
            eps: if field { ABS_TOL } else { bounds.tol() },
        };
        let s = &model.sheets[0];
        require(
            [&s.u, &s.v].into_iter().all(|a| a.domain() == (0., 1.)),
            "Local seam isolation requires unit domains.",
        )?;
        let mut u_knots = s.u.knots[s.u.degree..=s.u.count].to_vec();
        u_knots.dedup();
        let mut edges = None;
        for n in [1, 2, 3, 5, 7, 11, 17, 25, 37, 53, 71] {
            edges = model.isolate(n, cancel)?;
            if edges.is_some() {
                break;
            }
        }
        let edges = edges.ok_or(Error::new(
            "Tangency or unresolved topology in freeform intersection.",
        ))?;
        let mut total = Sum::default();
        let mut volume = Sum::default();
        let mut budget = Budget {
            remaining: 2_000_000,
            cancel,
        };
        for positive in [true, false] {
            if !positive && op == Boolean::Difference {
                continue;
            }
            let mut directed = Vec::new();
            for &e in &edges {
                if e.axis != 2 {
                    directed.push(if positive { e } else { e.flipped() });
                } else {
                    let d = model.difference((e.start + e.end) * 0.5)?;
                    require(d.abs() > model.eps, "Ambiguous perimeter ownership.")?;
                    if (d > 0.) == positive {
                        directed.push(e);
                    }
                }
            }
            require(!directed.is_empty(), "Freeform trim result is empty.")?;
            let mut paths = cycles(directed)?;
            let supports = if field {
                [0, 1]
            } else {
                match op {
                    Boolean::Difference => [2, 1],
                    Boolean::Union => [0, if positive { 1 } else { 2 }],
                    Boolean::Intersection => [0, if positive { 2 } else { 1 }],
                }
            };
            let (lower, upper) = (&model.sheets[supports[0]], &model.sheets[supports[1]]);
            let mut areas = [Sum::default(); 2];
            for path in &mut paths {
                let mut signed = Sum::default();
                for edge in path {
                    let e = *edge;
                    let values = integrate(&mut budget, 0., 1., 0, &|t, b| {
                        let (p, d) = model.evaluate(e, t)?;
                        let (a, ax, ay) = lower.differential(p.x, p.y)?;
                        let (z, bx, by) = upper.differential(p.x, p.y)?;
                        let l = ax * d.x + ay * d.y;
                        let r = bx * d.x + by * d.y;
                        let wall = if field || e.axis == 2 {
                            (z.z - a.z) * l.xy().len()
                        } else {
                            0.
                        };
                        let [low, high, vol] = if d.y == 0. || p.x == 0. {
                            [0.; 3]
                        } else {
                            across(b, &u_knots, 0., p.x, |u, _| {
                                let (a, x, y) = lower.differential(u, p.y)?;
                                let (b, v, w) = upper.differential(u, p.y)?;
                                Ok([
                                    x.cross(y).len(),
                                    v.cross(w).len(),
                                    (b.z - a.z) * x.cross(y).z,
                                ])
                            })?
                        };
                        Ok([
                            p.x * d.y,
                            low * d.y,
                            high * d.y,
                            vol * d.y,
                            wall,
                            l.len(),
                            r.len(),
                        ])
                    })?;
                    signed.add(values[0]);
                    areas[0].add(values[1]);
                    areas[1].add(values[2]);
                    volume.add(values[3]);
                    edge.wall_area = values[4];
                    edge.lengths = [values[5], values[6]];
                    require(
                        (!field && e.axis != 2) || edge.wall_area > model.eps * model.eps,
                        "Collapsed freeform wall.",
                    )?;
                    total.add(edge.wall_area);
                }
                require(signed.get().abs() > 1e-12, "Unresolved freeform loop area.")?;
                if signed.get() > 0. {
                    model.shells += 1;
                }
            }
            let areas = areas.map(Sum::get);
            for area in areas {
                require(
                    area > model.eps * model.eps,
                    "Invalid freeform surface area.",
                )?;
                total.add(area);
            }
            model.regions.push(Region {
                paths,
                supports,
                areas,
            });
        }
        if op != Boolean::Difference {
            model.shells = 1;
        }
        let (volume, area) = (volume.get(), total.get());
        require(
            model.shells > 0
                && volume > area * model.eps / 8.
                && volume <= bounds.volume() + area * model.eps
                && area.is_finite(),
            "Unresolved freeform solid measures.",
        )?;
        Ok(Solid {
            shape: Shape::Isoline(Box::new(model)),
            volume,
            area,
            bounds,
        })
    }
}

impl Solid {
    /// Retain the positive region of a scalar rational spline in the common
    /// UV basis. Its zero set is evaluated implicitly, including closed loops.
    pub fn implicit_nurbs(
        lower: Surface,
        upper: Surface,
        values: &[f64],
        cancel: &AtomicBool,
    ) -> Result<Self> {
        let pair = [Arc::new(lower), Arc::new(upper)];
        let bounds = super::mantle::validate(&pair)?;
        require(
            values.len() == pair[0].control.len() && values.iter().all(|&v| valid(v)),
            "Invalid implicit trim controls.",
        )?;
        let scale = values.iter().map(|v| v.abs()).fold(0., f64::max);
        require(scale > ABS_TOL, "Unresolved implicit trim field.")?;
        let mut field = (*pair[0]).clone();
        for (control, &value) in field.control.iter_mut().zip(values) {
            control.xyz = V3::Z * (value / scale * control.w);
        }
        let [a, b] = pair;
        Isoline::construct(
            [a, b, Arc::new(field)],
            Boolean::Difference,
            bounds,
            true,
            cancel,
        )
    }
    /// Evaluate one oriented parameter edge on a local intersection result.
    /// Returns UV and the lower/upper endpoints of the material span.
    pub fn seam_point(
        &self,
        region: usize,
        path: usize,
        edge: usize,
        t: f64,
    ) -> Result<(V2, V3, V3)> {
        let Shape::Isoline(m) = &self.shape else {
            return Err(Error::new("No local intersection graph."));
        };
        let r = m
            .regions
            .get(region)
            .ok_or(Error::new("Missing seam region."))?;
        let e = r
            .paths
            .get(path)
            .and_then(|p| p.get(edge))
            .ok_or(Error::new("Missing seam edge."))?;
        let (uv, _) = m.evaluate(*e, t)?;
        let [a, b] = r.supports;
        Ok((uv, m.sheets[a].at(uv.x, uv.y)?, m.sheets[b].at(uv.x, uv.y)?))
    }
    pub fn seam_paths(&self) -> Result<Vec<Vec<usize>>> {
        let Shape::Isoline(m) = &self.shape else {
            return Err(Error::new("No local intersection graph."));
        };
        Ok(m.regions
            .iter()
            .map(|r| r.paths.iter().map(Vec::len).collect())
            .collect())
    }
}
