//! Lamina. Trimmed graph surfaces on a shared positive rational tensor grid.
//! A material interval has two exact support surfaces and two implicit
//! parameter-space boundary curves. All measurements precede tessellation.
use super::{Axis, H, Surface};
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

#[derive(Debug, Clone, Copy, PartialEq)]
struct Seam {
    a: usize,
    b: usize,
    low: f64,
    high: f64,
}
impl Seam {
    fn fixed(v: f64) -> Self {
        Self {
            a: 0,
            b: 0,
            low: v,
            high: v,
        }
    }
    fn shared(self, i: usize, j: usize) -> bool {
        i == j || (i == self.a && j == self.b) || (i == self.b && j == self.a)
    }
}
#[derive(Clone, Debug)]
pub(crate) struct Band {
    bounds: [Seam; 2],
    pub sheets: [usize; 2],
    // bottom, top, u-min, u-max, v-min, v-max
    pub areas: [f64; 6],
    // boundary lengths on each sheet, in the same side order
    pub lengths: [[f64; 4]; 2],
}
#[derive(Clone, Copy)]
pub(crate) struct Cut {
    pub t: f64,
    pub slope: f64,
    pair: [usize; 2],
}
#[derive(Debug, Clone)]
pub(crate) struct Lamina {
    // Index zero is the shared flat datum.
    surfaces: Vec<Arc<Surface>>,
    truth: Vec<bool>,
    pub bands: Vec<Band>,
    pub shells: usize,
    pub swapped: bool,
    eps: f64,
}

/// A trimmed UV interval at a fixed section parameter. When swapped,
/// the section parameter is v and the returned interval is along u.
#[derive(Clone, Copy, Debug)]
pub struct Section {
    pub swapped: bool,
    pub interval: [f64; 2],
    pub lower: usize,
    pub upper: usize,
}

impl Surface {
    pub(super) fn level(&self, z: f64) -> Self {
        let mut flat = self.clone();
        for h in &mut flat.control {
            h.xyz.z = z * h.w;
        }
        flat
    }
    pub(super) fn cartesian(&self) -> Result<bool> {
        for (i, h) in self.control.iter().enumerate() {
            let a = self.control[i % self.u.count];
            let b = self.control[i / self.u.count * self.u.count];
            let p = h.project()?;
            let eps = 32. * f64::EPSILON * p.xy().max_abs().max(1.);
            if h.w * self.control[0].w != a.w * b.w
                || (a.project()?.x - p.x).abs() > eps
                || (b.project()?.y - p.y).abs() > eps
            {
                return Ok(false);
            }
        }
        Ok(true)
    }
    fn graph_bounds(&self, base: f64) -> Result<Bounds> {
        require(
            valid(base) && self.control.len() <= 4096 && self.u.degree <= 8 && self.v.degree <= 8,
            "Invalid datum or unsupported graph patch size.",
        )?;
        let cols = self.u.count;
        let rows = self.v.count;
        let mut bounds = Bounds::point(self.control[0].project()?.xy().at(base));
        for h in &self.control {
            bounds.include(h.project()?);
        }
        let eps = bounds.tol();
        let xy_error = 16.
            * f64::EPSILON
            * bounds
                .lo
                .xy()
                .max_abs()
                .max(bounds.hi.xy().max_abs())
                .max(1.);
        // Separable weights and strictly ordered coordinates ensure a
        // one-to-one rectangular projection, independent of height.
        let mut rectangular = true;
        for j in 0..rows {
            for i in 0..cols {
                let k = j * cols + i;
                let h = self.control[k];
                let p = h.project()?;
                let a = self.control[i];
                let b = self.control[j * cols];
                let w = self.control[0].w;
                rectangular &= h.w * w == a.w * b.w
                    && (p.x - a.project()?.x).abs() <= xy_error
                    && (p.y - b.project()?.y).abs() <= xy_error
                    && (i == 0 || p.x - self.control[k - 1].project()?.x > eps)
                    && (j == 0 || p.y - self.control[k - cols].project()?.y > eps);
                require(p.z - base > eps, "Roof reaches the base or crosses it.")?;
            }
        }
        if !rectangular {
            super::mantle::projection(self, eps)?;
        }
        for axis in [&self.u, &self.v] {
            require(
                (axis.degree + 1..axis.count)
                    .all(|i| axis.knots[i] > axis.knots[i + 1 - axis.degree]),
                "Interior graph knots must preserve tangent continuity.",
            )?;
        }
        Ok(bounds)
    }
}
impl Solid {
    /// Close an ordered tensor-product surface down to a plane at base_z.
    pub fn under_surface(surface: Surface, base_z: f64, cancel: &AtomicBool) -> Result<Self> {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let bounds = surface.graph_bounds(base_z)?;
        let datum = surface.level(base_z);
        Lamina {
            surfaces: vec![Arc::new(datum), Arc::new(surface)],
            truth: vec![false, true],
            swapped: false,
            bands: Vec::new(),
            shells: 0,
            eps: bounds.tol(),
        }
        .finish(bounds, cancel)
    }
    /// Borrow the original support, including the datum at index zero.
    pub fn nurbs_support(&self, i: usize) -> Option<&Surface> {
        match &self.shape {
            Shape::Isoline(m) if !m.field || i < 2 => m.sheets.get(i).map(Arc::as_ref),
            Shape::Mantle(m) => m.sheets.get(i).map(Arc::as_ref),
            Shape::Lamina(m) => m.surfaces.get(i).map(Arc::as_ref),
            Shape::Oculus(o) if i == 1 => Some(o.roof.as_ref()),
            _ => None,
        }
    }
    /// Parameter-space point on the roof and its shared 3D position on the
    /// cylindrical trim. Angle is in radians about positive world Z.
    pub fn nurbs_bore_rim(&self, angle: f64) -> Result<(V2, V3)> {
        let Shape::Oculus(o) = &self.shape else {
            return Err(Error::new("No cylindrical NURBS trim."));
        };
        require(angle.abs() <= 1e6, "Invalid trim angle.")?;
        let xy = o.center + V2::new(angle.cos(), angle.sin()) * o.radius;
        let uv = V2::new(o.roof.invert(xy.x, false)?, o.roof.invert(xy.y, true)?);
        Ok((uv, o.roof.at(uv.x, uv.y)?))
    }
    pub fn nurbs_sections(&self, u: f64) -> Result<Vec<Section>> {
        let Shape::Lamina(m) = &self.shape else {
            return Err(Error::new("No local NURBS trim domain."));
        };
        require(
            (m.axis(false).domain().0..=m.axis(false).domain().1).contains(&u),
            "Section outside knot domain.",
        )?;
        m.bands
            .iter()
            .map(|band| {
                let [a, b] = m.cuts(band, u)?;
                Ok(Section {
                    swapped: m.swapped,
                    interval: [a.t, b.t],
                    lower: band.sheets[0],
                    upper: band.sheets[1],
                })
            })
            .collect()
    }
}

