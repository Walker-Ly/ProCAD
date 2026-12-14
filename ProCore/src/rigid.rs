//! Proper rigid motion in world coordinates. Translation follows rotation.
//! Preserve analytic descriptions, even for shapes with no closed-form
//! world-aligned extent, by retaining the local shape and its frame.
use crate::{
    Error, Result,
    boundary::Builder,
    datum::*,
    forge::{self, Boolean, Shape, Solid},
    lathe::Lathe,
    require,
};
use std::sync::atomic::AtomicBool;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Frame {
    pub(crate) x: V3,
    pub(crate) y: V3,
    pub(crate) z: V3,
    pub(crate) origin: V3,
}
impl Frame {
    pub fn new(axis: V3, radians: f64, origin: V3) -> Result<Self> {
        require(
            axis.valid() && axis.len() > ABS_TOL && origin.valid() && radians.abs() <= 1e6,
            "Invalid rigid displacement.",
        )?;
        let unit = axis.unit()?;
        let (s, c) = Placement {
            angle: radians,
            ..Placement::default()
        }
        .rotation();
        let rot = |d: V3| d * c + unit.cross(d) * s + unit * (unit.dot(d) * (1. - c));
        Ok(Self {
            x: rot(V3::X),
            y: rot(V3::Y),
            z: rot(V3::Z),
            origin,
        })
    }
    pub fn normal(self, v: V3) -> V3 {
        self.x * v.x + self.y * v.y + self.z * v.z
    }
    pub fn point(self, p: V3) -> V3 {
        self.origin + self.normal(p)
    }
    pub fn local(self, p: V3) -> V3 {
        let q = p - self.origin;
        V3::new(q.dot(self.x), q.dot(self.y), q.dot(self.z))
    }
    fn composed(self, b: Self) -> Self {
        Self {
            x: self.normal(b.x),
            y: self.normal(b.y),
            z: self.normal(b.z),
            origin: self.point(b.origin),
        }
    }
}

impl Solid {
    pub fn transformed(&self, frame: Frame) -> Result<Self> {
        if let Shape::Orbit(s) = &self.shape {
            return s.moved(frame);
        }
        if let Shape::Shells(parts) = &self.shape {
            return crate::shells::finish(
                parts
                    .iter()
                    .map(|(s, sign)| Ok((s.transformed(frame)?, *sign)))
                    .collect::<Result<_>>()?,
            );
        }
        if let Some((origin, axis, wires)) = self.spindle() {
            return Lathe::build(frame.point(origin), frame.normal(axis), wires.to_vec());
        }
        if let Some(poly) = self.planar() {
            let mut builder = Builder::with_capacity(poly.vertices().len(), poly.faces().len());
            for &p in poly.vertices() {
                builder.vertices.push(frame.point(p))
            }
            for f in poly.faces() {
                builder.face(poly.loop_of(f));
            }
            let boundary = builder.finish()?;
            boundary.check_volume(self.volume())?;
            require(
                (boundary.area() - self.area()).abs() <= self.area() * 1e-8,
                "Rotation lost surface precision.",
            )?;
            return Ok(forge::planar(boundary, None));
        }
        if let Shape::Located { local, pose } = &self.shape {
            return local.transformed(frame.composed(*pose));
        }
        let bounds = self.bounds();
        let mut b = Bounds::point(frame.point(bounds.lo));
        for i in 1..8 {
            let v = frame.point(V3::new(
                if i & 1 == 0 { bounds.lo.x } else { bounds.hi.x },
                if i & 2 == 0 { bounds.lo.y } else { bounds.hi.y },
                if i & 4 == 0 { bounds.lo.z } else { bounds.hi.z },
            ));
            require(
                v.valid() && b.lo.valid(),
                "Transformed geometry outside the coordinate range.",
            )?;
            b.include(v);
        }
        require(
            self.volume() > b.tol() * self.area() / 8.,
            "Unresolved rigid placement.",
        )?;
        Ok(Self {
            shape: Shape::Located {
                local: Box::new(self.clone()),
                pose: frame,
            },
            bounds: b,
            area: self.area(),
            volume: self.volume(),
        })
    }
}

// Use the same arrangement engine for offset parallel axes at any tilt.
pub(crate) fn parallel(a: &Solid, b: &Solid, op: Boolean, cancel: &AtomicBool) -> Result<Solid> {
    let (origin, z, _) = a.spindle().ok_or(Error::new("Missing parallel axis."))?;
    let (x, y) = crate::lathe::basis(z)?;
    let pose = Frame { x, y, z, origin };
    let local = |s: &Solid| -> Result<Solid> {
        let (o, u, wires) = s.spindle().unwrap();
        let mut wires = wires.to_vec();
        if u.dot(z) < 0. {
            for w in &mut wires {
                for v in w.iter_mut() {
                    v.y = -v.y;
                }
                w.reverse();
            }
        }
        // Projecting a shared base plane into the common frame can
        // introduce a few ulps of height even for identical stations.
        let mut base = pose.local(o);
        let roundoff = 16. * f64::EPSILON * origin.max_abs().max(o.max_abs()).max(1.);
        if base.z.abs() <= roundoff {
            base.z = 0.;
        }
        Lathe::build(base, V3::Z, wires)
    };
    let result = crate::strata::combine(&local(a)?, &local(b)?, op, cancel)?;
    if z == V3::Z && origin == V3::ZERO {
        Ok(result)
    } else {
        result.transformed(pose)
    }
}
