//! Datum. Millimeters, binary64, right-handed world coordinates.
use crate::{Error, Result, require};
use std::ops::{Add, AddAssign, Div, Mul, Neg, Sub};

pub const MAX_COORD: f64 = 1e9;
pub const ABS_TOL: f64 = 1e-7;
pub const ANGLE_TOL: f64 = 1e-12;

pub fn valid(x: f64) -> bool {
    x.abs() <= MAX_COORD
}
pub fn tolerance(scale: f64) -> f64 {
    ABS_TOL.max(64.0 * f64::EPSILON * scale.abs())
}

#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct V2 {
    pub x: f64,
    pub y: f64,
}
#[repr(C)]
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct V3 {
    pub x: f64,
    pub y: f64,
    pub z: f64,
}

macro_rules! vector {
    ($t:ident, $($c:ident),+) => {
        impl $t {
            pub const ZERO: Self = Self { $($c:0.0),+ };
            pub const fn new($($c:f64),+) -> Self { Self { $($c),+ } }
            pub fn valid(self) -> bool { true $(&& valid(self.$c))+ }
            pub fn dot(self, rhs:Self) -> f64 { 0.0 $(+self.$c*rhs.$c)+ }
            pub fn len2(self) -> f64 { self.dot(self) }
            pub fn len(self) -> f64 { self.len2().sqrt() }
            pub fn max_abs(self) -> f64 { 0.0_f64 $(.max(self.$c.abs()))+ }
            pub fn unit(self) -> Result<Self> {
                if self.len2()<f64::MIN_POSITIVE {
                    let scale=self.max_abs();
                    require(scale>0.,"Undefined direction.")?;
                    let scaled=self/scale;
                    require(scaled.len().is_finite(),"Invalid direction.")?;
                    return Ok(scaled/scaled.len())
                }
                let n=self.len();
                require(n.is_finite() && n>0.0,"Undefined direction.")?;
                Ok(self/n)
            }
            pub fn min(self, b:Self) -> Self { Self { $($c:self.$c.min(b.$c)),+ } }
            pub fn max(self, b:Self) -> Self { Self { $($c:self.$c.max(b.$c)),+ } }
        }
        impl Add for $t { type Output=Self; fn add(self,b:Self) -> Self { Self { $($c:self.$c+b.$c),+ } } }
        impl AddAssign for $t { fn add_assign(&mut self,b:Self) { $(self.$c+=b.$c;)+ } }
        impl Sub for $t { type Output=Self; fn sub(self,b:Self) -> Self { Self { $($c:self.$c-b.$c),+ } } }
        impl Neg for $t { type Output=Self; fn neg(self) -> Self { Self { $($c:-self.$c),+ } } }
        impl Mul<f64> for $t { type Output=Self; fn mul(self,k:f64) -> Self { Self { $($c:self.$c*k),+ } } }
        impl Div<f64> for $t { type Output=Self; fn div(self,k:f64) -> Self { Self { $($c:self.$c/k),+ } } }
    }
}
vector!(V2, x, y);
vector!(V3, x, y, z);
impl V2 {
    pub fn cross(self, b: Self) -> f64 {
        self.x * b.y - self.y * b.x
    }
    pub fn perp(self) -> Self {
        Self::new(-self.y, self.x)
    }
    pub fn at(self, z: f64) -> V3 {
        V3::new(self.x, self.y, z)
    }
    pub fn rotated(self, (s, c): (f64, f64)) -> Self {
        Self::new(c * self.x - s * self.y, s * self.x + c * self.y)
    }
}
impl V3 {
    pub const X: Self = Self::new(1., 0., 0.);
    pub const Y: Self = Self::new(0., 1., 0.);
    pub const Z: Self = Self::new(0., 0., 1.);
    pub fn xy(self) -> V2 {
        V2::new(self.x, self.y)
    }
    pub fn axis(self, i: usize) -> f64 {
        [self.x, self.y, self.z][i]
    }
    pub fn cross(self, b: Self) -> Self {
        Self::new(
            self.y * b.z - self.z * b.y,
            self.z * b.x - self.x * b.z,
            self.x * b.y - self.y * b.x,
        )
    }
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Bounds {
    pub lo: V3,
    pub hi: V3,
}
impl Bounds {
    pub fn point(p: V3) -> Self {
        Self { lo: p, hi: p }
    }
    pub fn of(vertices: &[V3]) -> Result<Self> {
        let mut b = Self::point(*vertices.first().ok_or(Error::new("Empty point set."))?);
        for &p in vertices {
            require(p.valid(), "Coordinate outside the supported range.")?;
            b.include(p);
        }
        Ok(b)
    }
    pub fn include(&mut self, p: V3) {
        self.lo = self.lo.min(p);
        self.hi = self.hi.max(p);
    }
    pub fn union(self, other: Self) -> Self {
        Self {
            lo: self.lo.min(other.lo),
            hi: self.hi.max(other.hi),
        }
    }
    pub fn span(self) -> V3 {
        self.hi - self.lo
    }
    pub fn center(self) -> V3 {
        (self.hi + self.lo) * 0.5
    }
    pub fn tol(self) -> f64 {
        tolerance(self.lo.max_abs().max(self.hi.max_abs()))
    }
    pub fn volume(self) -> f64 {
        let s = self.span();
        s.x * s.y * s.z
    }
}

/// Positive uniform scale and a rotation about Z followed by translation.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Placement {
    pub origin: V3,
    pub angle: f64,
    pub scale: f64,
}
impl Default for Placement {
    fn default() -> Self {
        Self {
            origin: V3::ZERO,
            angle: 0.,
            scale: 1.,
        }
    }
}
impl Placement {
    pub fn check(self) -> Result<()> {
        require(
            self.origin.valid() && self.angle.abs() <= 1e6 && (1e-6..=1e6).contains(&self.scale),
            "Invalid transform or non-positive scale.",
        )
    }
    pub fn rotation(self) -> (f64, f64) {
        let quarter = std::f64::consts::FRAC_PI_2;
        let q = (self.angle / quarter).round();
        if self.angle == q * quarter {
            [(0., 1.), (1., 0.), (0., -1.), (-1., 0.)][(q as i32).rem_euclid(4) as usize]
        } else {
            self.angle.sin_cos()
        }
    }
    pub fn normal(self, v: V3) -> V3 {
        v.xy().rotated(self.rotation()).at(v.z)
    }
    pub fn apply(self, p: V3) -> V3 {
        self.normal(p) * self.scale + self.origin
    }
    pub fn inverse(self, p: V3) -> V3 {
        let v = (p - self.origin) / self.scale;
        let (s, c) = self.rotation();
        v.xy().rotated((-s, c)).at(v.z)
    }
}

