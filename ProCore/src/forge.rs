//! Forge. Each construction has an embedding argument in addition to local
//! topology checks. Curved bodies retain analytic trim data at all LODs.
pub use crate::ortho::Boolean;
use crate::{
    Error, Result,
    boundary::{Boundary, Builder, MAX_FACES},
    datum::*,
    ortho,
    profile::Profile,
    require,
};
use std::{f64::consts::PI, sync::atomic::AtomicBool};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Section {
    /// Translation of the local profile. Section planes have increasing z.
    pub offset: V3,
    pub scale: f64,
}
#[derive(Clone, Debug)]
pub(crate) enum Shape {
    Isoline(Box<crate::spline::isoline::Isoline>),
    Mantle(Box<crate::spline::mantle::Mantle>),
    Flow(Box<crate::blend::Flow>),
    Orbit(Box<crate::lathe::Orbit>),
    Oculus(Box<crate::spline::lamina::Oculus>),
    Rolling(Box<crate::blend::Rolling>),
    Lamina(Box<crate::spline::lamina::Lamina>),
    Shells(Vec<(Solid, bool)>),
    Located {
        local: Box<Solid>,
        pose: crate::rigid::Frame,
    },
    Ports(crate::port::Ports),
    Crossing(Box<crate::crossing::Crossing>),
    Strata(crate::strata::Strata),
    Lathe(crate::lathe::Lathe),
    Planar {
        boundary: Boundary,
        boxes: Option<Vec<Bounds>>,
    },
    /// Each non-axis edge in (radius,z) generates a trimmed plane, cone
    /// or cylinder. Edges share their endpoint circles.
    Revolution {
        center: V3,
        profile: Vec<V2>,
    },
    Bored {
        center: V2,
        radius: f64,
        base: f64,
        top: f64,
    },
    /// Counterclockwise lines and true circular arcs, swept along Z.
    Rounded {
        pose: Placement,
        half: V2,
        height: f64,
        radius: f64,
    },
}
#[derive(Clone, Debug)]
pub struct Solid {
    pub(crate) shape: Shape,
    pub(crate) bounds: Bounds,
    pub(crate) area: f64,
    pub(crate) volume: f64,
}
fn check_dimensions(size: V3, tol: f64) -> Result<()> {
    require(
        size.valid() && size.x > tol && size.y > tol && size.z > tol,
        "Dimensions must be positive and above model resolution.",
    )
}
fn rectangle(w: f64, d: f64) -> Vec<V2> {
    let (x, y) = (0.5 * w, 0.5 * d);
    vec![
        V2::new(-x, -y),
        V2::new(x, -y),
        V2::new(x, y),
        V2::new(-x, y),
    ]
}
pub(crate) fn planar(boundary: Boundary, boxes: Option<Vec<Bounds>>) -> Solid {
    Solid {
        bounds: boundary.bounds(),
        area: boundary.area(),
        volume: boundary.volume(),
        shape: Shape::Planar { boundary, boxes },
    }
}
impl Solid {
    pub fn area(&self) -> f64 {
        self.area
    }
    pub fn volume(&self) -> f64 {
        self.volume
    }
    pub fn bounds(&self) -> Bounds {
        self.bounds
    }
    pub fn planar(&self) -> Option<&Boundary> {
        match &self.shape {
            Shape::Planar { boundary, .. } => Some(boundary),
            _ => None,
        }
    }
    pub fn is_orthogonal(&self) -> bool {
        matches!(self.shape, Shape::Planar { boxes: Some(_), .. })
    }
    pub(crate) fn boxes(&self) -> Result<&[Bounds]> {
        match &self.shape {
            Shape::Planar { boxes: Some(b), .. } => Ok(b),
            _ => Err(Error::new(
                "Boolean operations require axis-aligned orthogonal operands.",
            )),
        }
    }
    /// Centered in XY, base at local z=0.
    pub fn block(size: V3, pose: Placement) -> Result<Self> {
        pose.check()?;
        check_dimensions(size, ABS_TOL)?;
        Self::extrude(rectangle(size.x, size.y), size.z, pose)
    }
    pub fn extrude(points: Vec<V2>, height: f64, pose: Placement) -> Result<Self> {
        Self::loft(
            points,
            &[
                Section {
                    offset: V3::ZERO,
                    scale: 1.,
                },
                Section {
                    offset: V3::Z * height,
                    scale: 1.,
                },
            ],
            pose,
        )
    }
    /// A translation sweep with piecewise-linear spine. Constant section
    /// orientation, no Frenet frame flips and no crossing section planes.
    pub fn sweep(points: Vec<V2>, path: &[V3], pose: Placement) -> Result<Self> {
        require(
            (2..=2048).contains(&path.len()),
            "Sweep requires 2–2048 stations.",
        )?;
        let sections: Vec<_> = path
            .iter()
            .map(|&offset| Section { offset, scale: 1. })
            .collect();
        Self::loft(points, &sections, pose)
    }
    /// Homothetic sections in strictly ascending parallel planes. Every
    /// intermediate section is a positive similarity of the original loop.
    pub fn loft(points: Vec<V2>, sections: &[Section], pose: Placement) -> Result<Self> {
        pose.check()?;
        let n = points.len();
        require(
            (3..=crate::profile::MAX_PROFILE).contains(&n),
            "Invalid profile point count.",
        )?;
        require(
            (2..=2048).contains(&sections.len()) && (sections.len() - 1) * n <= MAX_FACES - 2,
            "Loft station or face budget exceeded.",
        )?;
        let min_scale = sections
            .iter()
            .map(|s| s.scale)
            .fold(f64::INFINITY, f64::min)
            * pose.scale;
        let extent = points.iter().map(|p| p.max_abs()).fold(0., f64::max);
        let limit = sections
            .iter()
            .map(|s| s.offset.max_abs() + extent * s.scale)
            .fold(0., f64::max);
        let world_tol = tolerance(pose.origin.max_abs() + 2. * pose.scale * limit);
        let p = Profile::checked(points, world_tol / min_scale)?;
        let mut builder = Builder::with_capacity(n * sections.len(), (sections.len() - 1) * n + 2);
        let mut vol = Sum::default();
        for (station, s) in sections.iter().enumerate() {
            require(
                s.offset.valid() && (1e-6..=1e6).contains(&s.scale),
                "Invalid loft scale or displacement.",
            )?;
            pose.append_section(p.points(), s.scale, s.offset, &mut builder.vertices);
            if station == 0 {
                continue;
            }
            let prev = sections[station - 1];
            let dz = s.offset.z - prev.offset.z;
            require(
                builder.vertices[station * n].z - builder.vertices[(station - 1) * n].z > world_tol,
                "Station heights must be strictly increasing.",
            )?;
            vol.add(
                p.area()
                    * dz
                    * (prev.scale * prev.scale + prev.scale * s.scale + s.scale * s.scale)
                    / 3.,
            );
            let base = ((station - 1) * n) as u32;
            let stride = n as u32;
            for i in 0..stride {
                let a = base + i;
                let b = base + (i + 1) % stride;
                builder.face([a, b, b + stride, a + stride]);
            }
        }
        let last = ((sections.len() - 1) * n) as u32;
        builder.face((0..n as u32).rev());
        builder.face(last..last + n as u32);
        let shell = builder.finish()?;
        shell.check_volume(vol.get() * pose.scale.powi(3))?;
        let boxes = if sections.len() == 2
            && sections[0].scale == sections[1].scale
            && sections[0].offset.xy() == sections[1].offset.xy()
        {
            orthogonal_prism(&shell, n)?
        } else {
            None
        };
        Ok(planar(shell, boxes))
    }
    pub fn rotational_csg(&self) -> bool {
        if let Shape::Revolution { profile, .. } = &self.shape {
            (0..profile.len()).all(|i| {
                let a = profile[i];
                let b = profile[(i + 1) % profile.len()];
                a.x == b.x || a.y == b.y
            })
        } else {
            false
        }
    }
    fn axial_boolean(&self, other: &Self, op: Boolean, cancel: &AtomicBool) -> Result<Self> {
        let (
            Shape::Revolution {
                center: a,
                profile: p,
            },
            Shape::Revolution {
                center: b,
                profile: q,
            },
        ) = (&self.shape, &other.shape)
        else {
            return Err(Error::new("Expected coaxial solids."));
        };
        require(
            self.rotational_csg() && other.rotational_csg() && a.xy() == b.xy(),
            "Use the same XY axis and only radial or vertical profile edges.",
        )?;
        // The interior commutes with a full rotation away from r=0. Partition
        // the two meridian polygons, trace one simple boundary, then recheck
        // all axis contacts before accepting the solid of revolution.
        let region = |points: &[V2], offset: f64| {
            Self::extrude(
                points.iter().map(|v| V2::new(v.x, v.y + offset)).collect(),
                1.,
                Placement::default(),
            )
        };
        let x = region(p, 0.)?;
        let y = region(q, b.z - a.z)?;
        let (boundary, _) = ortho::construct(x.boxes()?, y.boxes()?, op, cancel)?;
        let mut next = vec![u32::MAX; boundary.vertices().len()];
        let mut first = None;
        let mut count = 0;
        for e in boundary.half_edges() {
            let t = boundary.half_edges()[e.twin as usize];
            if boundary.faces()[e.face as usize].normal.z > 0.5
                && boundary.faces()[t.face as usize].normal.z < 0.5
            {
                next[e.start as usize] = t.start;
                count += 1;
                first.get_or_insert(e.start);
            }
        }
        let first = first.ok_or(Error::new("No radial material remains."))?;
        let point = |id: u32| boundary.vertices()[id as usize].xy();
        let mut v = first;
        let mut path = Vec::new();
        for i in 0..count {
            require(
                v != u32::MAX && (i == 0 || v != first),
                "Multiple radial loops or enclosed voids are unsupported.",
            )?;
            let mid = next[v as usize];
            require(
                mid != u32::MAX && next[mid as usize] != u32::MAX,
                "Invalid meridian contour.",
            )?;
            let (s, m, t) = (point(v), point(mid), point(next[mid as usize]));
            if orient(s, m, t) != 0. {
                path.push(m);
            }
            v = mid;
        }
        require(v == first, "Radial Boolean contour is open.")?;
        Self::revolve(
            path,
            Placement {
                origin: *a,
                ..Placement::default()
            },
        )
    }
    fn circular_cut(&self, other: &Self, op: Boolean) -> Result<Self> {
        let stock = self.boxes()?;
        require(
            stock.len() == 1,
            "Circular cuts require one axis-aligned rectangular block.",
        )?;
        let Shape::Revolution { center, profile } = &other.shape else {
            return Err(Error::new("Expected a cylinder."));
        };
        require(
            profile.len() == 4 && other.rotational_csg() && profile.iter().any(|p| p.x == 0.),
            "Choose a solid cylinder without a bore as the tool.",
        )?;
        let radius = profile.iter().map(|p| p.x).fold(0., f64::max);
        let bounds = stock[0];
        let lo = bounds.lo;
        let hi = bounds.hi;
        let tol = bounds.tol().max(other.bounds.tol());
        require(
            center.x - radius - lo.x > tol
                && hi.x - center.x - radius > tol
                && center.y - radius - lo.y > tol
                && hi.y - center.y - radius > tol,
            "The entire cylinder must clear the four side faces of the block.",
        )?;
        let base = lo.z.max(other.bounds.lo.z);
        let top = hi.z.min(other.bounds.hi.z);
        require(
            top - base > tol,
            "Cylinder does not remove a resolved depth.",
        )?;
        if op == Boolean::Intersection {
            return Self::cylinder(
                radius,
                top - base,
                0.,
                Placement {
                    origin: center.xy().at(base),
                    ..Placement::default()
                },
            );
        }
        require(
            op == Boolean::Difference,
            "Use subtract or intersect for a block and cylinder.",
        )?;
        require(
            (base == lo.z || top == hi.z)
                && (base == lo.z || base - lo.z > tol)
                && (top == hi.z || hi.z - top > tol),
            "Open the bore to the top or bottom. Internal cavities and unresolved skins are unsupported.",
        )?;
        let through = base == lo.z && top == hi.z;
        let disk = PI * radius * radius;
        let area =
            self.area + 2. * PI * radius * (top - base) - if through { 2. * disk } else { 0. };
        let volume = self.volume - disk * (top - base);
        require(volume > tol * area / 8., "Unresolved bored volume.")?;
        Ok(Self {
            shape: Shape::Bored {
                center: center.xy(),
                radius,
                base,
                top,
            },
            bounds,
            area,
            volume,
        })
    }
    pub fn combine(&self, other: &Self, op: Boolean, cancel: &AtomicBool) -> Result<Self> {
        self.trimmed_boolean(other, op, cancel)
            .or_else(|err| crate::shells::resolve(self, other, op, cancel, err))
    }
    fn trimmed_boolean(&self, other: &Self, op: Boolean, cancel: &AtomicBool) -> Result<Self> {
        require(
            !cancel.load(std::sync::atomic::Ordering::Relaxed),
            "Canceled.",
        )?;
        if let (Shape::Located { local: l, pose: p }, Shape::Located { local: r, pose: q }) =
            (&self.shape, &other.shape)
            && p == q
        {
            return l.combine(r, op, cancel)?.transformed(*p);
        }
        if matches!(self.shape, Shape::Mantle(_) | Shape::Oculus(_))
            || matches!(other.shape, Shape::Mantle(_) | Shape::Oculus(_))
        {
            return crate::spline::mantle::mixed(self, other, op, cancel);
        }
        if matches!(self.shape, Shape::Orbit(_)) || matches!(other.shape, Shape::Orbit(_)) {
            return crate::lathe::orbit_boolean(self, other, op, cancel);
        }
        if matches!(self.shape, Shape::Lamina(_)) || matches!(other.shape, Shape::Lamina(_)) {
            return crate::spline::lamina::combine(self, other, op, cancel);
        }
        if self.is_orthogonal() && other.is_orthogonal() {
            let (shell, boxes) = ortho::construct(self.boxes()?, other.boxes()?, op, cancel)?;
            return Ok(planar(shell, Some(boxes)));
        }
        if let (Shape::Revolution { center: a, .. }, Shape::Revolution { center: b, .. }) =
            (&self.shape, &other.shape)
            && a.xy() == b.xy()
            && self.rotational_csg()
            && other.rotational_csg()
            && let Ok(result) = self.axial_boolean(other, op, cancel)
        {
            return Ok(result);
        }
        if let (Some((o, u, _)), Some((p, v, _))) = (self.spindle(), other.spindle()) {
            if u.cross(v).len() > 16. * f64::EPSILON {
                return crate::crossing::combine(self, other, op, cancel);
            }
            let offset = (p - o).cross(u).len();
            if offset <= self.bounds.tol().max(other.bounds.tol()) {
                let roundoff = 16. * f64::EPSILON * o.max_abs().max(p.max_abs()).max(1.);
                require(offset <= roundoff, "Unresolved axis clearance.")?;
                return crate::lathe::combine(self, other, op, cancel);
            }
            if u != V3::Z || v != V3::Z {
                return crate::rigid::parallel(self, other, op, cancel);
            }
        }
        if self.is_orthogonal()
            && let Ok(result) = self.circular_cut(other, op)
        {
            return Ok(result);
        }
        if op == Boolean::Intersection
            && other.is_orthogonal()
            && let Ok(result) = other.circular_cut(self, op)
        {
            return Ok(result);
        }
        // Parallel prismatic operands can have open side cuts or several
        // overlapping holes. The oblique path requires complete ellipse rims.
        if let (Some(a), Some(b)) = (self.planar(), other.planar())
            && (!crate::strata::eligible(self) || !crate::strata::eligible(other))
        {
            return crate::polyclip::combine(a, b, op, cancel);
        }
        if crate::strata::eligible(self) && crate::strata::eligible(other) {
            return crate::strata::combine(self, other, op, cancel);
        }
        if other.spindle().is_some() {
            return crate::port::combine(self, other, op, false, cancel);
        }
        if self.spindle().is_some() {
            return crate::port::combine(other, self, op, true, cancel);
        }
        Err(Error::new("Incompatible solid domains for this Boolean."))
    }
    pub fn shell_count(&self) -> usize {
        match &self.shape {
            Shape::Planar { boundary, .. } => boundary.shells() as usize,
            Shape::Shells(parts) => parts.iter().map(|(s, _)| s.shell_count()).sum(),
            Shape::Oculus(o) if o.above && !o.outside && o.low < o.stock.lo.z => 2,
            Shape::Isoline(m) => m.shells,
            Shape::Mantle(m) => m.domain.shells,
            Shape::Orbit(s) => s.shells,
            Shape::Lamina(m) => m.shells,
            Shape::Strata(shape) => shape.shells,
            Shape::Located { local, .. } => local.shell_count(),
            Shape::Lathe(v) => v.shells,
            Shape::Ports(v) => v.shells(),
            Shape::Crossing(v) if v.op == Boolean::Difference && v.range == v.interval(0) => 2,
            _ => 1,
        }
    }
    /// Open-top constant-thickness rectangular shell.
    pub fn shell(size: V3, thickness: f64, pose: Placement) -> Result<Self> {
        pose.check()?;
        check_dimensions(size, ABS_TOL)?;
        let t = thickness;
        require(
            t > ABS_TOL
                && size.x > 2. * t + ABS_TOL
                && size.y > 2. * t + ABS_TOL
                && size.z > t + ABS_TOL,
            "Wall thickness leaves no shell interior.",
        )?;
        let mut b = Builder::with_capacity(16, 14);
        for (w, d, h) in [
            (size.x, size.y, 0.),
            (size.x, size.y, size.z),
            (size.x - 2. * t, size.y - 2. * t, size.z),
            (size.x - 2. * t, size.y - 2. * t, t),
        ] {
            for pt in rectangle(w, d) {
                b.vertices.push(pose.apply(pt.at(h)));
            }
        }
        b.face([3, 2, 1, 0]);
        b.face([12, 13, 14, 15]);
        for i in 0..4 {
            let j = (i + 1) % 4;
            for k in [0, 4, 8] {
                b.face([i + k, j + k, j + k + 4, i + k + 4]);
            }
        }
        let shell = b.finish()?;
        let inner = Bounds::of(&shell.vertices()[8..])?;
        let outer = shell.bounds();
        shell.check_volume(
            (size.x * size.y * size.z - (size.x - 2. * t) * (size.y - 2. * t) * (size.z - t))
                * pose.scale.powi(3),
        )?;
        let boxes = if is_xy_orthogonal(&shell.vertices()[..4]) {
            Some(
                ortho::construct(
                    &[outer],
                    &[inner],
                    Boolean::Difference,
                    &AtomicBool::new(false),
                )?
                .1,
            )
        } else {
            None
        };
        Ok(planar(shell, boxes))
    }
    /// Equal setbacks at all four vertical edges of a rectangular prism.
    pub fn chamfer(size: V3, setback: f64, pose: Placement) -> Result<Self> {
        check_dimensions(size, ABS_TOL)?;
        let (x, y, t) = (0.5 * size.x, 0.5 * size.y, setback);
        require(
            t > ABS_TOL && t < x.min(y) - ABS_TOL,
            "Chamfer setback must be below half the shortest side.",
        )?;
        let p = vec![
            V2::new(-x + t, -y),
            V2::new(x - t, -y),
            V2::new(x, -y + t),
            V2::new(x, y - t),
            V2::new(x - t, y),
            V2::new(-x + t, y),
            V2::new(-x, y - t),
            V2::new(-x, -y + t),
        ];
        Self::extrude(p, size.z, pose)
    }
    /// Tangent quarter-cylinder fillets on the four vertical edges.
    pub fn fillet(size: V3, radius: f64, pose: Placement) -> Result<Self> {
        pose.check()?;
        check_dimensions(size, ABS_TOL)?;
        let half = size.xy() * 0.5;
        let (s, c) = pose.rotation();
        let x = half.x - radius;
        let y = half.y - radius;
        require(
            x > 0. && y > 0. && radius > 0.,
            "Fillet radius must be positive and below half the shortest side.",
        )?;
        let ext = V3::new(
            c.abs() * x + s.abs() * y + radius,
            s.abs() * x + c.abs() * y + radius,
            0.,
        ) * pose.scale;
        let bounds = Bounds::of(&[
            pose.origin - ext,
            pose.origin + ext + V3::Z * (size.z * pose.scale),
        ])?;
        require(
            x.min(y).min(radius).min(size.z) * pose.scale > bounds.tol(),
            "Fillet detail below model resolution.",
        )?;
        let cap = size.x * size.y - (4. - PI) * radius * radius;
        let perimeter = 4. * (x + y) + 2. * PI * radius;
        Ok(Self {
            shape: Shape::Rounded {
                pose,
                half,
                height: size.z,
                radius,
            },
            bounds,
            area: (2. * cap + perimeter * size.z) * pose.scale.powi(2),
            volume: cap * size.z * pose.scale.powi(3),
        })
    }
    pub fn cylinder(radius: f64, height: f64, bore: f64, pose: Placement) -> Result<Self> {
        require(
            radius > ABS_TOL && height > ABS_TOL && bore >= 0. && bore < radius,
            "Cylinder needs positive radius and height, with bore radius below outer radius.",
        )?;
        Self::revolve(
            vec![
                V2::new(bore, 0.),
                V2::new(radius, 0.),
                V2::new(radius, height),
                V2::new(bore, height),
            ],
            pose,
        )
    }
    /// Exact full revolution of a simple polygon in (radius,height).
    /// Axis contact is restricted to one full edge, avoiding pinched poles.
    pub fn revolve(points: Vec<V2>, pose: Placement) -> Result<Self> {
        pose.check()?;
        let profile =
            Profile::new(points.into_iter().map(|p| p * pose.scale).collect())?.into_points();
        let n = profile.len();
        let r = profile.iter().map(|p| p.x).fold(0., f64::max);
        let lo = profile.iter().map(|p| p.y).fold(f64::INFINITY, f64::min);
        let hi = profile
            .iter()
            .map(|p| p.y)
            .fold(f64::NEG_INFINITY, f64::max);
        let bounds = Bounds::of(&[
            pose.origin + V3::new(-r, -r, lo),
            pose.origin + V3::new(r, r, hi),
        ])?;
        let tol = bounds.tol();
        let mut poles = 0;
        let mut axis_edges = 0;
        let mut area = Sum::default();
        let mut moment = Sum::default();
        let start = profile[0];
        for i in 0..n {
            let a = profile[i];
            let b = profile[(i + 1) % n];
            require(
                (a.x == 0. || a.x > tol) && (a - b).len() > tol,
                "Revolution must stay on the positive side of the axis with resolved edges.",
            )?;
            if a.x == 0. {
                poles += 1;
                if b.x == 0. {
                    axis_edges += 1;
                }
            }
            area.add(PI * (a.x + b.x) * (b - a).len());
            moment.add(orient(start, a, b) * (start.x + a.x + b.x));
        }
        require(
            poles == 0 || (poles == 2 && axis_edges == 1),
            "Revolution has isolated or multiple axis contacts.",
        )?;
        let volume = PI * moment.get() / 3.;
        require(
            volume > area.get() * tol / 8.,
            "Unresolved revolution volume.",
        )?;
        Ok(Self {
            shape: Shape::Revolution {
                center: pose.origin,
                profile,
            },
            bounds,
            area: area.get(),
            volume,
        })
    }
}
fn is_xy_orthogonal(p: &[V3]) -> bool {
    (0..p.len()).all(|i| {
        let d = p[(i + 1) % p.len()] - p[i];
        d.x == 0. || d.y == 0.
    })
}
fn orthogonal_prism(shell: &Boundary, n: usize) -> Result<Option<Vec<Bounds>>> {
    let p = &shell.vertices()[..n];
    if !is_xy_orthogonal(p) {
        return Ok(None);
    }
    if n == 4 {
        return Ok(Some(vec![shell.bounds()]));
    }
    let mut ys: Vec<_> = p.iter().map(|q| q.y).collect();
    ys.sort_unstable_by(f64::total_cmp);
    ys.dedup();
    let mut out = Vec::new();
    for pair in ys.windows(2) {
        let mut xs = Vec::new();
        for i in 0..n {
            let a = p[i];
            let b = p[(i + 1) % n];
            if a.y.min(b.y) <= pair[0] && a.y.max(b.y) >= pair[1] {
                xs.push(a.x);
            }
        }
        xs.sort_unstable_by(f64::total_cmp);
        require(xs.len() % 2 == 0, "Invalid orthogonal section.")?;
        for x in xs.as_chunks::<2>().0 {
            if out.len() >= 100_000 {
                return Ok(None);
            }
            out.push(Bounds {
                lo: V3::new(x[0], pair[0], shell.bounds().lo.z),
                hi: V3::new(x[1], pair[1], shell.bounds().hi.z),
            });
        }
    }
    shell.check_volume(out.iter().map(|a| a.volume()).sum())?;
    Ok(Some(out))
}
impl Solid {
    pub(crate) fn byte_size(&self) -> usize {
        size_of::<Self>()
            + match &self.shape {
                Shape::Planar { boundary: b, boxes } => {
                    b.byte_size()
                        + boxes
                            .as_ref()
                            .map_or(0, |v| v.capacity() * size_of::<Bounds>())
                }
                Shape::Revolution { profile, .. } => profile.capacity() * size_of::<V2>(),
                Shape::Rounded { .. } | Shape::Bored { .. } => 0,
                Shape::Shells(parts) => {
                    parts.capacity() * size_of::<(Solid, bool)>()
                        + parts
                            .iter()
                            .map(|(s, _)| s.byte_size() - size_of::<Solid>())
                            .sum::<usize>()
                }
                Shape::Rolling(m) => {
                    size_of::<crate::blend::Rolling>()
                        + m.core.byte_size()
                        + m.corners.capacity() * size_of::<[V3; 3]>()
                }
                Shape::Isoline(m) => m.bytes(),
                Shape::Mantle(m) => m.bytes(),
                Shape::Flow(f) => f.bytes(),
                Shape::Orbit(s) => s.bytes(),
                Shape::Oculus(o) => o.bytes(),
                Shape::Lamina(m) => m.bytes(),
                Shape::Strata(v) => v.bytes(),
                Shape::Located { local, .. } => local.byte_size(),
                Shape::Lathe(v) => v.bytes(),
                Shape::Ports(v) => v.bytes(),
                Shape::Crossing(_) => size_of::<crate::crossing::Crossing>(),
            }
    }
}

