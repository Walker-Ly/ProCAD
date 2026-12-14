//! Blend. Tangent cylinders on independently selected parallel prism edges.
//! The setback triangles bound the entire change to the original cross section.
use crate::{
    Error, Result,
    datum::*,
    forge::Solid,
    require,
    rigid::Frame,
    trim::{Arc2, Span, Wall},
};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EdgeBlend {
    pub start: V3,
    pub end: V3,
    pub radius: f64,
}

/// Positive radii vary linearly with distance along the selected edge.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct VariableBlend {
    pub start: V3,
    pub end: V3,
    pub start_radius: f64,
    pub end_radius: f64,
}

/// The radius is a cubic Bernstein polynomial in normalized distance
/// from start to end. The two interior values are controls, not samples.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CubicBlend {
    pub start: V3,
    pub end: V3,
    pub radii: [f64; 4],
}

impl Solid {
    pub fn fillet_cubic(&self, edges: &[CubicBlend], cancel: &AtomicBool) -> Result<Self> {
        require((1..=512).contains(&edges.len()), "Select 1–512 edges.")?;
        let endpoints: Vec<_> = edges
            .iter()
            .map(|e| VariableBlend {
                start: e.start,
                end: e.end,
                start_radius: e.radii[0],
                end_radius: e.radii[3],
            })
            .collect();
        self.flow(&endpoints, 0., Some(edges), cancel)
    }
    /// The endpoints must identify a full edge of the input, in either order.
    pub fn fillet_edges(&self, edges: &[EdgeBlend], cancel: &AtomicBool) -> Result<Self> {
        self.fillet_corners(edges, 0., cancel)
    }

    /// A positive rim closes the top and bottom with tangent quarter
    /// circles and toroidal patches, including at re-entrant corners.
    pub fn fillet_corners(
        &self,
        edges: &[EdgeBlend],
        rim: f64,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        let variable: Vec<_> = edges
            .iter()
            .map(|e| VariableBlend {
                start: e.start,
                end: e.end,
                start_radius: e.radius,
                end_radius: e.radius,
            })
            .collect();
        self.flow(&variable, rim, None, cancel)
    }

    pub fn fillet_variable(&self, edges: &[VariableBlend], cancel: &AtomicBool) -> Result<Self> {
        self.flow(edges, 0., None, cancel)
    }