/// Neumaier summation keeps low-order terms across cancellation.
#[derive(Default, Clone, Copy)]
pub struct Sum {
    total: f64,
    correction: f64,
}
impl Sum {
    pub fn add(&mut self, x: f64) {
        let t = self.total + x;
        self.correction += if self.total.abs() >= x.abs() {
            (self.total - t) + x
        } else {
            (x - t) + self.total
        };
        self.total = t;
    }
    pub fn get(self) -> f64 {
        self.total + self.correction
    }
}

// Exact expansion of a+b in increasing order of magnitude.
fn two_sum(a: f64, b: f64) -> (f64, f64) {
    let sum = a + b;
    let bv = sum - a;
    ((a - (sum - bv)) + (b - bv), sum)
}

/// Adaptive signed double area. Fast filter followed by exact differences,
/// FMA product residuals and error-free summation for ambiguous signs.
/// Precondition: bounded, finite coordinates, no underflow in products.
pub fn orient(a: V2, b: V2, c: V2) -> f64 {
    let ac = a - c;
    let bc = b - c;
    let p = ac.x * bc.y;
    let q = ac.y * bc.x;
    let det = p - q;
    if det.abs() > 4. * f64::EPSILON * (p.abs() + q.abs()) {
        return det;
    }
    let mut e = [0.; 16];
    let mut n = 0;
    for (x, y, sign) in [
        (two_sum(a.x, -c.x), two_sum(b.y, -c.y), 1.),
        (two_sum(a.y, -c.y), two_sum(b.x, -c.x), -1.),
    ] {
        for v in [x.0, x.1] {
            for w in [y.0, y.1] {
                let product = v * w;
                for mut term in [sign * v.mul_add(w, -product), sign * product] {
                    if term == 0. {
                        continue;
                    }
                    let mut m = 0;
                    for i in 0..n {
                        let (lo, hi) = two_sum(e[i], term);
                        if lo != 0. {
                            e[m] = lo;
                            m += 1;
                        }
                        term = hi;
                    }
                    if term != 0. {
                        e[m] = term;
                        m += 1;
                    }
                    n = m;
                }
            }
        }
    }
    e[..n].iter().sum()
}

