//! Boolean identities for strictly separated boundaries. Every component
//! retains its original analytic definition. Negative orientation denotes a void.
use crate::{
    Error, Result,
    datum::*,
    forge::{Boolean, Shape, Solid},
    require,
};
use std::sync::atomic::{AtomicBool, Ordering};

fn apart(a: Bounds, b: Bounds, tol: f64) -> bool {
    (0..3).any(|k| a.lo.axis(k) - b.hi.axis(k) > tol || b.lo.axis(k) - a.hi.axis(k) > tol)
}

// A sufficient containment certificate. Require the entire inner bounding
// box in the interior half-space of every planar face. For a revolution,
// require every radial segment from the axis to each box corner to be in
// every meridian half-plane. Their revolution is a convex subset of stock.
fn contains(s: &Solid, b: Bounds, tol: f64) -> bool {
    let center = b.center();
    let half = b.span() * 0.5;
    if let Some(poly) = s.planar() {
        return poly.faces().iter().all(|f| {
            let p = poly.vertices()[poly.half_edges()[f.first as usize].start as usize];
            let n = f.normal;
            (p - center).dot(n) > half.dot(V3::new(n.x.abs(), n.y.abs(), n.z.abs())) + tol
        });
    }
    if let Some((origin, axis, [wire])) = s.spindle() {
        let corners: [V2; 8] = std::array::from_fn(|i| {
            let p = V3::new(
                if i & 1 == 0 { b.lo.x } else { b.hi.x },
                if i & 2 == 0 { b.lo.y } else { b.hi.y },
                if i & 4 == 0 { b.lo.z } else { b.hi.z },
            ) - origin;
            V2::new(p.cross(axis).len(), p.dot(axis))
        });
        return wire.iter().enumerate().all(|(i, &p)| {
            let q = wire[(i + 1) % wire.len()];
            if p.x == 0. && q.x == 0. {
                return true;
            }
            let margin = tol * (q - p).len();
            corners
                .iter()
                .all(|&v| orient(p, q, v) > margin && orient(p, q, V2::new(0., v.y)) > margin)
        });
    }
    if let Shape::Shells(parts) = &s.shape {
        return parts
            .iter()
            .all(|(p, negative)| !negative || apart(b, p.bounds(), tol))
            && parts
                .iter()
                .any(|(p, negative)| !negative && contains(p, b, tol));
    }
    false
}

fn collect(a: &Solid, b: &Solid, negative: bool) -> Result<Solid> {
    require(
        a.byte_size() + b.byte_size() <= 32 * 1024 * 1024,
        "Shell storage limit reached.",
    )?;
    let mut parts = Vec::new();
    for (s, flip) in [(a, false), (b, negative)] {
        if let Shape::Shells(group) = &s.shape {
            parts.extend(group.iter().map(|(part, sign)| (part.clone(), sign ^ flip)));
        } else {
            parts.push((s.clone(), flip));
        }
    }
    finish(parts)
}

pub(crate) fn finish(parts: Vec<(Solid, bool)>) -> Result<Solid> {
    require(
        (2..=128).contains(&parts.len()),
        "Compound component limit reached.",
    )?;
    let mut bounds = parts[0].0.bounds();
    let mut volume = Sum::default();
    let mut area = Sum::default();
    for (part, negative) in &parts {
        if !negative {
            bounds = bounds.union(part.bounds());
        }
        volume.add(if *negative {
            -part.volume()
        } else {
            part.volume()
        });
        area.add(part.area());
    }
    let (volume, area) = (volume.get(), area.get());
    require(
        volume > bounds.tol() * area / 8.,
        "Unresolved compound volume.",
    )?;
    Ok(Solid {
        shape: Shape::Shells(parts),
        volume,
        area,
        bounds,
    })
}

pub(crate) fn resolve(
    a: &Solid,
    b: &Solid,
    op: Boolean,
    cancel: &AtomicBool,
    original: Error,
) -> Result<Solid> {
    require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
    let tol = 4. * a.bounds().tol().max(b.bounds().tol());
    let empty = Error::new("Boolean result is empty.");
    if apart(a.bounds(), b.bounds(), tol) {
        return match op {
            Boolean::Union => collect(a, b, false),
            Boolean::Difference => Ok(a.clone()),
            Boolean::Intersection => Err(empty),
        };
    }
    if contains(a, b.bounds(), tol) {
        return match op {
            Boolean::Union => Ok(a.clone()),
            Boolean::Intersection => Ok(b.clone()),
            Boolean::Difference => collect(a, b, true),
        };
    }
    if contains(b, a.bounds(), tol) {
        return match op {
            Boolean::Union => Ok(b.clone()),
            Boolean::Intersection => Ok(a.clone()),
            Boolean::Difference => Err(empty),
        };
    }
    Err(original)
}