    fn flow(
        &self,
        edges: &[VariableBlend],
        rim: f64,
        cubic: Option<&[CubicBlend]>,
        cancel: &AtomicBool,
    ) -> Result<Self> {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        require((1..=512).contains(&edges.len()), "Select 1–512 edges.")?;
        let poly = self
            .planar()
            .ok_or(Error::new("A planar prism is required for this blend."))?;
        let tol = self.bounds().tol();
        let vertices = poly.vertices();
        let resolve = |p: V3| -> Result<V3> {
            require(p.valid(), "Invalid blend endpoint.")?;
            let mut candidates = vertices.iter().copied().filter(|v| (*v - p).len() <= tol);
            let point = candidates
                .next()
                .ok_or(Error::new("Blend endpoint is not a vertex."))?;
            require(candidates.next().is_none(), "Ambiguous blend vertex.")?;
            Ok(point)
        };
        let o = resolve(edges[0].start)?;
        let delta = resolve(edges[0].end)? - o;
        let z = delta.unit()?;
        let h = delta.len();
        let (x, y) = crate::lathe::basis(z)?;
        let direct = z == V3::Z;
        let pose = Frame {
            x,
            y,
            z,
            origin: if direct { V3::ZERO } else { o },
        };
        let eps = 32.
            * f64::EPSILON
            * self
                .bounds()
                .lo
                .max_abs()
                .max(self.bounds().hi.max_abs())
                .max(1.);
        let cap = poly
            .faces()
            .iter()
            .find(|f| {
                f.normal.dot(z) < 0.
                    && poly
                        .loop_of(f)
                        .all(|i| (vertices[i as usize] - o).dot(z).abs() <= eps)
            })
            .ok_or(Error::new("Edge requires perpendicular planar end faces."))?;
        let mut base: Vec<_> = poly.loop_of(cap).map(|i| vertices[i as usize]).collect();
        base.reverse();
        let n = base.len();
        require(
            n <= 1024
                && vertices.len() == 2 * n
                && poly.faces().len() == n + 2
                && base
                    .iter()
                    .all(|p| vertices.iter().any(|v| (*v - *p - delta).len() <= eps)),
            "Selected edge must span a straight prism.",
        )?;
        let mut radii = vec![0.; n];
        let mut upper = vec![0.; n];
        require(
            rim == 0. || (valid(rim) && rim > tol && h > 2. * rim + tol),
            "Unresolved end roll.",
        )?;
        let mut inner = cubic.map(|_| [vec![0.; n], vec![0.; n]]);
        for (index, edge) in edges.iter().enumerate() {
            require(
                [edge.start_radius, edge.end_radius]
                    .iter()
                    .all(|&r| valid(r) && r > tol),
                "Invalid fillet radius.",
            )?;
            let (a, b) = (resolve(edge.start)?, resolve(edge.end)?);
            let forward = (b - a).dot(z) > 0.;
            let (a, b) = if forward { (a, b) } else { (b, a) };
            let i = base
                .iter()
                .position(|&p| p == a)
                .ok_or(Error::new("Blend edges must be parallel."))?;
            require(
                (b - a - delta).len() <= eps && radii[i] == 0.,
                "Repeated or incompatible blend edge.",
            )?;
            if let (Some(law), Some(controls)) = (cubic, &mut inner) {
                let mut rr = law[index].radii;
                require(
                    rr.iter().all(|&r| valid(r) && r > tol),
                    "Every radius control must be positive and resolved.",
                )?;
                if !forward {
                    rr.reverse();
                }
                controls[0][i] = rr[1];
                controls[1][i] = rr[2];
            }
            radii[i] = if forward {
                edge.start_radius
            } else {
                edge.end_radius
            };
            upper[i] = if forward {
                edge.end_radius
            } else {
                edge.start_radius
            };
        }
        let pts: Vec<_> = base.iter().map(|&p| pose.local(p).xy()).collect();
        let profile = crate::profile::Profile::checked(pts, tol)?;
        let low = if direct { o.z } else { 0. };
        let (walls, area) = blend_profile(&profile, &radii, low, h, tol, eps, cancel)?;
        if let Some([b, c]) = inner {
            let build = |r: &[f64]| blend_profile(&profile, r, low, h, tol, eps, cancel);
            let envelope: Vec<_> = (0..n)
                .map(|i| radii[i].max(b[i]).max(c[i]).max(upper[i]))
                .collect();
            // The convex-hull property bounds every intermediate setback.
            build(&envelope)?;
            let (last, top) = build(&upper)?;
            let local = Flow::curved(
                [walls, build(&b)?.0, build(&c)?.0, last],
                [area, top],
                tol,
                cancel,
            )?;
            return if direct {
                Ok(local)
            } else {
                local.transformed(pose)
            };
        }
        if upper != radii || rim > 0. {
            let build = |r: &[f64]| blend_profile(&profile, r, low, h, tol, eps, cancel);
            let mut envelope = Vec::new();
            let mut mid = Vec::new();
            for (&a, &b) in radii.iter().zip(&upper) {
                envelope.push(a.max(b));
                mid.push((a + b) / 2.);
            }
            // Each moving arc stays inside its maximum setback triangle.
            // Validate those triangles jointly over the entire parameter domain.
            build(&envelope)?;
            let (end, top) = build(&upper)?;
            let middle = build(&mid)?.1;
            let local = Flow::construct(walls, end, [area, middle, top], rim, tol, cancel)?;
            return if direct {
                Ok(local)
            } else {
                local.transformed(pose)
            };
        }
        let local =
            crate::strata::from_walls(&walls, &[], crate::forge::Boolean::Union, tol, cancel)?;
        require(
            local.shell_count() == 1 && (local.volume() - area * h).abs() <= tol * local.area(),
            "Blend volume or topology mismatch.",
        )?;
        if direct {
            Ok(local)
        } else {
            local.transformed(pose)
        }
    }
}