fn flat_stock(template: &Lamina, s: &Solid) -> Result<Lamina> {
    let boxes = s.boxes()?;
    let reference = &template.surfaces[0];
    let p = reference.control[0].project()?;
    let q = reference.control.last().unwrap().project()?;
    let b = s.bounds();
    require(
        reference.cartesian()?
            && boxes.len() == 1
            && (b.lo - p).len() <= template.eps * 0.01
            && (b.hi.xy() - q.xy()).len() <= template.eps * 0.01,
        "Block must share the spline footprint and datum.",
    )?;
    let mut m = template.clone();
    m.surfaces = vec![reference.clone(), Arc::new(reference.level(b.hi.z))];
    m.truth = vec![false, true];
    Ok(m)
}

pub(crate) fn combine(a: &Solid, b: &Solid, op: Boolean, cancel: &AtomicBool) -> Result<Solid> {
    if let Shape::Lamina(m) = &a.shape
        && b.spindle().is_some()
    {
        return Oculus::build(a, m, b, op, false, cancel);
    }
    if let Shape::Lamina(m) = &b.shape
        && a.spindle().is_some()
    {
        return Oculus::build(b, m, a, op, true, cancel);
    }
    let flat;
    let (left, right) = match (&a.shape, &b.shape) {
        (Shape::Lamina(x), Shape::Lamina(y)) => (x.as_ref(), y.as_ref()),
        (Shape::Lamina(x), _) => {
            let Ok(candidate) = flat_stock(x, b) else {
                return super::mantle::mixed(a, b, op, cancel);
            };
            flat = candidate;
            (x.as_ref(), &flat)
        }
        (_, Shape::Lamina(y)) => {
            let Ok(candidate) = flat_stock(y, a) else {
                return super::mantle::mixed(a, b, op, cancel);
            };
            flat = candidate;
            (&flat, y.as_ref())
        }
        _ => return Err(Error::new("Missing NURBS operand.")),
    };
    let (mut surfaces, refined) = common_basis(left, right)?;
    let mut mapping = Vec::new();
    for sheet in refined.iter().skip(1) {
        let i = surfaces.iter().position(|s| s == sheet).unwrap_or_else(|| {
            surfaces.push(sheet.clone());
            surfaces.len() - 1
        });
        require(i > 0, "Invalid NURBS datum.")?;
        mapping.push(i - 1);
    }
    require(surfaces.len() <= 9, "NURBS support limit exceeded.")?;
    let truth = (0..(1usize << (surfaces.len() - 1)))
        .map(|mask| {
            let l = left.truth[mask & (left.truth.len() - 1)];
            let sub = mapping
                .iter()
                .enumerate()
                .fold(0, |bits, (j, i)| bits | (((mask >> i) & 1) << j));
            let r = right.truth[sub];
            match op {
                Boolean::Union => l || r,
                Boolean::Difference => l && !r,
                Boolean::Intersection => l && r,
            }
        })
        .collect();
    let bounds = a.bounds().union(b.bounds());
    let pair = if left.surfaces.len() == 2 && right.surfaces.len() == 2 && surfaces.len() == 3 {
        Some([
            surfaces[0].clone(),
            surfaces[1].clone(),
            surfaces[2].clone(),
        ])
    } else {
        None
    };
    Lamina {
        surfaces,
        truth,
        swapped: false,
        bands: vec![],
        shells: 0,
        eps: bounds.tol(),
    }
    .finish(bounds, cancel)
    .or_else(|e| {
        let Some(pair) = pair else { return Err(e) };
        super::isoline::Isoline::build(pair, op, bounds, cancel)
    })
}