pub fn point_segment_distance(p: V2, a: V2, b: V2) -> f64 {
    let v = b - a;
    if v.len2() == 0. {
        return (p - a).len();
    }
    (p - a - v * ((p - a).dot(v) / v.len2()).clamp(0., 1.)).len()
}
/// Includes proper intersections, endpoint contact, and unresolved separation.
pub fn segments_touch(a: V2, b: V2, c: V2, d: V2, tol: f64) -> bool {
    let gap = a.min(b).max(c.min(d)) - a.max(b).min(c.max(d));
    if gap.x > tol || gap.y > tol {
        return false;
    }
    let opposite = |x: f64, y: f64| (x < 0. && y > 0.) || (x > 0. && y < 0.);
    if opposite(orient(a, b, c), orient(a, b, d)) && opposite(orient(c, d, a), orient(c, d, b)) {
        return true;
    }
    [(a, c, d), (b, c, d), (c, a, b), (d, a, b)]
        .iter()
        .any(|&(p, s, t)| point_segment_distance(p, s, t) <= tol)
}

#[derive(Debug, PartialEq)]
pub enum Contact<T> {
    None,
    Coincident,
    Tangent(T),
    One(T),
    Two(T, T),
}

/// Infinite line against a circle. A tangency within the model tolerance
/// is classified explicitly and is never used to infer a solid intersection.
pub fn line_circle(p: V2, dir: V2, center: V2, r: f64) -> Result<Contact<V2>> {
    require(
        p.valid() && dir.valid() && center.valid() && valid(r),
        "Invalid circle or line.",
    )?;
    let d = dir.unit()?;
    let delta = center - p;
    let dist = delta.cross(d).abs();
    let tol = tolerance(center.max_abs().max(p.max_abs()).max(r));
    require(r > tol, "Circle radius below resolution.")?;
    let mid = p + d * delta.dot(d);
    if dist > r + tol {
        return Ok(Contact::None);
    }
    if (dist - r).abs() <= tol {
        require(mid.valid(), "Tangency outside numeric domain.")?;
        return Ok(Contact::Tangent(mid));
    }
    let off = d * ((r - dist) * (r + dist)).sqrt();
    require(
        [mid - off, mid + off]
            .iter()
            .all(|&pt| pt.valid() && ((pt - center).len() - r).abs() <= tol),
        "Unstable or out-of-range circle intersection.",
    )?;
    Ok(Contact::Two(mid - off, mid + off))
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Plane {
    point: V3,
    normal: V3,
}
impl Plane {
    pub fn new(point: V3, normal: V3) -> Result<Self> {
        require(point.valid() && normal.valid(), "Invalid plane.")?;
        Ok(Self {
            point,
            normal: normal.unit()?,
        })
    }
    pub fn signed_distance(self, p: V3) -> f64 {
        (p - self.point).dot(self.normal)
    }
    pub fn intersect_line(self, point: V3, dir: V3) -> Result<Contact<V3>> {
        require(point.valid() && dir.valid(), "Invalid line.")?;
        let d = dir.unit()?;
        let s = self.normal.dot(d);
        let t = self.normal.dot(self.point - point);
        if s.abs() <= ANGLE_TOL {
            require(s == 0., "Line and plane are nearly parallel.")?;
            return Ok(
                if t.abs() <= tolerance(point.max_abs().max(self.point.max_abs())) {
                    Contact::Coincident
                } else {
                    Contact::None
                },
            );
        }
        let hit = point + d * (t / s);
        require(hit.valid(), "Line intersection outside numeric domain.")?;
        Ok(Contact::One(hit))
    }
    pub fn intersect(self, b: Self) -> Result<Contact<(V3, V3)>> {
        let d = self.normal.cross(b.normal);
        let delta = (b.point - self.point).dot(b.normal);
        if d.len() <= ANGLE_TOL {
            require(d.len() == 0., "Planes are nearly parallel.")?;
            return Ok(
                if delta.abs() <= tolerance(self.point.max_abs().max(b.point.max_abs())) {
                    Contact::Coincident
                } else {
                    Contact::None
                },
            );
        }
        let p = self.point + d.cross(self.normal) * (delta / d.len2());
        let tol = tolerance(p.max_abs().max(self.point.max_abs()).max(b.point.max_abs()));
        require(
            p.valid()
                && (p - self.point).dot(self.normal).abs() <= tol
                && (p - b.point).dot(b.normal).abs() <= tol,
            "Unstable plane intersection.",
        )?;
        Ok(Contact::One((p, d.unit()?)))
    }
}

impl Placement {
    /// Append one section into an existing vertex arena. Keep the arithmetic
    /// order identical to the scalar transform, including the intermediate
    /// section translation. The caller validates the completed coordinates.
    pub fn append_section(self, points: &[V2], scale: f64, offset: V3, out: &mut Vec<V3>) {
        let (s, c) = self.rotation();
        let z = offset.z * self.scale + self.origin.z;
        out.extend(points.iter().map(|&p| {
            let v = (p * scale + offset.xy()).rotated((s, c)) * self.scale + self.origin.xy();
            v.at(z)
        }));
    }
}