use crate::{
    boundary::{Boundary, Builder},
    forge::Shape,
};
use std::f64::consts::PI;

/// The exact outer parallel body of an inward offset convex polyhedron.
/// A normal cone at a vertex becomes a spherical triangle, each edge
/// gives a circular cylinder, and each original plane retains a flat patch.
#[derive(Clone, Debug)]
pub(crate) struct Rolling {
    pub core: Boundary,
    pub radius: f64,
    pub corners: Vec<[V3; 3]>,
}
pub(crate) fn solid_angle([a, b, c]: [V3; 3]) -> f64 {
    2. * a
        .dot(b.cross(c))
        .abs()
        .atan2(1. + a.dot(b) + b.dot(c) + c.dot(a))
}
pub(crate) fn angle(a: V3, b: V3) -> f64 {
    a.cross(b).len().atan2(a.dot(b))
}
impl Solid {
    /// Round every edge at a common radius. All original planes must
    /// survive the offset and each vertex must meet exactly three faces.
    pub fn fillet_all(&self, r: f64, cancel: &AtomicBool) -> Result<Self> {
        let poly = self
            .planar()
            .ok_or(Error::new("Rolling fillet requires planar stock."))?;
        let eps = poly.bounds().tol();
        let n = poly.vertices().len();
        require(
            poly.shells() == 1 && n * poly.faces().len() <= 4_000_000 && valid(r) && r > eps,
            "Invalid rolling fillet radius or stock size.",
        )?;
        let mut faces = vec![Vec::new(); n];
        for (i, f) in poly.faces().iter().enumerate() {
            for v in poly.loop_of(f) {
                faces[v as usize].push(i);
            }
        }
        let mut builder = Builder::with_capacity(n, poly.faces().len());
        let mut corners = Vec::with_capacity(n);
        let mut omega = Sum::default();
        for (i, &p) in poly.vertices().iter().enumerate() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let ids: &[usize; 3] = faces[i]
                .as_slice()
                .try_into()
                .map_err(|_| Error::new("A corner must meet three distinct planes."))?;
            let normals = ids.map(|i| poly.faces()[i].normal);
            let [a, b, c] = normals;
            let det = a.dot(b.cross(c));
            require(det.abs() > 1e-8, "Singular rolling-ball corner.")?;
            let offset = (b.cross(c) + c.cross(a) + a.cross(b)) * (-r / det);
            let q = p + offset;
            require(
                q.valid() && normals.iter().all(|&n| ((q - p).dot(n) + r).abs() <= eps),
                "Unresolved inward plane intersection.",
            )?;
            // Strict slack at every non-incident support proves convexity
            // and rules out face loss or an intervening topology event.
            for (k, f) in poly.faces().iter().enumerate() {
                if ids.contains(&k) {
                    continue;
                }
                let anchor = poly.vertices()[poly.half_edges()[f.first as usize].start as usize];
                require(
                    (anchor - p).dot(f.normal) > eps && (anchor - q).dot(f.normal) > r + eps,
                    "Nonconvex stock or radius reaches another face.",
                )?;
            }
            builder.vertices.push(q);
            corners.push(normals);
            omega.add(solid_angle(normals));
        }
        require(
            (omega.get() - 4. * PI).abs() < 1e-8,
            "Vertex normal cones do not close.",
        )?;
        for f in poly.faces() {
            builder.face(poly.loop_of(f));
        }
        let core = builder.finish()?;
        for (a, b) in poly.faces().iter().zip(core.faces()) {
            require(
                (a.normal - b.normal).len() <= 1e-8,
                "Rolling fillet inverts a support.",
            )?;
        }
        // Use the reconstructed core normals consistently at every seam.
        for (ids, corner) in faces.iter().zip(&mut corners) {
            for j in 0..3 {
                corner[j] = core.faces()[ids[j]].normal;
            }
        }
        let mut cylindrical = Sum::default();
        for (i, e) in core.half_edges().iter().enumerate() {
            if i > e.twin as usize {
                continue;
            }
            let t = core.half_edges()[e.twin as usize];
            let (a, b) = (
                core.faces()[e.face as usize].normal,
                core.faces()[t.face as usize].normal,
            );
            let length =
                (core.vertices()[e.start as usize] - core.vertices()[t.start as usize]).len();
            let theta = angle(a, b);
            require(
                theta * r > eps && length > eps,
                "Unresolved rolling fillet strip.",
            )?;
            cylindrical.add(length * theta * r);
        }
        let barrel = cylindrical.get();
        let sphere = 4. * PI * r * r;
        let area = core.area() + barrel + sphere;
        let volume = core.volume() + r * (core.area() + barrel / 2. + sphere / 3.);
        let extent = V3::new(r, r, r);
        let bounds = Bounds::of(&[core.bounds().lo - extent, core.bounds().hi + extent])?;
        require(
            volume < self.volume() && area < self.area() && volume > eps * area / 8.,
            "Fillet is not resolved at this scale.",
        )?;
        Ok(Self {
            bounds,
            volume,
            area,
            shape: Shape::Rolling(Box::new(Rolling {
                core,
                radius: r,
                corners,
            })),
        })
    }
}