/// Opening coordinates are measured from the wall's local -X end and base.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Opening {
    pub start: f64,
    pub sill: f64,
    pub width: f64,
    pub height: f64,
}

impl Solid {
    /// Construct in the member's local coordinate system before placement.
    /// Only quarter-turn rotations preserve eligibility for orthogonal CSG.
    fn placed_partition(
        stock: &[Bounds],
        voids: &[Bounds],
        pose: Placement,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        pose.check()?;
        let (local, boxes) = ortho::construct(stock, voids, Boolean::Difference, cancel)?;
        let mut b = Builder::with_capacity(local.vertices().len(), local.faces().len());
        b.vertices
            .extend(local.vertices().iter().map(|&p| pose.apply(p)));
        for f in local.faces() {
            b.face(local.loop_of(f));
        }
        let world = b.finish()?;
        world.check_volume(local.volume() * pose.scale.powi(3))?;
        let (s, c) = pose.rotation();
        let aligned = if s == 0. || c == 0. {
            Some(
                boxes
                    .iter()
                    .map(|b| {
                        let a = pose.apply(b.lo);
                        let z = pose.apply(b.hi);
                        Bounds {
                            lo: a.min(z),
                            hi: a.max(z),
                        }
                    })
                    .collect(),
            )
        } else {
            None
        };
        Ok(planar(world, aligned))
    }
    pub fn wall(
        size: V3,
        openings: &[Opening],
        pose: Placement,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        if openings.is_empty() {
            return Self::block(size, pose);
        }
        pose.check()?;
        let tol = tolerance(pose.origin.max_abs() + size.max_abs() * pose.scale) / pose.scale;
        check_dimensions(size, tol)?;
        require(openings.len() <= 64, "A wall supports up to 64 openings.")?;
        let (x, y) = (size.x * 0.5, size.y * 0.5);
        let full = Bounds {
            lo: V3::new(-x, -y, 0.),
            hi: V3::new(x, y, size.z),
        };
        let mut voids = Vec::<Bounds>::with_capacity(openings.len());
        let mut net = size.x * size.z;
        for &o in openings {
            require(
                o.start > tol
                    && o.width > tol
                    && o.height > tol
                    && (o.sill == 0. || o.sill > tol)
                    && o.start + o.width < size.x - tol
                    && o.sill + o.height < size.z - tol,
                "Openings need positive size and clearance from both ends and the top of the wall.",
            )?;
            let a = V3::new(o.start - x, -y, o.sill);
            let b = V3::new(o.start + o.width - x, y, o.sill + o.height);
            for v in &voids {
                require(
                    b.x < v.lo.x - tol
                        || a.x > v.hi.x + tol
                        || b.z < v.lo.z - tol
                        || a.z > v.hi.z + tol,
                    "Wall openings must not overlap or touch.",
                )?;
            }
            voids.push(Bounds { lo: a, hi: b });
            net -= o.width * o.height;
        }
        let result = Self::placed_partition(&[full], &voids, pose, cancel)?;
        if let Some(boundary) = result.planar() {
            boundary.check_volume(net * size.y * pose.scale.powi(3))?;
        }
        Ok(result)
    }

