//! Gauge. Analytic sparse Jacobian, damped least squares on small sketches.
//! Positional residuals are measured in mm. Angle residuals use the shorter
//! initial edge length as a fixed weight.
use crate::{Error, Result, datum::*, require};
pub const MAX_POINTS: usize = 128;
pub const MAX_RULES: usize = 512;
#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    X = 0,
    Y = 1,
    Horizontal = 2,
    Vertical = 3,
    Distance = 4,
    Dx = 5,
    Dy = 6,
    Equal = 7,
    Parallel = 8,
    Perpendicular = 9,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rule {
    pub kind: Kind,
    pub indices: [usize; 4],
    pub value: f64,
}
impl Rule {
    fn arity(self) -> usize {
        match self.kind {
            Kind::X | Kind::Y => 1,
            Kind::Equal | Kind::Parallel | Kind::Perpendicular => 4,
            _ => 2,
        }
    }
    fn weight(self, p: &[V2]) -> f64 {
        let [a, b, c, d] = self.indices;
        match self.kind {
            Kind::Parallel | Kind::Perpendicular => (p[b] - p[a]).len().min((p[d] - p[c]).len()),
            _ => 1.,
        }
    }
    fn evaluate(self, p: &[V2], weight: f64) -> Result<(f64, [V2; 4])> {
        use Kind::*;
        let [a, b, c, d] = self.indices;
        let (x, y, z) = (V2::new(1., 0.), V2::new(0., 1.), V2::ZERO);
        if self.kind == X {
            return Ok((p[a].x - self.value, [x, z, z, z]));
        }
        if self.kind == Y {
            return Ok((p[a].y - self.value, [y, z, z, z]));
        }
        let u = p[b] - p[a];
        let (r, du, dv) = match self.kind {
            Horizontal => (u.y, y, z),
            Vertical => (u.x, x, z),
            Dx => (u.x - self.value, x, z),
            Dy => (u.y - self.value, y, z),
            Distance => (u.len() - self.value, u.unit()?, z),
            Equal => {
                let v = p[d] - p[c];
                (u.len() - v.len(), u.unit()?, -v.unit()?)
            }
            Parallel | Perpendicular => {
                let v = p[d] - p[c];
                use std::f64::consts::{FRAC_PI_2, PI};
                require(
                    u.len() > ABS_TOL && v.len() > ABS_TOL,
                    "Constraint edge has collapsed.",
                )?;
                let target = if self.kind == Parallel { 0. } else { FRAC_PI_2 };
                let angle = u.cross(v).atan2(u.dot(v)) - target;
                let r = angle - PI * (angle / PI).round();
                (
                    r * weight,
                    -u.perp() * (weight / u.len2()),
                    v.perp() * (weight / v.len2()),
                )
            }
            _ => unreachable!(),
        };
        Ok((r, [-du, du, -dv, dv]))
    }
}
#[derive(Debug)]
pub struct Solution {
    pub points: Vec<V2>,
    pub iterations: usize,
    pub max_error: f64,
}

#[cfg(target_os = "macos")]
fn positive_solve(a: &mut [f64], b: &mut [f64]) -> bool {
    #[link(name = "Accelerate", kind = "framework")]
    unsafe extern "C" {
        #[link_name = "dposv$NEWLAPACK"]
        fn posv(
            uplo: *const i8,
            n: *const i32,
            rhs: *const i32,
            a: *mut f64,
            lda: *const i32,
            b: *mut f64,
            ldb: *const i32,
            info: *mut i32,
        );
    }
    let n = b.len() as i32;
    let mut info = 0;
    assert_eq!(a.len(), b.len() * b.len());
    // SAFETY: bounded dimension, contiguous symmetric n*n matrix, one n-vector.
    // LAPACK overwrites only these exclusively borrowed slices.
    unsafe {
        posv(
            c"U".as_ptr(),
            &n,
            &1,
            a.as_mut_ptr(),
            &n,
            b.as_mut_ptr(),
            &n,
            &mut info,
        );
    }
    info == 0
}
#[cfg(not(target_os = "macos"))]
fn positive_solve(a: &mut [f64], b: &mut [f64]) -> bool {
    let n = b.len();
    for i in 0..n {
        for j in 0..=i {
            let mut v = a[i * n + j];
            for k in 0..j {
                v -= a[i * n + k] * a[j * n + k];
            }
            if i == j && v <= 0. {
                return false;
            }
            a[i * n + j] = if i == j { v.sqrt() } else { v / a[j * n + j] };
        }
        for j in 0..i {
            b[i] -= a[i * n + j] * b[j];
        }
        b[i] /= a[i * n + i];
    }
    for i in (0..n).rev() {
        for j in i + 1..n {
            b[i] -= a[j * n + i] * b[j];
        }
        b[i] /= a[i * n + i];
    }
    true
}