pub(crate) fn blend_profile(
    profile: &crate::profile::Profile,
    radii: &[f64],
    low: f64,
    h: f64,
    tol: f64,
    eps: f64,
    cancel: &AtomicBool,
) -> Result<(Vec<Wall>, f64)> {
    let p = profile.points();
    let n = p.len();
    let mut starts = p.to_vec();
    let mut ends = p.to_vec();
    let mut curves = vec![Vec::new(); n];
    let mut area = profile.area();
    for i in 0..n {
        let r = radii[i];
        if r == 0. {
            continue;
        }
        let incoming = (p[i] - p[(i + n - 1) % n]).unit()?;
        let outgoing = (p[(i + 1) % n] - p[i]).unit()?;
        let cross = incoming.cross(outgoing);
        let dot = incoming.dot(outgoing);
        let sign = cross.signum();
        let theta = cross.abs().atan2(dot);
        let d = r * (theta * 0.5).tan();
        require(d > tol && d.is_finite(), "Fillet setback below resolution.")?;
        area -= sign * r * (d - r * theta * 0.5);
        let a = p[i] - incoming * d;
        let b = p[i] + outgoing * d;
        starts[i] = a;
        ends[i] = b;
        let center = a + incoming.perp() * (sign * r);
        require(
            center.valid() && (center - b - outgoing.perp() * (sign * r)).len() <= tol,
            "Ill-conditioned tangent construction.",
        )?;
        let arc = Some(Arc2 {
            center,
            radius: r,
            ccw: sign > 0.,
        });
        let mut stops = vec![(0., a), (theta, b)];
        for u in [
            V2::new(1., 0.),
            V2::new(0., 1.),
            V2::new(-1., 0.),
            V2::new(0., -1.),
        ] {
            let angle = ((a - center).cross(u) * sign).atan2((a - center).dot(u));
            let q = center + u * r;
            if angle > 0. && angle < theta && (a - q).len() > eps && (b - q).len() > eps {
                stops.push((angle, q));
            }
        }
        stops.sort_by(|a, b| a.0.total_cmp(&b.0));
        for w in stops.windows(2) {
            curves[i].push(Span {
                a: w[0].1,
                b: w[1].1,
                arc,
            });
        }
    }
    let mut walls = Vec::new();

    for i in 0..n {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let j = (i + 1) % n;
        require(
            (starts[j] - ends[i]).dot((p[j] - p[i]).unit()?) > tol,
            "Fillets consume a shared edge.",
        )?;
        // No other edge or corner modification may enter the setback.
        if radii[i] > 0. {
            for k in 0..n {
                if k == i || (k + 1) % n == i {
                    continue;
                }
                require(
                    !segments_touch(starts[i], ends[i], p[k], p[(k + 1) % n], tol),
                    "Blend reaches a nonincident edge.",
                )?;
                if radii[k] > 0. {
                    require(
                        !segments_touch(starts[i], ends[i], starts[k], ends[k], tol),
                        "Overlapping fillet setbacks.",
                    )?;
                }
            }
        }
        for edge in curves[i]
            .iter()
            .copied()
            .chain([Span::line(ends[i], starts[j])])
        {
            walls.push(Wall {
                edge,
                low,
                high: low + h,
            });
        }
    }

    Ok((walls, area))
}