    /// Ideal, symmetric sharp-corner I-section. Length along local X.
    pub fn girder(
        size: V3,
        web: f64,
        flange: f64,
        pose: Placement,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        check_dimensions(size, ABS_TOL)?;
        require(
            web > ABS_TOL
                && web < size.y - ABS_TOL
                && flange > ABS_TOL
                && 2. * flange < size.z - ABS_TOL,
            "Web and flange dimensions must leave an open I-section.",
        )?;
        let slab = |width: f64, z0: f64, z1: f64| Bounds {
            lo: V3::new(-size.x * 0.5, -width * 0.5, z0),
            hi: V3::new(size.x * 0.5, width * 0.5, z1),
        };
        let stock = [
            slab(size.y, 0., flange),
            slab(web, flange, size.z - flange),
            slab(size.y, size.z - flange, size.z),
        ];
        Self::placed_partition(&stock, &[], pose, cancel)
    }
}

impl Solid {
    /// Stepped cornice with a planar cove bevel. The profile lies in YZ.
    /// The back is local +Y. A cyclic permutation preserves orientation.
    pub fn crown(size: V3, pose: Placement) -> Result<Self> {
        pose.check()?;
        check_dimensions(size, ABS_TOL)?;
        let (d, h) = (size.y, size.z);
        let step = |inset: f64, z: f64| V2::new((0.5 - inset) * d, z * h);
        let path = vec![
            step(0., 0.),
            step(0., 1.),
            step(1., 1.),
            step(1., 0.82),
            step(0.87, 0.82),
            step(0.87, 0.7),
            step(0.73, 0.7),
            step(0.33, 0.33),
            step(0.33, 0.22),
            step(0.2, 0.22),
            step(0.2, 0.),
        ];
        Self::section_prism(path, size.x, pose)
    }