pub fn solve(points: &[V2], rules: &[Rule]) -> Result<Solution> {
    require(
        !points.is_empty() && points.len() <= MAX_POINTS && rules.len() <= MAX_RULES,
        "Constrained sketches support up to 128 points and 512 rules.",
    )?;
    require(
        points.iter().all(|p| p.valid()),
        "Invalid sketch coordinate.",
    )?;
    let mut weights = Vec::with_capacity(rules.len());
    for &r in rules {
        require(
            r.indices[..r.arity()].iter().all(|&i| i < points.len()) && valid(r.value),
            "Invalid constraint reference or dimension.",
        )?;
        require(
            r.kind != Kind::Distance || r.value > ABS_TOL,
            "Distance must be positive.",
        )?;
        let w = r.weight(points);
        require(w > ABS_TOL, "Undefined direction in angle constraint.")?;
        weights.push(w);
    }
    let mut p = points.to_vec();
    let mut trial = p.clone();
    let n = p.len() * 2;
    let mut a = vec![0.; n * n];
    let mut b = vec![0.; n];
    let mut lambda = 1e-4_f64;
    for iteration in 0..100 {
        let tol = tolerance(p.iter().map(|v| v.max_abs()).fold(0., f64::max)) * 0.1;
        let mut max_error = 0_f64;
        let mut angular_ok = true;
        let mut score = 0.;
        a.fill(0.);
        b.fill(0.);
        for (&r, &weight) in rules.iter().zip(&weights) {
            let (e, g) = r.evaluate(&p, weight)?;
            require(e.is_finite(), "Non-finite constraint residual.")?;
            max_error = max_error.max(e.abs());
            if matches!(r.kind, Kind::Parallel | Kind::Perpendicular) {
                angular_ok &= e.abs() <= 1e-9 * weight;
            }
            score += e * e;
            // Accumulate JᵀJ without allocating a dense Jacobian.
            for i in 0..r.arity() {
                let ii = 2 * r.indices[i];
                b[ii] -= e * g[i].x;
                b[ii + 1] -= e * g[i].y;
                for j in 0..r.arity() {
                    let ij = ii * n + 2 * r.indices[j];
                    a[ij] += g[i].x * g[j].x;
                    a[ij + 1] += g[i].x * g[j].y;
                    a[ij + n] += g[i].y * g[j].x;
                    a[ij + n + 1] += g[i].y * g[j].y;
                }
            }
        }
        if max_error <= tol && angular_ok {
            return Ok(Solution {
                points: p,
                iterations: iteration,
                max_error,
            });
        }
        for i in 0..n {
            a[i * n + i] += lambda;
        }
        if !positive_solve(&mut a, &mut b) {
            lambda *= 10.;
            continue;
        }
        for (i, v) in trial.iter_mut().enumerate() {
            *v = p[i] + V2::new(b[i * 2], b[i * 2 + 1]);
        }
        let mut cost = 0.;
        for (&r, &w) in rules.iter().zip(&weights) {
            match r.evaluate(&trial, w) {
                Ok((e, _)) => cost += e * e,
                Err(_) => {
                    cost = f64::INFINITY;
                    break;
                }
            }
        }
        if cost < score && trial.iter().all(|v| v.valid()) {
            std::mem::swap(&mut p, &mut trial);
            lambda = (lambda * 0.25).max(1e-12);
        } else {
            lambda *= 10.;
            if lambda > 1e12 {
                break;
            }
        }
    }
    Err(Error::new(
        "Constraints conflict or the solver could not converge. Check dimensions and starting positions.",
    ))
}