impl Lamina {
    pub fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.truth.capacity()
            + self.bands.capacity() * size_of::<Band>()
            + self
                .surfaces
                .iter()
                .map(|s| {
                    s.control.capacity() * size_of::<H>()
                        + (s.u.knots.capacity() + s.v.knots.capacity()) * 8
                        + size_of::<Surface>()
                })
                .sum::<usize>()
    }
    fn axis(&self, second: bool) -> &Axis {
        if self.swapped == second {
            &self.surfaces[0].u
        } else {
            &self.surfaces[0].v
        }
    }
    pub(super) fn full_supports(&self) -> Result<Vec<Arc<Surface>>> {
        require(
            self.bands.len() == 1 && self.bands[0].bounds.iter().all(|b| b.a == 0),
            "Only a full parameter patch can accept an additional polygon trim.",
        )?;
        Ok(self.bands[0]
            .sheets
            .map(|i| self.surfaces[i].clone())
            .to_vec())
    }
    pub fn minimum_divisions(&self) -> usize {
        self.axis(false)
            .degree
            .max(self.axis(true).degree)
            .max(2)
            .next_power_of_two()
    }
    pub fn stations(&self, second: bool) -> Vec<f64> {
        let a = self.axis(second);
        let mut ts = a.knots[a.degree..=a.count].to_vec();
        ts.dedup();
        ts
    }
    fn height(&self, i: usize, u: f64, v: f64) -> Result<f64> {
        let p = if self.swapped {
            self.surfaces[i].at(v, u)?
        } else {
            self.surfaces[i].at(u, v)?
        };
        Ok(p.z)
    }
    fn jet(&self, i: usize, u: f64, v: f64) -> Result<(V3, V3, V3)> {
        if self.swapped {
            let (p, y, x) = self.surfaces[i].differential(v, u)?;
            Ok((p, x, y))
        } else {
            self.surfaces[i].differential(u, v)
        }
    }

    // For every fixed u, the homogeneous height difference is a
    // univariate spline. The rows are convex combinations in u. A single
    // strict sign change bounds the number of roots by one for every u.
    fn isolate(&self, a: usize, b: usize, work: &mut usize) -> Result<Vec<Seam>> {
        let n = self.axis(false).count;
        let axis = self.axis(true);
        let index = |i: usize, j: usize| {
            if self.swapped {
                i * axis.count + j
            } else {
                j * n + i
            }
        };
        let h = |i, j| {
            let p = self.surfaces[a].control[index(i, j)];
            let q = self.surfaces[b].control[index(i, j)];
            H {
                xyz: V3::Z * (p.xyz.z - q.xyz.z),
                w: p.w,
            }
        };
        let sign = |row: &[H]| -> i8 {
            let u = self.axis(false);
            let sign = if row[0].xyz.z > 0. { 1 } else { -1 };
            let clear = |h: &H| h.xyz.z * (sign as f64) > self.eps * h.w;
            if row.iter().all(clear) {
                return sign;
            }
            if !clear(&row[0]) || !clear(&row[n - 1]) {
                return 0;
            }
            // Loose control hulls can straddle the plane even when the
            // coefficient remains strictly on one side over the whole span.
            let mut limit = 512;
            for k in u.degree..u.count {
                if u.knots[k] == u.knots[k + 1] {
                    continue;
                }
                let controls: Vec<_> = (0..=u.degree)
                    .map(|j| {
                        u.blossom(
                            k,
                            |i| row[i],
                            |r| u.knots[k + usize::from(r > u.degree - j)],
                        )
                        .0
                    })
                    .collect();
                let mut stack = vec![(controls, 0)];
                while let Some((c, d)) = stack.pop() {
                    if c.iter().all(clear) {
                        continue;
                    }
                    if !clear(&c[0]) || !clear(&c[u.degree]) || d >= 16 || limit == 0 {
                        return 0;
                    }
                    limit -= 1;
                    let (left, right) = super::split(c);
                    stack.extend([(left, d + 1), (right, d + 1)]);
                }
            }
            sign
        };
        // A single variation in the entire spline also proves a unique
        // root when its path passes through an interior knot.
        if axis.count > axis.degree + 1 {
            let flags: Vec<_> = (0..axis.count)
                .map(|j| sign(&(0..n).map(|i| h(i, j)).collect::<Vec<_>>()))
                .collect();
            let first = flags[0];
            let last = flags[axis.count - 1];
            if first != 0
                && first == -last
                && flags.iter().take_while(|&&s| s == first).count()
                    + flags.iter().rev().take_while(|&&s| s == last).count()
                    >= axis.count - 1
            {
                let (low, high) = axis.domain();
                return Ok(vec![Seam { a, b, low, high }]);
            }
        }
        let mut result = Vec::new();
        for k in axis.degree..axis.count {
            let (lo, hi) = (axis.knots[k], axis.knots[k + 1]);
            if lo == hi {
                continue;
            }
            let rows: Vec<Vec<H>> = (0..=axis.degree)
                .map(|j| {
                    (0..n)
                        .map(|i| {
                            axis.blossom(
                                k,
                                |t| h(i, t),
                                |r| axis.knots[k + usize::from(r > axis.degree - j)],
                            )
                            .0
                        })
                        .collect()
                })
                .collect();
            let mut stack = vec![(lo, hi, rows, 0)];
            while let Some((l, r, rows, depth)) = stack.pop() {
                *work = work
                    .checked_sub(n * rows.len())
                    .ok_or(Error::new("NURBS isolation work limit reached."))?;
                let flags: Vec<_> = rows.iter().map(|row| sign(row)).collect();
                let start = flags[0];
                let end = flags[axis.degree];
                require(
                    start != 0 && end != 0,
                    "Seam reaches or crosses a knot-span boundary.",
                )?;
                if flags.iter().all(|&f| f == start) {
                    continue;
                }
                let prefix = flags.iter().take_while(|&&f| f == start).count();
                let suffix = flags.iter().rev().take_while(|&&f| f == end).count();
                let unique = start != end && prefix + suffix >= axis.degree;
                // Tighten intervals so separated seams can be ordered.
                if unique && depth >= 12 {
                    result.push(Seam {
                        a,
                        b,
                        low: l,
                        high: r,
                    });
                    continue;
                }
                require(depth < 20, "Unresolved tangency or root cluster.")?;
                let mut left = vec![vec![]; rows.len()];
                let mut right = left.clone();
                for i in 0..n {
                    let (x, y) = super::split(rows.iter().map(|row| row[i]).collect());
                    for j in 0..rows.len() {
                        left[j].push(x[j]);
                        right[j].push(y[j]);
                    }
                }
                if sign(&right[0]) == 0 && unique {
                    result.push(Seam {
                        a,
                        b,
                        low: l,
                        high: r,
                    });
                } else {
                    let mid = l + (r - l) * 0.5;
                    require(mid > l && mid < r, "Unresolved seam parameter.")?;
                    stack.extend([(mid, r, right, depth + 1), (l, mid, left, depth + 1)]);
                }
            }
        }
        Ok(result)
    }
    fn root(&self, e: Seam, u: f64) -> Result<Cut> {
        if e.a == 0 {
            return Ok(Cut {
                t: e.low,
                slope: 0.,
                pair: [0, 0],
            });
        }
        let (mut lo, mut hi) = (e.low, e.high);
        let diff = |t| -> Result<f64> { Ok(self.height(e.a, u, t)? - self.height(e.b, u, t)?) };
        let positive = diff(lo)? > 0.;
        require((diff(hi)? > 0.) != positive, "Invalid seam bracket.")?;
        let mut v = lo + (hi - lo) * 0.5;
        for _ in 0..64 {
            let (a, ax, ay) = self.jet(e.a, u, v)?;
            let (b, bx, by) = self.jet(e.b, u, v)?;
            let d = a.z - b.z;
            let dy = ay.z - by.z;
            let step = d / dy;
            if d.abs() <= self.eps * 0.01 && step.abs() <= 1e-12 * (e.high - e.low) {
                require(
                    dy.abs() * (e.high - e.low) > self.eps && (a - b).len() <= self.eps,
                    "Unresolved seam derivative or residual.",
                )?;
                return Ok(Cut {
                    t: v,
                    slope: (bx.z - ax.z) / dy,
                    pair: [e.a, e.b],
                });
            }
            if (d > 0.) == positive {
                lo = v
            } else {
                hi = v
            }
            let next = v - step;
            v = if next > lo && next < hi {
                next
            } else {
                lo + (hi - lo) * 0.5
            };
        }
        Err(Error::new("NURBS seam did not converge."))
    }
    pub fn cuts(&self, band: &Band, u: f64) -> Result<[Cut; 2]> {
        Ok([self.root(band.bounds[0], u)?, self.root(band.bounds[1], u)?])
    }
    pub fn positions(&self, band: &Band, cuts: [Cut; 2], u: f64, v: f64) -> Result<[V3; 2]> {
        let at = |mut i: usize| {
            for cut in cuts {
                if v == cut.t && cut.pair[1] == i {
                    i = cut.pair[0];
                }
            }
            let surface: &Surface = &self.surfaces[i];
            if self.swapped {
                surface.at(v, u)
            } else {
                surface.at(u, v)
            }
        };
        Ok([at(band.sheets[0])?, at(band.sheets[1])?])
    }
    pub fn side_normal(&self, u: f64, v: f64, side: usize) -> Result<V3> {
        let (_, du, dv) = self.jet(0, u, v)?;
        let tangent = if side < 2 { dv.xy() } else { du.xy() };
        let mut n = tangent.perp().at(0.).unit()?;
        if self.swapped != (side == 1 || side == 2) {
            n = -n;
        }
        Ok(n)
    }
    pub fn sample(
        &self,
        band: &Band,
        cuts: [Cut; 2],
        u: f64,
        v: f64,
        side: usize,
    ) -> Result<(V3, V3)> {
        let i = band.sheets[side];
        let (mut p, x, y) = self.jet(i, u, v)?;
        for cut in cuts {
            if v == cut.t && cut.pair[1] == i && i != 0 {
                p.z = self.height(cut.pair[0], u, v)?;
            }
        }
        let n = x.cross(y).unit()?;
        Ok((p, if (n.z > 0.) == (side == 1) { n } else { -n }))
    }
}