    /// A pitched panel has a constant vertical build-up. Local X follows
    /// the ridge, Y is the horizontal run and Z the vertical rise. It has
    /// two vertical eave cuts and a continuous, mitred ridge on a gable.
    pub fn pitched(size: V3, thickness: f64, gable: bool, pose: Placement) -> Result<Self> {
        pose.check()?;
        let tol =
            tolerance(pose.origin.max_abs() + 2. * pose.scale * (size.max_abs() + thickness.abs()))
                / pose.scale;
        check_dimensions(size, tol.max(ABS_TOL))?;
        require(
            valid(thickness) && thickness > tol.max(ABS_TOL) && valid(size.z + thickness),
            "Roof build-up must be a resolved positive vertical thickness.",
        )?;
        let d = size.y * 0.5;
        let h = size.z;
        let t = thickness;
        let yz = if gable {
            vec![
                V2::new(-d, 0.),
                V2::new(0., h),
                V2::new(d, 0.),
                V2::new(d, t),
                V2::new(0., h + t),
                V2::new(-d, t),
            ]
        } else {
            vec![
                V2::new(-d, 0.),
                V2::new(d, h),
                V2::new(d, h + t),
                V2::new(-d, t),
            ]
        };
        let result = Self::section_prism(yz, size.x, pose)?;
        // Cavalieri's principle, every vertical fibre has the same length.
        result
            .planar()
            .ok_or(Error::new("Roof is not planar."))?
            .check_volume(size.x * size.y * thickness * pose.scale.powi(3))?;
        Ok(result)
    }

