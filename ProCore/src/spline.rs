//! Spline. Clamped rational B-splines with strictly positive weights.
//! A tensor-product surface stores u-fast control rows.
use crate::{Error, Result, datum::*, require};
#[path = "isoline.rs"]
pub(crate) mod isoline;
#[path = "lamina.rs"]
pub mod lamina;
#[path = "mantle.rs"]
pub mod mantle;
const MAX_DEGREE: usize = 16;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct H {
    xyz: V3,
    w: f64,
}
impl H {
    fn from(p: V3, w: f64) -> Result<Self> {
        require(
            p.valid() && (1e-9..=1e9).contains(&w),
            "Invalid spline control point or weight.",
        )?;
        Ok(Self { xyz: p * w, w })
    }
    fn blend(self, other: Self, t: f64) -> Self {
        Self {
            xyz: self.xyz * (1. - t) + other.xyz * t,
            w: self.w * (1. - t) + other.w * t,
        }
    }
    fn project(self) -> Result<V3> {
        let p = self.xyz / self.w;
        require(self.w > 0. && p.valid(), "Unstable rational projection.")?;
        Ok(p)
    }
}
#[derive(Clone, Debug, PartialEq)]
pub struct Axis {
    degree: usize,
    knots: Vec<f64>,
    count: usize,
}
impl Axis {
    pub fn new(degree: usize, knots: Vec<f64>) -> Result<Self> {
        require(
            (1..=MAX_DEGREE).contains(&degree)
                && knots.len() >= 2 * (degree + 1)
                && knots.len() <= 65536,
            "Invalid spline degree or knot count.",
        )?;
        let count = knots.len() - degree - 1;
        require(
            knots.iter().all(|&k| valid(k)) && knots.windows(2).all(|w| w[0] <= w[1]),
            "Knots must be finite and nondecreasing.",
        )?;
        require(
            knots[0] == knots[degree]
                && knots[count] == knots[count + degree]
                && knots[0] < knots[count],
            "Clamped knot intervals required.",
        )?;
        require(
            (1..count).all(|i| knots[i] < knots[i + degree]),
            "Excessive interior knot multiplicity.",
        )?;
        Ok(Self {
            degree,
            knots,
            count,
        })
    }
    pub fn bezier(count: usize) -> Result<Self> {
        require(
            (2..=MAX_DEGREE + 1).contains(&count),
            "Bézier curve requires 2–17 control points.",
        )?;
        let mut k = vec![0.; count];
        k.resize(2 * count, 1.);
        Self::new(count - 1, k)
    }
    pub fn domain(&self) -> (f64, f64) {
        (self.knots[self.degree], self.knots[self.count])
    }
    fn span(&self, t: f64) -> Result<usize> {
        let (a, b) = self.domain();
        require((a..=b).contains(&t), "Parameter outside knot domain.")?;
        Ok(if t == b {
            self.count - 1
        } else {
            self.knots.partition_point(|&k| k <= t) - 1
        })
    }
    fn evaluate(&self, t: f64, k: usize, ctrl: impl FnMut(usize) -> H) -> H {
        self.blossom(k, ctrl, |_| t).0
    }
    // The final two controls span the tangent line. Vary the argument
    // per recursion level to extract the Bernstein net of one knot span.
    fn blossom(
        &self,
        k: usize,
        mut ctrl: impl FnMut(usize) -> H,
        argument: impl Fn(usize) -> f64,
    ) -> (H, H, H) {
        let n = self.degree;
        let mut d = [H::default(); MAX_DEGREE + 1];
        for (j, item) in d[..=n].iter_mut().enumerate() {
            *item = ctrl(k - n + j);
        }
        for r in 1..n {
            let t = argument(r);
            for j in (r..=n).rev() {
                let i = k - n + j;
                let alpha = (t - self.knots[i]) / (self.knots[i + n - r + 1] - self.knots[i]);
                d[j] = d[j - 1].blend(d[j], alpha);
            }
        }
        let alpha = (argument(n) - self.knots[k]) / (self.knots[k + 1] - self.knots[k]);
        (d[n - 1].blend(d[n], alpha), d[n - 1], d[n])
    }
    fn jet(&self, t: f64, k: usize, ctrl: impl FnMut(usize) -> H) -> Result<(V3, V3)> {
        let (h, a, b) = self.blossom(k, ctrl, |_| t);
        let p = h.project()?;
        let derivative = ((b.xyz - a.xyz) - p * (b.w - a.w))
            * (self.degree as f64 / h.w / (self.knots[k + 1] - self.knots[k]));
        require(
            derivative.len().is_finite(),
            "Unresolved rational derivative.",
        )?;
        Ok((p, derivative))
    }
}
fn controls(points: &[V3], weights: &[f64], count: usize) -> Result<Vec<H>> {
    require(
        count <= 1_000_000 && points.len() == count && weights.len() == count,
        "Spline control count mismatch.",
    )?;
    points
        .iter()
        .zip(weights)
        .map(|(&p, &w)| H::from(p, w))
        .collect()
}
#[derive(Clone, Debug)]
pub struct Curve {
    axis: Axis,
    control: Vec<H>,
}
impl Curve {
    pub fn new(axis: Axis, points: &[V3], weights: &[f64]) -> Result<Self> {
        Ok(Self {
            control: controls(points, weights, axis.count)?,
            axis,
        })
    }
    pub fn bezier(points: &[V3]) -> Result<Self> {
        Self::new(Axis::bezier(points.len())?, points, &vec![1.; points.len()])
    }
    pub fn at(&self, t: f64) -> Result<V3> {
        self.axis
            .evaluate(t, self.axis.span(t)?, |i| self.control[i])
            .project()
    }
    /// Returns a bounded chord approximation of a single rational Bézier span.
    /// The convex hull bounds distance to the chord for positive weights.
    pub fn tessellate_bezier(&self, tolerance: f64) -> Result<Vec<V3>> {
        require(
            self.axis.count == self.axis.degree + 1,
            "Subdivision requires a single Bézier span.",
        )?;
        self.tessellate(tolerance)
    }
    /// At a knot this returns the right derivative, except at the domain end.
    pub fn derivative(&self, t: f64) -> Result<V3> {
        Ok(self.axis.jet(t, self.axis.span(t)?, |i| self.control[i])?.1)
    }
    fn spans(&self) -> impl Iterator<Item = usize> + '_ {
        (self.axis.degree..self.axis.count).filter(|&i| self.axis.knots[i] < self.axis.knots[i + 1])
    }
    fn net(&self, k: usize) -> Vec<H> {
        let n = self.axis.degree;
        (0..=n)
            .map(|i| {
                self.axis
                    .blossom(
                        k,
                        |j| self.control[j],
                        |r| self.axis.knots[k + usize::from(r > n - i)],
                    )
                    .0
            })
            .collect()
    }
    /// Subdivide each nonempty knot span with a positive-weight hull bound.
    pub fn tessellate(&self, tolerance: f64) -> Result<Vec<V3>> {
        require(
            tolerance >= ABS_TOL && valid(tolerance),
            "Invalid chord tolerance.",
        )?;
        let mut out = vec![self.control[0].project()?];
        for k in self.spans() {
            let mut stack = vec![(self.net(k), 0)];
            while let Some((c, depth)) = stack.pop() {
                let n = c.len() - 1;
                let a = c[0].project()?;
                let b = c[n].project()?;
                let v = b - a;
                let length = v.len2();
                let mut flat = true;
                for &h in &c[1..n] {
                    let p = h.project()? - a;
                    let t = if length > 0. {
                        (p.dot(v) / length).clamp(0., 1.)
                    } else {
                        0.
                    };
                    if (p - v * t).len() > tolerance {
                        flat = false;
                        break;
                    }
                }
                require(out.len() < 131072, "Bézier subdivision budget exceeded.")?;
                if flat {
                    out.push(b);
                    continue;
                }
                require(depth < 32, "Bézier subdivision cannot meet tolerance.")?;
                let (left, right) = split(c);
                stack.push((right, depth + 1));
                stack.push((left, depth + 1));
            }
        }
        Ok(out)
    }
}