impl Lamina {
    fn partition(&self, cancel: &AtomicBool) -> Result<Vec<Band>> {
        let mut seams = Vec::new();
        let mut work = 1_000_000;
        for a in 1..self.surfaces.len() {
            for b in a + 1..self.surfaces.len() {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                seams.extend(self.isolate(a, b, &mut work)?);
            }
        }
        let (u, _) = self.axis(false).domain();
        let (v0, v1) = self.axis(true).domain();
        require(seams.len() <= 64, "Too many NURBS seams.")?;
        seams.sort_by(|a, b| a.low.total_cmp(&b.low));
        require(
            seams.windows(2).all(|p| p[0].high <= p[1].low),
            "Seam order cannot be established.",
        )?;
        seams.insert(0, Seam::fixed(v0));
        seams.push(Seam::fixed(v1));
        let mut bands: Vec<Band> = Vec::new();
        for pair in seams.windows(2) {
            let bounds = [pair[0], pair[1]];
            let l = self.root(bounds[0], u)?.t;
            let r = self.root(bounds[1], u)?.t;
            let mid = l + (r - l) * 0.5;
            let mut levels = Vec::new();
            for i in 1..self.surfaces.len() {
                levels.push((self.height(i, u, mid)?, i));
            }
            levels.sort_by(|a, b| a.0.total_cmp(&b.0));
            require(
                levels.windows(2).all(|p| p[1].0 - p[0].0 > self.eps),
                "Unresolved NURBS height ordering.",
            )?;
            let mut mask = self.truth.len() - 1;
            let mut start = 0;
            let mut selected = Vec::new();
            for (_, i) in levels {
                let before = self.truth[mask];
                mask &= !(1 << (i - 1));
                if !before && self.truth[mask] {
                    start = i;
                }
                if before && !self.truth[mask] {
                    selected.push([start, i]);
                }
            }
            for pair in selected.windows(2) {
                require(
                    bounds.iter().all(|e| !e.shared(pair[0][1], pair[1][0])),
                    "Height intervals pinch at a seam.",
                )?;
            }
            for sheets in selected {
                if let Some(last) = bands
                    .iter_mut()
                    .rev()
                    .find(|b| b.bounds[1] == bounds[0] && b.sheets == sheets)
                {
                    last.bounds[1] = bounds[1];
                    continue;
                }
                bands.push(Band {
                    bounds,
                    sheets,
                    areas: [0.; 6],
                    lengths: [[0.; 4]; 2],
                });
            }
        }
        require(!bands.is_empty(), "Boolean result is empty.")?;
        Ok(bands)
    }
    fn finish(mut self, bounds: Bounds, cancel: &AtomicBool) -> Result<Solid> {
        let mut bands = match self.partition(cancel) {
            Ok(v) => v,
            Err(_) => {
                self.swapped = true;
                self.partition(cancel)?
            }
        };
        let mut shells = 0;
        for (i, b) in bands.iter().enumerate() {
            for k in 0..2 {
                let e = b.bounds[k];
                if e.a == 0 {
                    if k == 0 {
                        shells += 1;
                    }
                    continue;
                }
                let mut matches = 0;
                for (j, n) in bands.iter().enumerate() {
                    if i == j || n.bounds[1 - k] != e {
                        continue;
                    }
                    let connected = (0..2).all(|side| e.shared(b.sheets[side], n.sheets[side]));
                    if connected {
                        matches += 1;
                    } else {
                        require(
                            !b.sheets
                                .iter()
                                .any(|&x| n.sheets.iter().any(|&y| e.shared(x, y))),
                            "Nonmanifold contact between height intervals.",
                        )?;
                    }
                }
                let collapsed = e.shared(b.sheets[0], b.sheets[1]);
                require(
                    matches == usize::from(!collapsed),
                    "Open or pinched NURBS seam.",
                )?;
                if collapsed {
                    if k == 0 {
                        shells += 1;
                    }
                }
            }
        }
        let mut volume = Sum::default();
        let mut area = Sum::default();
        let mut budget = Budget {
            cancel,
            remaining: 1_000_000,
        };
        for band in &mut bands {
            volume.add(self.measure(band, &mut budget)?);
            for a in band.areas {
                area.add(a);
            }
        }
        self.bands = bands;
        self.shells = shells;
        let (volume, area) = (volume.get(), area.get());
        require(
            area.is_finite()
                && volume.is_finite()
                && volume > area * self.eps / 8.
                && volume <= bounds.volume() + self.eps * area,
            "Unresolved NURBS area or volume.",
        )?;
        Ok(Solid {
            shape: Shape::Lamina(Box::new(self)),
            bounds,
            area,
            volume,
        })
    }
}

