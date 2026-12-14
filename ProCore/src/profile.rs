//! Loop's planar profile preflight. No implicit snapping or vertex deletion.
use crate::{Error, Result, datum::*, require};
pub const MAX_PROFILE: usize = 2048;
pub const MAX_TRACE: usize = 256;

/// Tally. The path, region and station tools operate in the drawing
/// plane. A run counts its full travelled distance, including retraces.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Trace {
    pub length: f64,
    pub area: f64,
    pub label: V2,
}
pub fn trace(points: &[V2], kind: u32) -> Result<Trace> {
    let minimum = match kind {
        0 => 2,
        1 => 3,
        2 => 1,
        _ => return Err(Error::new("Unknown measurement type.")),
    };
    require(
        (minimum..=MAX_TRACE).contains(&points.len()),
        "Check the number of measurement points.",
    )?;
    require(
        points.iter().all(|p| p.valid()),
        "Measurement coordinate outside numeric domain.",
    )?;
    let resolution = tolerance(points.iter().map(|p| p.max_abs()).fold(0., f64::max));
    if kind == 2 {
        for (i, p) in points.iter().enumerate() {
            require(
                points[..i]
                    .iter()
                    .all(|q| (*p - *q).len2() > resolution * resolution),
                "Two items share the same location.",
            )?;
        }
        return Ok(Trace {
            length: 0.,
            area: 0.,
            label: points[0],
        });
    }
    let mut measured = Sum::default();
    for p in points.windows(2) {
        let length = (p[1] - p[0]).len();
        require(
            length > resolution,
            "Measurement segment is below model resolution.",
        )?;
        measured.add(length);
    }
    if kind == 0 {
        let mut to_half = measured.get() * 0.5;
        for p in points.windows(2) {
            let d = p[1] - p[0];
            let length = d.len();
            if to_half <= length {
                return Ok(Trace {
                    length: measured.get(),
                    area: 0.,
                    label: p[0] + d * (to_half / length),
                });
            }
            to_half -= length;
        }
        return Err(Error::new("Could not locate the middle of the run."));
    }
    let shape = Profile::new(points.to_vec())?;
    measured.add((points[points.len() - 1] - points[0]).len());
    // The centroid of a concave region can lie outside. Use the incenter
    // of an interior triangle, favoring clearance from its three edges.
    let mut radius = 0.0;
    let mut label = V2::ZERO;
    for triangle in shape.triangulate()? {
        let [a, b, c] = triangle.map(|i| shape.points[i as usize]);
        let ab = (b - a).len();
        let ac = (c - a).len();
        let perimeter = ab + ac + (c - b).len();
        let clear = orient(a, b, c) / perimeter;
        if clear > radius {
            radius = clear;
            label = a + ((b - a) * ac + (c - a) * ab) / perimeter;
        }
    }
    require(
        radius > 0. && label.valid(),
        "Could not locate an interior point.",
    )?;
    Ok(Trace {
        length: measured.get(),
        area: shape.area(),
        label,
    })
}

#[derive(Clone, Debug, PartialEq)]
pub struct Profile {
    points: Vec<V2>,
    area: f64,
    tol: f64,
}
impl Profile {
    pub fn new(points: Vec<V2>) -> Result<Self> {
        Self::checked(points, ABS_TOL)
    }
    pub(crate) fn checked(mut points: Vec<V2>, minimum: f64) -> Result<Self> {
        let n = points.len();
        require(
            (3..=MAX_PROFILE).contains(&n),
            "Use 3–2048 distinct profile vertices.",
        )?;
        require(
            points.iter().all(|p| p.valid()),
            "Profile coordinate outside numeric domain.",
        )?;
        let tol = tolerance(points.iter().map(|p| p.max_abs()).fold(0., f64::max)).max(minimum);
        let mut area = Sum::default();
        let mut perimeter = 0.;
        for i in 0..n {
            let a = points[i];
            let b = points[(i + 1) % n];
            let c = points[(i + 2) % n];
            let length = (b - a).len();
            require(
                length > tol,
                "Repeated point or edge below model resolution.",
            )?;
            require(
                orient(a, b, c).abs() > tol * length.max((c - b).len()),
                "Collinear, folded or unresolved profile corner.",
            )?;
            perimeter += length;
            area.add(orient(points[0], a, b));
            for j in i + 2..n {
                if i == 0 && j == n - 1 {
                    continue;
                }
                require(
                    !segments_touch(a, b, points[j], points[(j + 1) % n], tol),
                    "Profile intersects itself or has unresolved clearance.",
                )?;
            }
        }
        let signed = area.get() * 0.5;
        require(
            signed.abs() > tol * perimeter * 0.5,
            "Profile area below model resolution.",
        )?;
        if signed < 0. {
            points[1..].reverse();
        }
        Ok(Self {
            points,
            area: signed.abs(),
            tol,
        })
    }
    pub fn area(&self) -> f64 {
        self.area
    }
    pub fn points(&self) -> &[V2] {
        &self.points
    }
    pub fn into_points(self) -> Vec<V2> {
        self.points
    }
    pub fn triangulate(&self) -> Result<Vec<[u32; 3]>> {
        triangulate(&self.points, self.tol)
    }
}

/// CCW simple planar face. Never fall back to a fan for concave geometry.
pub(crate) fn triangulate(p: &[V2], tol: f64) -> Result<Vec<[u32; 3]>> {
    let n = p.len();
    require((3..=8192).contains(&n), "Invalid planar face size.")?;
    if n == 4
        && (0..4).all(|i| {
            orient(p[i], p[(i + 1) % 4], p[(i + 2) % 4]) > tol * (p[(i + 2) % 4] - p[i]).len()
        })
    {
        return Ok(vec![[0, 1, 2], [0, 2, 3]]);
    }
    let mut ring: Vec<_> = (0..n).collect();
    let mut out = Vec::with_capacity(n - 2);
    let mut start = 0;
    while ring.len() > 2 {
        let m = ring.len();
        let mut found = None;
        for k in 0..m {
            let i = (start + k) % m;
            let (a, b, c) = (ring[(i + m - 1) % m], ring[i], ring[(i + 1) % m]);
            if orient(p[a], p[b], p[c]) <= tol * (p[c] - p[a]).len() {
                continue;
            }
            let occupied = ring.iter().any(|&v| {
                p[v] != p[a]
                    && p[v] != p[b]
                    && p[v] != p[c]
                    && orient(p[a], p[b], p[v]) >= 0.
                    && orient(p[b], p[c], p[v]) >= 0.
                    && orient(p[c], p[a], p[v]) >= -tol * (p[c] - p[a]).len()
            });
            if occupied {
                continue;
            }
            found = Some(i);
            out.push([a as u32, b as u32, c as u32]);
            break;
        }
        start = found.ok_or(Error::new(
            "Cannot certify a nondegenerate face triangulation.",
        ))?;
        ring.remove(start);
    }
    Ok(out)
}