fn split(mut c: Vec<H>) -> (Vec<H>, Vec<H>) {
    let n = c.len() - 1;
    let mut left = vec![c[0]];
    let mut right = vec![c[n]];
    for r in 1..=n {
        for j in 0..=n - r {
            c[j] = c[j].blend(c[j + 1], 0.5);
        }
        left.push(c[0]);
        right.push(c[n - r]);
    }
    right.reverse();
    (left, right)
}
#[derive(Clone, Debug, PartialEq)]
pub struct Surface {
    u: Axis,
    v: Axis,
    control: Vec<H>,
}
impl Surface {
    pub fn new(u: Axis, v: Axis, points: &[V3], weights: &[f64]) -> Result<Self> {
        Ok(Self {
            control: controls(points, weights, u.count * v.count)?,
            u,
            v,
        })
    }
    pub fn at(&self, u: f64, v: f64) -> Result<V3> {
        let i = self.u.span(u)?;
        let j = self.v.span(v)?;
        self.v
            .evaluate(v, j, |y| {
                self.u
                    .evaluate(u, i, |x| self.control[y * self.u.count + x])
            })
            .project()
    }
}

impl Surface {
    /// Point and analytic parameter derivatives in increasing u and v.
    pub fn differential(&self, u: f64, v: f64) -> Result<(V3, V3, V3)> {
        let (i, j) = (self.u.span(u)?, self.v.span(v)?);
        let row = |x: usize, y: usize| self.control[y * self.u.count + x];
        let (p, du) = self.u.jet(u, i, |x| self.v.evaluate(v, j, |y| row(x, y)))?;
        let (_, dv) = self.v.jet(v, j, |y| self.u.evaluate(u, i, |x| row(x, y)))?;
        Ok((p, du, dv))
    }
    pub fn normal(&self, u: f64, v: f64) -> Result<V3> {
        let (_, du, dv) = self.differential(u, v)?;
        let n = du.unit()?.cross(dv.unit()?);
        require(n.len() > ANGLE_TOL, "Singular surface normal.")?;
        n.unit()
    }
}