// Paired Gauss rules. Split at knots before testing convergence so narrow
// spans are never skipped. The integral error estimate is numerical.
pub(crate) struct Budget<'a> {
    pub(crate) cancel: &'a AtomicBool,
    pub(crate) remaining: usize,
}
pub(crate) fn integrate<const N: usize>(
    budget: &mut Budget<'_>,
    l: f64,
    r: f64,
    depth: usize,
    f: &impl Fn(f64, &mut Budget<'_>) -> Result<[f64; N]>,
) -> Result<[f64; N]> {
    require(!budget.cancel.load(Ordering::Relaxed), "Canceled.")?;
    require(
        depth <= 14 && budget.remaining >= 12,
        "Surface integration limit reached.",
    )?;
    budget.remaining -= 12;
    let h = (r - l) * 0.5;
    let mid = l + h;
    let mut estimate = [0.; N];
    let mut coarse = [0.; N];
    for (out, nodes) in [
        (
            &mut coarse,
            &[
                (0.3399810435848563, 0.6521451548625461),
                (0.8611363115940526, 0.34785484513745385),
            ][..],
        ),
        (
            &mut estimate,
            &[
                (0.1834346424956498, 0.362683783378362),
                (0.525532409916329, 0.3137066458778873),
                (0.7966664774136267, 0.22238103445337448),
                (0.9602898564975363, 0.10122853629037626),
            ][..],
        ),
    ] {
        for &(s, w) in nodes {
            for t in [mid - h * s, mid + h * s] {
                let v = f(t, budget)?;
                for j in 0..N {
                    out[j] += v[j] * w * h;
                }
            }
        }
    }
    if (0..N).all(|i| (estimate[i] - coarse[i]).abs() <= 1e-9 * estimate[i].abs() + 1e-13) {
        return Ok(estimate);
    }
    let x = integrate(budget, l, mid, depth + 1, f)?;
    let y = integrate(budget, mid, r, depth + 1, f)?;
    Ok(std::array::from_fn(|i| x[i] + y[i]))
}
pub(super) fn across<const N: usize>(
    budget: &mut Budget<'_>,
    stations: &[f64],
    l: f64,
    r: f64,
    f: impl Fn(f64, &mut Budget<'_>) -> Result<[f64; N]>,
) -> Result<[f64; N]> {
    let mut sums = [Sum::default(); N];
    for span in stations.windows(2) {
        let (a, b) = (l.max(span[0]), r.min(span[1]));
        if a >= b {
            continue;
        }
        let values = integrate(budget, a, b, 0, &f)?;
        for i in 0..N {
            sums[i].add(values[i]);
        }
    }
    Ok(sums.map(Sum::get))
}

impl Lamina {
    fn measure(&self, band: &mut Band, budget: &mut Budget<'_>) -> Result<f64> {
        let us = self.stations(false);
        let vs = self.stations(true);
        let (u0, u1) = self.axis(false).domain();
        let [lo, hi] = band.sheets;
        let span = |u: f64, budget: &mut Budget<'_>| -> Result<[f64; 9]> {
            let cuts = self.cuts(band, u)?;
            let [volume, bottom, top] = across(budget, &vs, cuts[0].t, cuts[1].t, |v, _| {
                let (p, x, y) = self.jet(lo, u, v)?;
                let (q, a, b) = self.jet(hi, u, v)?;
                let jac = x.cross(y);
                require(q.z > p.z && jac.z.abs() > 0., "Inverted trim interval.")?;
                Ok([(q.z - p.z) * jac.z.abs(), jac.len(), a.cross(b).len()])
            })?;
            let mut out = [volume, bottom, top, 0., 0., 0., 0., 0., 0.];
            for (k, cut) in cuts.into_iter().enumerate() {
                let (p, x, y) = self.jet(lo, u, cut.t)?;
                let (q, a, b) = self.jet(hi, u, cut.t)?;
                if band.bounds[k].a == 0 {
                    out[3 + k] = (q.z - p.z) * x.xy().len();
                }
                out[5 + k] = (x + y * cut.slope).len();
                out[7 + k] = (a + b * cut.slope).len();
            }
            Ok(out)
        };
        let total = across(budget, &us, u0, u1, span)?;
        for (k, u) in [u0, u1].into_iter().enumerate() {
            let [a, b] = self.cuts(band, u)?;
            let values = across(budget, &vs, a.t, b.t, |v, _| {
                let (p, _, d) = self.jet(lo, u, v)?;
                let (q, _, e) = self.jet(hi, u, v)?;
                Ok([(q.z - p.z) * d.xy().len(), d.len(), e.len()])
            })?;
            band.areas[2 + k] = values[0];
            for side in 0..2 {
                band.lengths[side][k] = values[1 + side];
            }
        }
        band.areas[0] = total[1];
        band.areas[1] = total[2];
        for k in 0..2 {
            band.areas[4 + k] = total[3 + k];
            for side in 0..2 {
                band.lengths[side][2 + k] = total[5 + 2 * side + k];
            }
        }
        require(
            band.areas[..4].iter().all(|a| *a > self.eps * self.eps),
            "Unresolved NURBS face.",
        )?;
        Ok(total[0])
    }
}

/// A full cylindrical trim in a graph surface. The perimeter is parameterized
/// by physical angle, with inverse projection into the original UV domain.
#[derive(Clone, Debug)]
pub(crate) struct Oculus {
    pub roof: Arc<Surface>,
    pub center: V2,
    pub radius: f64,
    pub stock: Bounds,
    pub low: f64,
    pub high: f64,
    pub outside: bool,
    pub above: bool,
    pub roof_area: f64,
    pub rim_length: f64,
    pub cylinder_area: f64,
    pub walls: [f64; 4],
    pub perimeter: [f64; 4],
}
impl Oculus {
    pub fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.roof.control.capacity() * size_of::<H>()
            + (self.roof.u.knots.capacity() + self.roof.v.knots.capacity()) * 8
    }
}
impl Surface {
    pub(super) fn invert(&self, coord: f64, is_y: bool) -> Result<f64> {
        let surface = self;
        let axis = if is_y { &surface.v } else { &surface.u };
        let row = |i| surface.control[if is_y { i * surface.u.count } else { i }];
        let d = usize::from(is_y);
        let a = row(0).project()?.axis(d);
        let b = row(axis.count - 1).project()?.axis(d);
        let (mut lo, mut hi) = axis.domain();
        let mut t = lo + (hi - lo) * ((coord - a) / (b - a)).clamp(0., 1.);
        let residual = 32. * f64::EPSILON * a.abs().max(b.abs()).max(1.);
        for _ in 0..64 {
            let (p, dp) = axis.jet(t, axis.span(t)?, row)?;
            let f = p.axis(d) - coord;
            if f.abs() <= residual {
                return Ok(t);
            }
            if f > 0. {
                hi = t
            } else {
                lo = t
            }
            let next = t - f / dp.axis(d);
            t = if next > lo && next < hi {
                next
            } else {
                lo + (hi - lo) * 0.5
            };
        }
        Err(Error::new("Inverse NURBS projection did not converge."))
    }
}
impl Oculus {
    pub fn at(&self, p: V2) -> Result<(V3, V3)> {
        let (u, v) = (self.roof.invert(p.x, false)?, self.roof.invert(p.y, true)?);
        let (q, du, dv) = self.roof.differential(u, v)?;
        let normal = du.cross(dv).unit()?;
        require(
            (q.xy() - p).len() <= self.stock.tol() && normal.z > 1e-8,
            "Invalid projected NURBS normal or position.",
        )?;
        Ok((p.at(q.z), normal))
    }
    fn build(
        stock: &Solid,
        m: &Lamina,
        tool: &Solid,
        op: Boolean,
        reverse: bool,
        cancel: &AtomicBool,
    ) -> Result<Solid> {
        use std::f64::consts::{PI, TAU};
        let tube = crate::crossing::Tube::read(tool)?;
        let s = stock.bounds();
        let t = tool.bounds();
        let eps = s.tol().max(t.tol());
        let r = tube.radius;
        let center = tube.base.xy();
        require(
            m.surfaces[0].cartesian()?
                && m.surfaces.len() == 2
                && m.bands.len() == 1
                && m.bands[0].sheets == [0, 1]
                && tube.axis.xy() == V2::ZERO
                && (s.lo.z == t.lo.z || s.lo.z - t.lo.z > eps)
                && t.hi.z - s.hi.z > eps
                && t.lo.x - s.lo.x > eps
                && t.lo.y - s.lo.y > eps
                && s.hi.x - t.hi.x > eps
                && s.hi.y - t.hi.y > eps,
            "Cylindrical trim requires a fully penetrating vertical tool inside one patch.",
        )?;
        require(
            m.axis(false).degree + 1 == m.axis(false).count
                && m.axis(true).degree + 1 == m.axis(true).count,
            "A cylindrical trim requires a single rational patch.",
        )?;
        let outside = op == Boolean::Union || op == Boolean::Difference && !reverse;
        let above = op == Boolean::Union || op == Boolean::Difference && reverse;
        let band = &m.bands[0];
        let mut shape = Self {
            roof: m.surfaces[1].clone(),
            center,
            radius: r,
            stock: s,
            low: t.lo.z,
            high: t.hi.z,
            outside,
            above,
            roof_area: 0.,
            rim_length: 0.,
            cylinder_area: 0.,
            walls: band.areas[2..].try_into().unwrap(),
            perimeter: band.lengths[1],
        };
        let mut budget = Budget {
            remaining: 750000,
            cancel,
        };
        let stations: Vec<_> = (0..=8).map(|i| i as f64 * TAU / 8.).collect();
        let [plug, area, lateral, length] =
            across(&mut budget, &stations, 0., TAU, |theta, budget| {
                let d = V2::new(theta.cos(), theta.sin());
                let (p, n) = shape.at(center + d * r)?;
                let [vol, top] = integrate(budget, 0., r, 0, &|x, _| {
                    let (p, n) = shape.at(center + d * x)?;
                    Ok([(p.z - s.lo.z) * x, x / n.z])
                })?;
                let speed = r * (n.xy().dot(d.perp()) / n.z).hypot(1.);
                Ok([vol, top, r * (p.z - s.lo.z), speed])
            })?;
        let disk = PI * r * r;
        let lower = s.lo.z - t.lo.z;
        let height = t.hi.z - s.lo.z;
        shape.roof_area = if outside { band.areas[1] - area } else { area };
        shape.cylinder_area = if above {
            TAU * r * height - lateral
        } else {
            lateral
        };
        shape.rim_length = length;
        let mut total = shape.roof_area + shape.cylinder_area;
        if outside {
            total += shape.walls.iter().sum::<f64>() + band.areas[0] - disk;
        }
        if above {
            total += disk + TAU * r * lower;
        }
        if !outside && !above || outside && above {
            total += disk;
        }
        if !outside && above && lower > 0. {
            total += 2. * disk;
        }
        let volume = match (outside, above) {
            (true, true) => stock.volume() + tool.volume() - plug,
            (true, false) => stock.volume() - plug,
            (false, true) => tool.volume() - plug,
            (false, false) => plug,
        };
        let bounds = match (outside, above) {
            (true, true) => s.union(t),
            (true, false) => s,
            (false, true) => t,
            (false, false) => Bounds {
                lo: t.lo.xy().at(s.lo.z),
                hi: t.hi.xy().at(s.hi.z),
            },
        };
        require(
            shape.roof_area > eps * eps
                && shape.cylinder_area > eps * eps
                && volume > total * eps / 8.
                && plug > 0.
                && plug < stock.volume()
                && plug < tool.volume(),
            "Unresolved cylindrical NURBS trim.",
        )?;
        Ok(Solid {
            bounds,
            area: total,
            volume,
            shape: Shape::Oculus(Box::new(shape)),
        })
    }
}

