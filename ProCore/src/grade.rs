//! Contour. A regular site survey carries existing and proposed elevations.
//! Both surfaces share the SW–NE diagonal of every grid cell. The heights
//! vary affinely within a triangle, so the cut/fill integral has a closed form.
use crate::{
    Error, Result,
    boundary::Builder,
    datum::*,
    forge::{Solid, planar},
    require,
};
use std::{
    collections::BTreeSet,
    sync::atomic::{AtomicBool, Ordering},
};

pub const MAX_GRID: usize = 41;
const MAX_SEGMENTS: usize = 80_000;
#[derive(Clone, Debug, PartialEq)]
pub struct Grid {
    pub columns: usize,
    pub rows: usize,
    pub elevations: Vec<V2>,
    pub size: V3, // overall X, overall Y, common base depth below the lower surface
    pub proposed: bool,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct Isoline {
    pub a: V2,
    pub b: V2,
    pub elevation: f64,
}
#[repr(C)]
#[derive(Debug, Clone, Copy, Default)]
pub struct Measurements {
    pub footprint: f64,
    pub area: f64,
    pub cut: f64,
    pub fill: f64,
    pub low: f64,
    pub high: f64,
    pub maximum_grade: f64,
}
#[derive(Debug)]
pub struct Study {
    pub stats: Measurements,
    pub contours: Vec<Isoline>,
}

/// Integrate max(h,0) on a reference triangle, returning the mean over
/// the original footprint. Split the clipped trapezoid into two triangles
/// instead of subtracting nearly equal volumes.
fn positive(values: [f64; 3]) -> f64 {
    if values.iter().all(|&x| x <= 0.) {
        return 0.;
    }
    if values.iter().all(|&x| x >= 0.) {
        return (values[0] + values[1] + values[2]) / 3.;
    }
    let tri = [
        V3::new(0., 0., values[0]),
        V3::new(1., 0., values[1]),
        V3::new(0., 1., values[2]),
    ];
    let mut polygon = [V3::ZERO; 4];
    let mut n = 0;
    let mut p = tri[2];
    for q in tri {
        if (p.z > 0.) != (q.z > 0.) {
            let t = p.z / (p.z - q.z);
            polygon[n] = (p.xy() + (q.xy() - p.xy()) * t).at(0.);
            n += 1;
        }
        if q.z > 0. {
            polygon[n] = q;
            n += 1;
        }
        p = q;
    }
    let a = polygon[0];
    let mut volume = 0.;
    for edge in polygon[1..n].windows(2) {
        let (b, c) = (edge[0], edge[1]);
        volume += orient(a.xy(), b.xy(), c.xy()) * (a.z + b.z + c.z) / 3.;
    }
    volume
}
impl Grid {
    pub fn check(&self, pose: Placement) -> Result<()> {
        pose.check()?;
        require(
            (2..=MAX_GRID).contains(&self.columns)
                && (2..=MAX_GRID).contains(&self.rows)
                && self.elevations.len() == self.columns * self.rows,
            "Use a complete rectangular grid of 2–41 rows and columns.",
        )?;
        require(
            self.size.valid() && self.elevations.iter().all(|v| v.valid()),
            "Invalid site dimensions or elevations.",
        )?;
        let h = self
            .elevations
            .iter()
            .map(|p| p.max_abs())
            .fold(0., f64::max);
        let tol = tolerance(pose.origin.max_abs() + pose.scale * (2. * self.size.max_abs() + h))
            / pose.scale;
        require(
            self.size.x > tol * (self.columns - 1) as f64
                && self.size.y > tol * (self.rows - 1) as f64
                && self.size.z > tol,
            "The site spacing and base depth must exceed model resolution.",
        )?;
        for (i, pair) in self.elevations.iter().enumerate() {
            let xy = self.location(i);
            let a = pose.apply(xy.at(pair.x));
            let b = pose.apply(xy.at(pair.y));
            require(a.valid() && b.valid(), "Site extends beyond model bounds.")?;
            require(
                pair.x == pair.y || ((pair.x - pair.y).abs() > tol && a.z != b.z),
                "The change in grade is below resolution at this location.",
            )?;
            for back in [
                if i % self.columns != 0 { 1 } else { 0 },
                if i >= self.columns { self.columns } else { 0 },
            ] {
                if back == 0 {
                    continue;
                }
                let other = self.elevations[i - back];
                for diff in [pair.x - other.x, pair.y - other.y] {
                    require(
                        diff == 0. || diff.abs() > tol,
                        "An elevation difference is below model resolution.",
                    )?;
                }
            }
        }
        Ok(())
    }
    fn location(&self, i: usize) -> V2 {
        let x = (i % self.columns) as f64 / (self.columns - 1) as f64 - 0.5;
        let y = (i / self.columns) as f64 / (self.rows - 1) as f64 - 0.5;
        V2::new(x * self.size.x, y * self.size.y)
    }
    fn height(&self, i: usize) -> f64 {
        let e = self.elevations[i];
        if self.proposed { e.y } else { e.x }
    }
    fn triangles(&self) -> impl Iterator<Item = [usize; 3]> + '_ {
        let cols = self.columns;
        (0..self.rows - 1).flat_map(move |y| {
            (0..cols - 1).flat_map(move |x| {
                let a = y * cols + x;
                [[a, a + 1, a + cols + 1], [a, a + cols + 1, a + cols]]
            })
        })
    }
    pub fn solid(&self, pose: Placement, cancel: &AtomicBool) -> Result<Solid> {
        self.check(pose)?;
        let n = self.elevations.len();
        let bottom = self
            .elevations
            .iter()
            .map(|p| p.x.min(p.y))
            .fold(f64::INFINITY, f64::min)
            - self.size.z;
        let mut builder = Builder::with_capacity(2 * n, 4 * n);
        for back in [false, true] {
            for i in 0..n {
                let z = if back { bottom } else { self.height(i) };
                builder.vertices.push(pose.apply(self.location(i).at(z)));
            }
        }
        let mut integrated = Sum::default();
        for [i, j, k] in self.triangles() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            builder.face([i as u32, j as u32, k as u32]);
            builder.face([(k + n) as u32, (j + n) as u32, (i + n) as u32]);
            let a = self.location(i);
            let area = orient(a, self.location(j), self.location(k)) * 0.5;
            let mean =
                ((self.height(i) - bottom) + (self.height(j) - bottom) + (self.height(k) - bottom))
                    / 3.;
            integrated.add(area * mean);
        }
        let mut side =
            |i: usize, j: usize| builder.face([(i + n) as u32, (j + n) as u32, j as u32, i as u32]);
        let cols = self.columns;
        for i in 0..cols - 1 {
            side(i, i + 1);
            side(n - 1 - i, n - 2 - i);
        }
        for row in 0..self.rows - 1 {
            let i = row * cols;
            side(i + cols, i);
            side(i + cols - 1, i + cols * 2 - 1);
        }
        let boundary = builder.finish()?;
        boundary.check_volume(integrated.get() * pose.scale.powi(3))?;
        Ok(planar(boundary, None))
    }
    pub fn study(&self, pose: Placement, interval: f64, cancel: &AtomicBool) -> Result<Study> {
        self.check(pose)?;
        require(
            valid(interval) && interval >= 0.01,
            "Use a contour interval of at least 0.01 mm.",
        )?;
        let points: Vec<_> = (0..self.elevations.len())
            .map(|i| pose.apply(self.location(i).at(self.height(i))))
            .collect();
        let bounds = Bounds::of(&points)?;
        let mut stats = Measurements {
            footprint: self.size.x * self.size.y * pose.scale.powi(2),
            low: bounds.lo.z,
            high: bounds.hi.z,
            ..Default::default()
        };
        let mut lines = Vec::new();
        let mut unique = BTreeSet::new();
        let mut count = 0;
        let mut area = Sum::default();
        let mut cut = Sum::default();
        let mut fill = Sum::default();
        let mut net = Sum::default();
        for ids in self.triangles() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let [a, b, c] = ids.map(|i| points[i]);
            let cross = (b - a).cross(c - a);
            require(
                cross.z > 0. && cross.len().is_finite(),
                "Unresolved site cell.",
            )?;
            area.add(cross.len() * 0.5);
            stats.maximum_grade = stats.maximum_grade.max(cross.xy().len() / cross.z);
            let d = ids.map(|i| (self.elevations[i].y - self.elevations[i].x) * pose.scale);
            // A rigid yaw preserves the drawing area. Use local grid pitch
            // to avoid loss of significance for a distant site.
            let base = stats.footprint / (2 * (self.columns - 1) * (self.rows - 1)) as f64;
            cut.add(positive(d.map(|v| -v)) * base);
            fill.add(positive(d) * base);
            net.add((d[0] + d[1] + d[2]) / 3. * base);
            let lo = a.z.min(b.z).min(c.z);
            let hi = a.z.max(b.z).max(c.z);
            if hi == lo {
                continue;
            }
            let first = (lo / interval).ceil() as i64;
            let last = (hi / interval).floor() as i64;
            require(
                last - first <= MAX_SEGMENTS as i64,
                "Contour interval is too fine for this site.",
            )?;
            for mark in first..=last {
                count += 1;
                if count % 512 == 0 {
                    require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                }
                require(
                    count <= MAX_SEGMENTS * 2 && lines.len() < MAX_SEGMENTS,
                    "Too many contours. Use a larger interval.",
                )?;
                let z = mark as f64 * interval;
                if !(lo..hi).contains(&z) {
                    continue;
                }
                let mut hit = None;
                for (p, q) in [(a, b), (b, c), (c, a)] {
                    let (p, q) = if p.z < q.z { (p, q) } else { (q, p) };
                    if p.z <= z && q.z > z {
                        let pt = p.xy() + (q.xy() - p.xy()) * ((z - p.z) / (q.z - p.z));
                        if let Some(previous) = hit {
                            let other: V2 = previous;
                            if (other - pt).len() <= bounds.tol() {
                                break;
                            }
                            let bits = |v: V2| [v.x.to_bits(), v.y.to_bits()];
                            let (u, v) = if bits(pt) < bits(other) {
                                (pt, other)
                            } else {
                                (other, pt)
                            };
                            if unique.insert((mark, bits(u), bits(v))) {
                                lines.push(Isoline {
                                    a: u,
                                    b: v,
                                    elevation: z,
                                })
                            }
                            break;
                        }
                        hit = Some(pt)
                    }
                }
            }
        }
        stats.area = area.get();
        stats.cut = cut.get();
        stats.fill = fill.get();
        let mismatch = stats.fill - stats.cut - net.get();
        require(
            mismatch.abs() <= 1e-11 * (stats.cut + stats.fill).max(1.),
            "Cut and fill do not balance the signed change in grade.",
        )?;
        Ok(Study {
            stats,
            contours: lines,
        })
    }
}
impl crate::relay::Scene {
    pub fn grade(&self, i: usize, interval: f64, cancel: &AtomicBool) -> Result<Study> {
        let node = self
            .nodes
            .get(i)
            .ok_or(Error::new("No such site component."))?;
        let crate::relay::Recipe::Terrain(grid) = &node.recipe else {
            return Err(Error::new("Select a terrain grid."));
        };
        grid.study(node.pose, interval, cancel)
    }
}