impl Curve {
    /// Isolate transverse roots of the homogeneous plane equation. Positive
    /// weights preserve signs. Reject coincident spans, unresolved clusters
    /// and tangencies instead of returning a partial list of intersections.
    pub fn intersect_plane(&self, plane: Plane) -> Result<Vec<(f64, V3)>> {
        let mut roots = Vec::new();
        let mut budget = 262144usize;
        let mut last_direction = None;
        for k in self.spans() {
            let mut stack = vec![(self.axis.knots[k], self.axis.knots[k + 1], self.net(k), 0)];
            while let Some((l, h, net, depth)) = stack.pop() {
                budget = budget
                    .checked_sub(1)
                    .ok_or(Error::new("Spline root budget exceeded."))?;
                let n = net.len() - 1;
                let mut signs = [0.; MAX_DEGREE + 1];
                let mut last = 0.;
                let mut changes = 0;
                let mut scale = 1.0_f64;
                for (i, c) in net.iter().enumerate() {
                    let p = c.project()?;
                    scale = scale.max(p.max_abs());
                    let d = plane.signed_distance(p);
                    signs[i] = d;
                    if d != 0. {
                        if last != 0. && (last > 0.) != (d > 0.) {
                            changes += 1
                        }
                        last = d;
                    }
                }
                let eps = tolerance(scale);
                let roundoff = 32. * f64::EPSILON * scale;
                require(last != 0., "Spline span coincident with plane.")?;
                let a = signs[0];
                let b = signs[n];
                require(
                    [a, b].iter().all(|v| *v == 0. || v.abs() > roundoff),
                    "Ambiguous spline endpoint near plane.",
                )?;
                let mut emit = |t: f64, positive: bool| -> Result<()> {
                    let p = self.at(t)?;
                    require(
                        plane.signed_distance(p).abs() <= eps,
                        "Unresolved spline root residual.",
                    )?;
                    if let Some(&(prev, q)) = roots.last() {
                        if prev == t {
                            require(
                                last_direction == Some(positive),
                                "Spline touches plane at a knot.",
                            )?;
                            return Ok(());
                        }
                        require(
                            t > prev && (p - q).len() > eps,
                            "Unresolved neighboring spline roots.",
                        )?;
                    }
                    roots.push((t, p));
                    last_direction = Some(positive);
                    Ok(())
                };
                if a == 0. {
                    require(signs[1].abs() > roundoff, "Tangency at spline span start.")?;
                    emit(l, signs[1] > 0.)?;
                }
                if changes == 1 && a != 0. && b != 0. && (a > 0.) != (b > 0.) {
                    let (mut lo, mut hi) = (l, h);
                    let mut best = if a.abs() < b.abs() {
                        (l, a.abs())
                    } else {
                        (h, b.abs())
                    };
                    for _ in 0..80 {
                        let t = lo + (hi - lo) * 0.5;
                        if t == lo || t == hi {
                            break;
                        }
                        let f = plane.signed_distance(self.at(t)?);
                        if f.abs() < best.1 {
                            best = (t, f.abs());
                        }
                        if f == 0. {
                            break;
                        }
                        if (a > 0.) == (f > 0.) { lo = t } else { hi = t }
                    }
                    require(
                        best.0 > l && best.0 < h,
                        "Unresolved spline root parameter.",
                    )?;
                    emit(best.0, b > a)?;
                } else if changes > 0
                    || (a != 0. && b != 0. && signs[1..n].iter().any(|v| v.abs() <= roundoff))
                {
                    let mid = l + (h - l) * 0.5;
                    require(
                        mid > l && mid < h && depth < 48,
                        "Unresolved multiple spline roots.",
                    )?;
                    let (left, right) = split(net);
                    stack.extend([(mid, h, right, depth + 1), (l, mid, left, depth + 1)]);
                    continue;
                }
                if b == 0. {
                    require(
                        signs[n - 1].abs() > roundoff,
                        "Tangency at spline span end.",
                    )?;
                    emit(h, signs[n - 1] < 0.)?;
                }
            }
        }
        Ok(roots)
    }
}