// Refine in homogeneous coordinates. A knot insertion is a change of
// basis, so the original UV parameters remain valid on both supports.
impl Surface {
    fn axis_ref(&self, y: bool) -> &Axis {
        if y { &self.v } else { &self.u }
    }
    fn rebase(&mut self, y: bool, degree: usize, knot: Option<f64>) -> Result<()> {
        let axis = self.axis_ref(y);
        let n = axis.count;
        let d = axis.degree;
        let rows = self.axis_ref(!y).count;
        require(
            (n + 1) * rows <= 4096,
            "Common NURBS basis exceeds control budget.",
        )?;
        let mut knots = axis.knots.clone();
        let span = if let Some(t) = knot {
            let k = axis.span(t)?;
            knots.insert(k + 1, t);
            k
        } else {
            require(
                n == d + 1 && degree == d + 1,
                "Degree elevation requires one Bezier span.",
            )?;
            knots.insert(0, knots[0]);
            knots.push(*knots.last().unwrap());
            0
        };
        let new_axis = Axis::new(degree, knots)?;
        let mut out = vec![H::default(); (n + 1) * rows];
        for j in 0..rows {
            let at = |i| self.control[if y { i * rows + j } else { j * n + i }];
            for i in 0..=n {
                let h = if i == 0 {
                    at(0)
                } else if i == n {
                    at(n - 1)
                } else if let Some(t) = knot {
                    if i <= span - d {
                        at(i)
                    } else if i > span {
                        at(i - 1)
                    } else {
                        let alpha = (t - axis.knots[i]) / (axis.knots[i + d] - axis.knots[i]);
                        require((0.0..=1.).contains(&alpha), "Unresolved knot insertion.")?;
                        at(i - 1).blend(at(i), alpha)
                    }
                } else {
                    at(i).blend(at(i - 1), i as f64 / n as f64)
                };
                out[if y { i * rows + j } else { j * (n + 1) + i }] = h;
            }
        }
        self.control = out;
        if y {
            self.v = new_axis
        } else {
            self.u = new_axis
        }
        Ok(())
    }
}