    pub fn gable_end(size: V3, pose: Placement) -> Result<Self> {
        pose.check()?;
        check_dimensions(size, ABS_TOL)?;
        let d = size.y * 0.5;
        Self::section_prism(
            vec![V2::new(-d, 0.), V2::new(d, 0.), V2::new(0., size.z)],
            size.x,
            pose,
        )
    }

    /// Arbor. The planting envelope is a true solid of revolution with a
    /// cylindrical trunk and conical crown sections. No leaf or illustration
    /// participates in volume, bounds, clearance or topology.
    pub fn planting(size: V3, shrub: bool, pose: Placement) -> Result<Self> {
        check_dimensions(size, ABS_TOL)?;
        require(
            size.x == size.y,
            "Planting envelopes need one circular spread.",
        )?;
        let r = 0.5 * size.x;
        let z = size.z;
        let (neck, stem) = if shrub { (0.05, 0.13) } else { (0.38, 0.067) };
        let profile = [
            (0., 0.),
            (stem, 0.),
            (stem, neck),
            (0.54, neck + 0.02),
            (0.87, neck + 0.12),
            (1., neck + (1. - neck) * 0.43),
            (0.904, 0.805),
            (0.62, 0.934),
            (0.24, 1.),
            (0., 1.),
        ]
        .map(|(x, y)| V2::new(x * r, y * z));
        Self::revolve(Vec::from(profile), pose)
    }

    /// The YZ section is a validated simple polygon. A cyclic permutation
    /// preserves face orientation, so the transformed extrusion has no
    /// additional intersection or manifold cases.
    fn section_prism(path: Vec<V2>, length: f64, pose: Placement) -> Result<Self> {
        let span = path.iter().map(|p| p.max_abs()).fold(length, f64::max);
        let tol = tolerance(pose.origin.max_abs() + pose.scale * 2. * span) / pose.scale;
        require(
            length > tol,
            "Section length is below resolution at its placement.",
        )?;
        Profile::checked(path.clone(), tol)?;
        let s = Self::extrude(path, length, Placement::default())?;
        let local = s.planar().ok_or(Error::new("Invalid section profile."))?;
        let mut b = Builder::with_capacity(local.vertices().len(), local.faces().len());
        b.vertices.extend(
            local
                .vertices()
                .iter()
                .map(|p| pose.apply(V3::new(p.z - length * 0.5, p.x, p.y))),
        );
        for f in local.faces() {
            b.face(local.loop_of(f));
        }
        let world = b.finish()?;
        world.check_volume(local.volume() * pose.scale.powi(3))?;
        Ok(planar(world, None))
    }
}