/// Each conical strip is ruled between two corresponding circular arcs.
/// A constant section can additionally have top and bottom tangent rolls.
#[derive(Clone, Debug)]
pub(crate) struct Flow {
    pub pairs: Vec<[Span; 2]>,
    pub cubic: Vec<CubicStrip>,
    pub caps: [f64; 2],
    pub sides: Vec<[f64; 2]>,
    pub low: f64,
    pub high: f64,
    pub rim: f64,
}
impl Flow {
    pub fn bytes(&self) -> usize {
        size_of::<Self>()
            + self.cubic.capacity() * size_of::<CubicStrip>()
            + self.pairs.capacity() * size_of::<[Span; 2]>()
            + self.sides.capacity() * size_of::<[f64; 2]>()
    }
    fn construct(
        start: Vec<Wall>,
        end: Vec<Wall>,
        areas: [f64; 3],
        rim: f64,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<Solid> {
        require(
            start.len() == end.len() && start.len() <= 2048,
            "Inconsistent blend correspondence.",
        )?;
        let low = start[0].low;
        let high = start[0].high;
        let h = high - low;
        let mut pairs = Vec::new();
        let mut sides = Vec::new();
        let mut surface = Sum::default();
        let mut perimeter = Sum::default();
        let mut bounds = Bounds::point(start[0].edge.a.at(low));
        let mut turn = Sum::default();
        for (l, u) in start.iter().zip(&end) {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let (a, b) = (l.edge, u.edge);
            let (s, t) = (a.length(), b.length());
            let strip = if a.arc.is_some() && b.arc.is_some() {
                require(
                    (a.angle() - b.angle()).abs() < 1e-9,
                    "Mismatched variable fillet arcs.",
                )?;
                // r(z) is affine. Integrate the normal component of generator
                // slope around the arc with successive Simpson refinements.
                let mut previous = 0.;
                let mut result = None;
                for power in 2..=13 {
                    let count = 1usize << power;
                    let mut integral = Sum::default();
                    for i in 0..=count {
                        let t = i as f64 / count as f64;
                        let point = a.point(t);
                        let normal = -a.tangent(point).perp().unit()?;
                        let slope = normal.dot(b.point(t) - point);
                        let weight = if i == 0 || i == count {
                            1.
                        } else if i % 2 == 0 {
                            2.
                        } else {
                            4.
                        };
                        integral.add(weight * h.hypot(slope));
                    }
                    let value = integral.get() / (3. * count as f64);
                    if (value - previous).abs() < 1e-11 * value {
                        result = Some(value);
                        break;
                    }
                    previous = value;
                }
                result.ok_or(Error::new("Variable blend area failed to converge."))?
            } else {
                require(
                    a.arc.is_none() && b.arc.is_none() && a.same_support(b),
                    "Twisted side in variable fillet.",
                )?;
                h
            };
            let barrel = (s + t) * 0.5 * (strip - 2. * rim);
            let roll = rim * ((s - rim * a.angle()) * PI * 0.5 + rim * a.angle());
            require(barrel > tol * tol && roll >= 0., "Collapsed fillet strip.")?;
            surface.add(barrel + 2. * roll);
            sides.push([barrel, roll]);
            turn.add(a.angle());
            perimeter.add(s);
            pairs.push([a, b]);
            bounds.include(a.a.at(low));
            bounds.include(b.a.at(high));
        }
        require(
            bounds.lo.valid() && bounds.hi.valid(),
            "Blend outside coordinate range.",
        )?;
        let p = perimeter.get();
        if rim > 0. {
            require(
                (turn.get() - 2. * PI).abs() < 1e-8,
                "Round every profile corner before rolling the ends.",
            )?;
            for (i, w) in start.iter().enumerate() {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                let a = w.edge;
                let prev = start[(i + start.len() - 1) % start.len()].edge;
                require(
                    (a.tangent(a.a).unit()? - prev.tangent(a.a).unit()?).len() < 1e-9,
                    "A tangent end roll needs a smooth profile.",
                )?;
                if let Some(c) = a.arc {
                    require(c.radius > rim + tol, "End roll consumes a corner radius.")?;
                }
                // Every trace is monotone inside its quadrant. Disjoint
                // expanded boxes prove clearance throughout the inward sweep.
                for other in &start[..i] {
                    let b = other.edge;
                    if a.a == b.b || b.a == a.b || a.arc.is_some() && a.arc == b.arc {
                        continue;
                    }
                    let gap = a.a.min(a.b).max(b.a.min(b.b)) - a.a.max(a.b).min(b.a.max(b.b));
                    require(
                        gap.x.max(gap.y) > 2. * rim + tol,
                        "End roll clearance cannot be established.",
                    )?;
                }
            }
        }
        // Simpson is exact for the quadratic section area. The rolled
        // ends integrate A(d) = A - P d + pi d^2 over a quarter circle.
        let cap_loss = p * rim - PI * rim * rim;
        let caps = [areas[0] - cap_loss, areas[2] - cap_loss];
        let area = surface.get() + caps[0] + caps[1];
        let end_loss = p * rim.powi(2) * (1. - PI / 4.) - PI * rim.powi(3) * (5. / 3. - PI / 2.);
        let volume = h * (areas[0] + 4. * areas[1] + areas[2]) / 6. - 2. * end_loss;
        require(
            caps.iter().all(|&x| x > tol * tol)
                && volume > area * tol / 8.
                && area.is_finite()
                && volume.is_finite(),
            "Invalid swept fillet measures.",
        )?;
        Ok(Solid {
            shape: Shape::Flow(Box::new(Self {
                pairs,
                cubic: Vec::new(),
                caps,
                sides,
                low,
                high,
                rim,
            })),
            bounds,
            volume,
            area,
        })
    }
}

#[derive(Clone, Debug)]
pub(crate) struct CubicStrip {
    pub net: [Span; 4],
    pub rail_length: f64,
}
fn bernstein(p: [V2; 4], t: f64) -> (V2, V2) {
    let u = 1. - t;
    let blend = |a: V2, b: V2| a * u + b * t;
    let [a, b, c] = [blend(p[0], p[1]), blend(p[1], p[2]), blend(p[2], p[3])];
    let (d, e) = (blend(a, b), blend(b, c));
    (blend(d, e), (e - d) * 3.)
}
impl CubicStrip {
    pub fn point(&self, theta: f64, t: f64) -> (V2, V2) {
        bernstein(self.net.map(|s| s.point(theta)), t)
    }
    pub fn section(&self, t: f64) -> Span {
        let arc = self.net[0].arc.map(|a| {
            let controls = self.net.map(|e| e.arc.unwrap());
            Arc2 {
                center: bernstein(controls.map(|c| c.center), t).0,
                radius: bernstein(controls.map(|c| V2::new(c.radius, 0.)), t).0.x,
                ccw: a.ccw,
            }
        });
        Span {
            a: self.point(0., t).0,
            b: self.point(1., t).0,
            arc,
        }
    }
    // The second derivative of a cubic lies in the convex hull of
    // its two second differences times six. Linear chord error <= M/8.
    pub fn axial_error(&self) -> f64 {
        let second = |p: [V2; 4]| {
            p.windows(3)
                .map(|v| (v[0] - v[1] * 2. + v[2]).len())
                .fold(0., f64::max)
        };
        let bound = if self.net[0].arc.is_some() {
            let c = self.net.map(|s| s.arc.unwrap());
            second(c.map(|p| p.center)) + second(c.map(|p| V2::new(p.radius, 0.)))
        } else {
            second(self.net.map(|e| e.a)).max(second(self.net.map(|e| e.b)))
        };
        0.75 * bound
    }
}
impl Flow {
    fn curved(
        walls: [Vec<Wall>; 4],
        caps: [f64; 2],
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<Solid> {
        use crate::spline::lamina::{Budget, integrate};
        let count = walls[0].len();
        require(
            count <= 2048 && walls.iter().all(|row| row.len() == count),
            "Inconsistent blend subdivisions.",
        )?;
        let low = walls[0][0].low;
        let high = walls[0][0].high;
        let h = high - low;
        let origin = walls[0][0].edge.a;
        let mut bounds = Bounds::point(origin.at(low));
        let mut cubic = Vec::with_capacity(count);
        let mut pairs = Vec::with_capacity(count);
        let mut sides = Vec::with_capacity(count);
        let mut budget = Budget {
            remaining: 2_000_000,
            cancel,
        };
        let mut volume = Sum::default();
        let mut area = Sum::default();
        for i in 0..count {
            let net = std::array::from_fn(|j| walls[j][i].edge);
            let first = net[0];
            for s in net {
                require(
                    s.arc.is_some() == first.arc.is_some()
                        && (s.angle() - first.angle()).abs() < 1e-9
                        && (s.tangent(s.a).unit()? - first.tangent(first.a).unit()?).len() < 1e-9,
                    "Unstable cubic blend correspondence.",
                )?;
                bounds.include(s.a.at(low));
                bounds.include(s.a.at(high));
            }
            let mut patch = CubicStrip {
                net,
                rail_length: 0.,
            };
            // The signed section integral is degree six in t. For a given
            // section, only the normal component of axial motion adds area.
            let [v, a, length] = integrate(&mut budget, 0., 1., 0, &|t, budget| {
                let e = patch.section(t);
                let factor = if e.arc.is_none() {
                    h
                } else {
                    integrate(budget, 0., 1., 0, &|s, _| {
                        let (p, d) = patch.point(s, t);
                        let normal = -e.tangent(p).perp().unit()?;
                        Ok([h.hypot(normal.dot(d))])
                    })?[0]
                };
                Ok([
                    e.integral(origin) * h,
                    e.length() * factor,
                    h.hypot(patch.point(0., t).1.len()),
                ])
            })?;
            require(
                a > tol * tol && length > tol,
                "Unresolved cubic blend face.",
            )?;
            patch.rail_length = length;
            volume.add(v);
            area.add(a);
            sides.push([a, 0.]);
            pairs.push([net[0], net[3]]);
            cubic.push(patch);
        }
        let volume = volume.get();
        let area = area.get() + caps[0] + caps[1];
        require(
            bounds.lo.valid()
                && bounds.hi.valid()
                && area.is_finite()
                && volume.is_finite()
                && volume > area * tol / 8.
                && volume <= bounds.volume() + tol * area,
            "Invalid cubic blend measures.",
        )?;
        Ok(Solid {
            bounds,
            volume,
            area,
            shape: Shape::Flow(Box::new(Self {
                low,
                high,
                pairs,
                cubic,
                caps,
                sides,
                rim: 0.,
            })),
        })
    }
}