fn common_basis(l: &Lamina, r: &Lamina) -> Result<(Vec<Arc<Surface>>, Vec<Arc<Surface>>)> {
    let mut a = l.surfaces.clone();
    let mut b = r.surfaces.clone();
    if a[0] == b[0] {
        return Ok((a, b));
    }
    let mut work = 1_000_000usize;
    for y in [false, true] {
        let left = a[0].axis_ref(y);
        let right = b[0].axis_ref(y);
        require(
            left.domain() == right.domain(),
            "Different NURBS parameter domains.",
        )?;
        let degree = left.degree.max(right.degree);
        let interior = |axis: &Axis| axis.knots[axis.degree + 1..axis.count].to_vec();
        let mut knots = interior(left);
        knots.extend(interior(right));
        knots.sort_by(f64::total_cmp);
        knots.dedup();
        for sheet in a.iter_mut().chain(&mut b) {
            let mut elevate = sheet.axis_ref(y).degree;
            while elevate < degree {
                elevate += 1;
                Arc::make_mut(sheet).rebase(y, elevate, None)?;
            }
        }
        for t in knots {
            let count = |s: &Surface| s.axis_ref(y).knots.iter().filter(|&&k| k == t).count();
            let target = count(&a[0]).max(count(&b[0]));
            for sheet in a.iter_mut().chain(&mut b) {
                for _ in count(sheet)..target {
                    work = work
                        .checked_sub(sheet.control.len())
                        .ok_or(Error::new("NURBS refinement work limit reached."))?;
                    Arc::make_mut(sheet).rebase(y, degree, Some(t))?;
                }
            }
        }
    }
    let first = &a[0];
    let scale = first
        .control
        .iter()
        .map(|h| h.xyz.max_abs() / h.w)
        .fold(1., f64::max);
    let tol = 32. * f64::EPSILON * scale;
    let weight_scale = first.control[0].w / b[0].control[0].w;
    for (j, sheet) in b.iter_mut().enumerate() {
        require(
            sheet.u == first.u && sheet.v == first.v,
            "Inconsistent refined grid.",
        )?;
        for (p, h) in first.control.iter().zip(&mut Arc::make_mut(sheet).control) {
            let (u, v) = (p.project()?, h.project()?);
            require(
                (h.w * weight_scale - p.w).abs() <= 32. * f64::EPSILON * p.w
                    && (u.xy() - v.xy()).len() <= tol
                    && (j != 0 || (u.z - v.z).abs() <= tol),
                "NURBS operands need compatible XY projections and datum.",
            )?;
            *h = if j == 0 {
                *p
            } else {
                H::from(u.xy().at(v.z), p.w)?
            };
        }
    }
    Ok((a, b))
}
