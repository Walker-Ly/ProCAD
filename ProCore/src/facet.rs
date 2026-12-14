//! Facet. Render caches are derivatives. IDs refer to actual trimmed faces,
//! edges and vertices, never to interior triangulation diagonals.
use crate::{
    Result,
    datum::*,
    forge::{Shape, Solid},
    require,
};
use std::f64::consts::{FRAC_PI_2, PI, TAU};
use std::sync::atomic::{AtomicBool, Ordering};
fn check_cancel(cancel: &AtomicBool) -> Result<()> {
    require(!cancel.load(Ordering::Relaxed), "Canceled.")
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Vertex {
    pub position: [f32; 3],
    pub normal: [f32; 3],
    pub face: u32,
}
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Guide {
    pub position: [f32; 3],
    pub edge: u32,
}
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct FaceInfo {
    pub normal: V3,
    pub area: f64,
}
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct EdgeInfo {
    pub a: V3,
    pub b: V3,
    pub length: f64,
}
#[derive(Debug)]
pub struct Mesh {
    pub origin: V3,
    pub vertices: Vec<Vertex>,
    pub indices: Vec<u32>,
    pub lines: Vec<Guide>,
    pub corners: Vec<V3>,
    pub edges: Vec<EdgeInfo>,
    pub faces: Vec<FaceInfo>,
}
const TRIANGLE_LIMIT: usize = 500_000;
fn array(v: V3) -> [f32; 3] {
    [v.x as f32, v.y as f32, v.z as f32]
}
fn vector(a: [f32; 3]) -> V3 {
    V3::new(a[0] as f64, a[1] as f64, a[2] as f64)
}
fn circle_count(radius: f64, tol: f64) -> Result<usize> {
    require(
        tol > 0. && valid(tol),
        "Chord tolerance must be finite and positive.",
    )?;
    // r*(1-cos(pi/n)) <= tol. The half-angle formula avoids cancellation.
    let n = PI / (2. * (0.5 * tol / radius).min(1.).sqrt().asin());
    require(n <= 8192., "Tessellation exceeds 8192 segments per circle.")?;
    Ok((n.ceil() as usize).max(12).next_multiple_of(4))
}
fn polar(i: usize, n: usize) -> V2 {
    match (i % n) * 4 {
        0 => V2::new(1., 0.),
        k if k == n => V2::new(0., 1.),
        k if k == 2 * n => V2::new(-1., 0.),
        k if k == 3 * n => V2::new(0., -1.),
        _ => {
            let (s, c) = (TAU * (i % n) as f64 / n as f64).sin_cos();
            V2::new(c, s)
        }
    }
}
impl Mesh {
    pub fn build(s: &Solid, tolerance: f64) -> Result<Self> {
        Self::build_cancellable(s, tolerance, &AtomicBool::new(false))
    }
    pub fn build_cancellable(s: &Solid, tolerance: f64, cancel: &AtomicBool) -> Result<Self> {
        check_cancel(cancel)?;
        require(
            tolerance > 0. && valid(tolerance),
            "Invalid tessellation tolerance.",
        )?;
        let mut m = Mesh {
            origin: s.bounds().center(),
            vertices: Vec::new(),
            indices: Vec::new(),
            lines: Vec::new(),
            corners: Vec::new(),
            edges: Vec::new(),
            faces: Vec::new(),
        };
        match &s.shape {
            Shape::Isoline(model) => m.isoline(model, tolerance, cancel)?,
            Shape::Mantle(mantle) => m.mantle(mantle, tolerance, cancel)?,
            Shape::Flow(q) => m.flow(q, tolerance, cancel)?,
            Shape::Orbit(q) => m.orbit(q, tolerance, cancel)?,
            Shape::Oculus(o) => m.oculus(o, tolerance, cancel)?,
            Shape::Rolling(roll) => m.rolling(roll, tolerance, cancel)?,
            Shape::Lamina(sheet) => m.lamina(sheet, tolerance, cancel)?,
            Shape::Shells(parts) => {
                for (part, inward) in parts {
                    let mut child = Self::build_cancellable(part, tolerance, cancel)?;
                    require(
                        m.indices.len() + child.indices.len() <= TRIANGLE_LIMIT * 3,
                        "Compound exceeds display triangle budget.",
                    )?;
                    let base = m.vertices.len() as u32;
                    let face = m.faces.len() as u32;
                    let edge = m.edges.len() as u32;
                    let shift = child.origin - m.origin;
                    for v in &mut child.vertices {
                        v.face += face;
                        v.position = array(shift + vector(v.position));
                        if *inward {
                            v.normal = v.normal.map(|x| -x);
                        }
                    }
                    for line in &mut child.lines {
                        line.edge += edge;
                        line.position = array(shift + vector(line.position));
                    }
                    if *inward {
                        for f in &mut child.faces {
                            f.normal = -f.normal;
                        }
                        for t in child.indices.chunks_exact_mut(3) {
                            t.swap(1, 2);
                        }
                    }
                    m.indices
                        .extend(child.indices.into_iter().map(|i| base + i));
                    m.vertices.append(&mut child.vertices);
                    m.lines.append(&mut child.lines);
                    m.corners.append(&mut child.corners);
                    m.edges.append(&mut child.edges);
                    m.faces.append(&mut child.faces);
                }
            }
            Shape::Located { local, pose } => {
                m = Self::build_cancellable(local, tolerance, cancel)?;
                m.origin = pose.point(m.origin);
                for v in &mut m.vertices {
                    v.position = array(pose.normal(vector(v.position)));
                    v.normal = array(pose.normal(vector(v.normal)));
                }
                for g in &mut m.lines {
                    g.position = array(pose.normal(vector(g.position)));
                }
                for p in &mut m.corners {
                    *p = pose.point(*p);
                }
                for e in &mut m.edges {
                    e.a = pose.point(e.a);
                    e.b = pose.point(e.b);
                }
                for f in &mut m.faces {
                    f.normal = pose.normal(f.normal);
                }
            }
            Shape::Ports(p) => m.ports(p, tolerance, s.bounds().tol())?,
            Shape::Crossing(c) => m.crossing(c, tolerance)?,
            Shape::Strata(v) => m.strata(v, tolerance, s.bounds().tol())?,
            Shape::Planar { boundary: b, .. } => {
                let mut quantized = std::collections::HashSet::with_capacity(b.vertices().len());
                for &p in b.vertices() {
                    let bits = array(p - m.origin).map(|f| if f == 0. { 0 } else { f.to_bits() });
                    require(
                        quantized.insert(bits),
                        "Distinct boundary vertices collapse at display precision.",
                    )?;
                }
                m.vertices.reserve(b.half_edges().len());
                m.indices
                    .reserve(b.half_edges().len() * 3 - b.faces().len() * 6);
                let surface_ids = m.surface_ids(b);
                for (f, &face) in b.faces().iter().zip(&surface_ids) {
                    let base = m.vertices.len() as u32;
                    for i in b.loop_of(f) {
                        m.vertex(b.vertices()[i as usize], f.normal, face);
                    }
                    if f.count == 4 {
                        // Quads from Forge are convex except four-corner end caps.
                        let ps: [V3; 4] = std::array::from_fn(|i| {
                            b.vertices()[b.half_edges()[f.first as usize + i].start as usize]
                        });
                        if (0..4).all(|i| {
                            (ps[(i + 1) % 4] - ps[i])
                                .cross(ps[(i + 2) % 4] - ps[i])
                                .dot(f.normal)
                                > b.bounds().tol() * (ps[(i + 2) % 4] - ps[i]).len()
                        }) {
                            m.quad(base, base + 1, base + 2, base + 3);
                            continue;
                        }
                    }
                    for t in b.triangles(f)? {
                        m.indices.extend(t.map(|i| base + i));
                    }
                }
                m.physical_edges(b, &surface_ids)?;
            }
            Shape::Revolution { .. } | Shape::Lathe(_) => {
                let (center, axis, wires) = s.spindle().unwrap();
                let (x, y) = crate::lathe::basis(axis)?;
                let radial = |d: V2| x * d.x + y * d.y;
                let max_r = wires.iter().flatten().map(|p| p.x).fold(0., f64::max);
                for profile in wires {
                    let n = circle_count(max_r, tolerance)?;
                    require(
                        m.indices.len() / 3 + n * profile.len() * 2 <= TRIANGLE_LIMIT,
                        "Revolution tessellation exceeds triangle budget.",
                    )?;
                    let directions: Vec<_> = (0..n).map(|i| polar(i, n)).collect();
                    let position = |p: V2, d: V2| center + radial(d) * p.x + axis * p.y;
                    for (i, &a) in profile.iter().enumerate() {
                        let b = profile[(i + 1) % profile.len()];
                        if a.x > 0. {
                            let start = position(a, directions[0]);
                            let id = m.edge(start, start, TAU * a.x);
                            for j in 0..n {
                                m.line(
                                    position(a, directions[j]),
                                    position(a, directions[(j + 1) % n]),
                                    id,
                                );
                            }
                        } else {
                            m.corners.push(center + axis * a.y);
                        }
                        if a.x == 0. && b.x == 0. {
                            continue;
                        }
                        let normal = -(b - a).perp().unit()?;
                        let face = m.face(
                            if normal.x == 0. {
                                axis * normal.y
                            } else {
                                V3::ZERO
                            },
                            PI * (a.x + b.x) * (b - a).len(),
                        );
                        let base = m.vertices.len() as u32;
                        for &d in &directions {
                            let v = radial(d) * normal.x + axis * normal.y;
                            m.vertex(position(a, d), v, face);
                            m.vertex(position(b, d), v, face);
                        }
                        for j in 0..n {
                            let u = base + 2 * j as u32;
                            let v = base + 2 * ((j + 1) % n) as u32;
                            // d(theta) cross d(profile) is outward for CCW r,z.
                            if a.x > 0. {
                                m.indices.extend_from_slice(&[u, v, v + 1]);
                            }
                            if b.x > 0. {
                                m.indices.extend_from_slice(&[u, v + 1, u + 1]);
                            }
                        }
                    }
                }
            }
            Shape::Bored {
                center,
                radius,
                base,
                top,
            } => m.bore(s.bounds(), *center, *radius, *base, *top, tolerance)?,
            Shape::Rounded {
                pose,
                half,
                height,
                radius,
            } => {
                let r = *radius;
                let h = *height;
                let scale = pose.scale;
                let n = circle_count(r * scale, tolerance)?;
                let k = n / 4;
                let cap = (4. * half.x * half.y - (4. - PI) * r * r) * scale * scale;
                let bottom = m.face(-V3::Z, cap);
                let top = m.face(V3::Z, cap);
                let center0 = m.vertex(pose.origin, -V3::Z, bottom);
                let center1 = m.vertex(pose.apply(V3::Z * h), V3::Z, top);
                let x = half.x - r;
                let y = half.y - r;
                let centers = [
                    V2::new(x, y),
                    V2::new(-x, y),
                    V2::new(-x, -y),
                    V2::new(x, -y),
                ];
                for i in 0..8 {
                    let corner = i / 2;
                    let arc = i % 2 == 0;
                    let steps = if arc { k } else { 1 };
                    let point = |j: usize| {
                        let index = if arc {
                            corner * k + j
                        } else {
                            (corner + 1) * k
                        };
                        let normal = polar(index, n);
                        let c = if arc { corner } else { (corner + j) % 4 };
                        (centers[c] + normal * r, pose.normal(normal.at(0.)))
                    };
                    let (a, normal) = point(0);
                    let b = point(steps).0;
                    let length = scale * if arc { FRAC_PI_2 * r } else { (b - a).len() };
                    let face = m.face(if arc { V3::ZERO } else { normal }, length * h * scale);
                    let pa = pose.apply(a.at(0.));
                    let qa = pose.apply(a.at(h));
                    let pb = pose.apply(b.at(0.));
                    let qb = pose.apply(b.at(h));
                    let e0 = m.edge(pa, pb, length);
                    let e1 = m.edge(qa, qb, length);
                    let vertical = m.edge(pa, qa, h * scale);
                    m.line(pa, qa, vertical);
                    m.corners.extend([pa, qa]);
                    for j in 0..=steps {
                        let (p, v) = point(j);
                        let l = pose.apply(p.at(0.));
                        let u = pose.apply(p.at(h));
                        let t = m.vertex(l, v, face);
                        m.vertex(u, v, face);
                        m.vertex(l, -V3::Z, bottom);
                        m.vertex(u, V3::Z, top);
                        if j == 0 {
                            continue;
                        }
                        m.quad(t - 4, t, t + 1, t - 3);
                        m.indices.extend_from_slice(&[
                            center0,
                            t + 2,
                            t - 2,
                            center1,
                            t - 1,
                            t + 3,
                        ]);
                        let prev = point(j - 1).0;
                        m.line(pose.apply(prev.at(0.)), l, e0);
                        m.line(pose.apply(prev.at(h)), u, e1);
                    }
                }
            }
        }
        check_cancel(cancel)?;
        m.validate(s)?;
        check_cancel(cancel)?;
        Ok(m)
    }
    // Flood only across shared coplanar edges. Coordinate-compressed CSG
    // maintains conforming subfaces internally, but the user measures the
    // connected face and full physical edge, never a partition artifact.
    fn surface_ids(&mut self, b: &crate::boundary::Boundary) -> Vec<u32> {
        let mut ids = vec![u32::MAX; b.faces().len()];
        let mut stack = Vec::new();
        for (i, f) in b.faces().iter().enumerate() {
            if ids[i] != u32::MAX {
                continue;
            }
            let id = self.faces.len() as u32;
            let mut area = Sum::default();
            stack.push(i);
            ids[i] = id;
            while let Some(current) = stack.pop() {
                let face = b.faces()[current];
                area.add(face.area);
                for e in &b.half_edges()[face.first as usize..(face.first + face.count) as usize] {
                    let other = b.half_edges()[e.twin as usize].face as usize;
                    if ids[other] == u32::MAX
                        && (b.faces()[other].normal - f.normal).len2() < ANGLE_TOL * ANGLE_TOL
                    {
                        ids[other] = id;
                        stack.push(other);
                    }
                }
            }
            self.face(f.normal, area.get());
        }
        ids
    }

    fn physical_edges(&mut self, b: &crate::boundary::Boundary, ids: &[u32]) -> Result<()> {
        const NONE: u32 = u32::MAX;
        let mut adjacent = vec![[NONE; 2]; b.vertices().len()];
        let mut degrees = vec![0u32; b.vertices().len()];
        let edges = b.half_edges();
        for e in edges {
            let twin = edges[e.twin as usize];
            if ids[e.face as usize] == ids[twin.face as usize] {
                continue;
            }
            let v = e.start as usize;
            if degrees[v] < 2 {
                adjacent[v][degrees[v] as usize] = twin.start;
            }
            degrees[v] += 1;
        }
        let point = |i: u32| b.vertices()[i as usize];
        for (i, neighbors) in adjacent.iter().enumerate() {
            if degrees[i] == 2 {
                let a = point(neighbors[0]) - b.vertices()[i];
                let c = point(neighbors[1]) - b.vertices()[i];
                if a.dot(c) < 0. && a.cross(c).len() <= b.bounds().tol() * a.len().min(c.len()) {
                    continue;
                }
                degrees[i] = 3; // genuine corner, not a subdivision vertex
            }
            if degrees[i] != 0 {
                self.corners.push(b.vertices()[i]);
            }
        }
        for e in edges {
            let other = edges[e.twin as usize];
            if ids[e.face as usize] == ids[other.face as usize] || degrees[e.start as usize] == 2 {
                continue;
            }
            let mut prev = e.start;
            let mut end = other.start;
            let mut count = 0;
            while degrees[end as usize] == 2 {
                let [x, y] = adjacent[end as usize];
                (prev, end) = (end, if x == prev { y } else { x });
                count += 1;
                require(
                    count < adjacent.len(),
                    "Cyclic subdivision on a straight edge.",
                )?;
            }
            if e.start < end {
                let a = point(e.start);
                let c = point(end);
                let id = self.edge(a, c, (c - a).len());
                self.line(a, c, id);
            }
        }
        Ok(())
    }

    fn bore(
        &mut self,
        bounds: Bounds,
        center: V2,
        radius: f64,
        base: f64,
        top: f64,
        tol: f64,
    ) -> Result<()> {
        let (lo, hi) = (bounds.lo, bounds.hi);
        let rim = [lo.xy(), V2::new(hi.x, lo.y), hi.xy(), V2::new(lo.x, hi.y)];
        let chord = TAU / circle_count(radius, tol)? as f64;
        let disk = PI * radius * radius;
        let cap = (hi.x - lo.x) * (hi.y - lo.y);
        let lower = self.face(-V3::Z, cap - if base == lo.z { disk } else { 0. });
        let upper = self.face(V3::Z, cap - if top == hi.z { disk } else { 0. });
        let inside = self.face(V3::ZERO, TAU * radius * (top - base));
        let blind = if base > lo.z {
            Some((self.face(V3::Z, disk), base, V3::Z))
        } else if top < hi.z {
            Some((self.face(-V3::Z, disk), top, -V3::Z))
        } else {
            None
        };
        let seam = (center + (rim[0] - center).unit()? * radius).at(base);
        let low_ring = self.edge(seam, seam, TAU * radius);
        let high_ring = self.edge(seam.xy().at(top), seam.xy().at(top), TAU * radius);
        // Split each outer side at the exact same ray stations as the
        // annular caps. This avoids unmatched edges along the exterior.
        for i in 0..4 {
            let a = rim[i];
            let b = rim[(i + 1) % 4];
            let side = (b - a).unit()?;
            let normal = (-side.perp()).at(0.);
            let outer = self.face(normal, (b - a).len() * (hi.z - lo.z));
            let la = a.at(lo.z);
            let ua = a.at(hi.z);
            self.corners.extend([la, ua]);
            for (p, q) in [(la, ua), (la, b.at(lo.z)), (ua, b.at(hi.z))] {
                let id = self.edge(p, q, (q - p).len());
                self.line(p, q, id);
            }
            let d0 = (a - center).unit()?;
            let d1 = (b - center).unit()?;
            let angle = d0.cross(d1).atan2(d0.dot(d1));
            require(angle > 0., "Invalid bore orientation.")?;
            let n = (angle / chord).ceil().max(1.) as usize;
            let mut prev = (a, d0);
            for j in 1..=n {
                let (q, v) = if j == n {
                    (b, d1)
                } else {
                    let v = d0.rotated((angle * j as f64 / n as f64).sin_cos());
                    let alpha = (center - a).cross(v) / (b - a).cross(v);
                    require(alpha > 0. && alpha < 1., "Unstable radial cap subdivision.")?;
                    (a + (b - a) * alpha, v)
                };
                let (p, u) = prev;
                let ra = center + u * radius;
                let rb = center + v * radius;
                self.patch(
                    [p.at(lo.z), q.at(lo.z), q.at(hi.z), p.at(hi.z)],
                    normal,
                    outer,
                );
                if base == lo.z {
                    self.patch(
                        [p.at(base), ra.at(base), rb.at(base), q.at(base)],
                        -V3::Z,
                        lower,
                    );
                } else {
                    self.fan(center, p, q, lo.z, -V3::Z, lower);
                }
                if top == hi.z {
                    self.patch([p.at(top), q.at(top), rb.at(top), ra.at(top)], V3::Z, upper);
                } else {
                    self.fan(center, p, q, hi.z, V3::Z, upper);
                }
                if let Some((face, z, n)) = blind {
                    self.fan(center, ra, rb, z, n, face);
                }
                let t = self.vertex(ra.at(base), -u.at(0.), inside);
                self.vertex(ra.at(top), -u.at(0.), inside);
                self.vertex(rb.at(top), -v.at(0.), inside);
                self.vertex(rb.at(base), -v.at(0.), inside);
                self.quad(t, t + 1, t + 2, t + 3);
                self.line(ra.at(base), rb.at(base), low_ring);
                self.line(ra.at(top), rb.at(top), high_ring);
                prev = (q, v);
            }
        }
        Ok(())
    }
    fn patch(&mut self, points: [V3; 4], normal: V3, face: u32) {
        let ids = points.map(|p| self.vertex(p, normal, face));
        self.quad(ids[0], ids[1], ids[2], ids[3]);
    }
    fn fan(&mut self, center: V2, a: V2, b: V2, z: f64, normal: V3, face: u32) {
        let order = if normal.z > 0. {
            [center, a, b]
        } else {
            [center, b, a]
        };
        let ids = order.map(|p| self.vertex(p.at(z), normal, face));
        self.indices.extend(ids);
    }

    fn vertex(&mut self, p: V3, normal: V3, face: u32) -> u32 {
        let id = self.vertices.len() as u32;
        self.vertices.push(Vertex {
            position: array(p - self.origin),
            normal: array(normal),
            face,
        });
        id
    }
    fn quad(&mut self, a: u32, b: u32, c: u32, d: u32) {
        self.indices.extend_from_slice(&[a, b, c, a, c, d]);
    }
    fn face(&mut self, normal: V3, area: f64) -> u32 {
        let id = self.faces.len() as u32;
        self.faces.push(FaceInfo { normal, area });
        id
    }
    fn edge(&mut self, a: V3, b: V3, length: f64) -> u32 {
        let id = self.edges.len() as u32;
        self.edges.push(EdgeInfo { a, b, length });
        id
    }
    fn line(&mut self, a: V3, b: V3, edge: u32) {
        self.lines.extend([a, b].map(|p| Guide {
            position: array(p - self.origin),
            edge,
        }));
    }
    pub fn triangle(&self, i: usize) -> [V3; 3] {
        std::array::from_fn(|j| {
            self.origin + vector(self.vertices[self.indices[i * 3 + j] as usize].position)
        })
    }
    // Cap and side vertices carry distinct normals and face ids. Check their
    // actual f32 positions, with signed zero canonicalized, after all transforms.
    fn check_seams(&self) -> Result<()> {
        let key = |i: u32| {
            self.vertices[i as usize]
                .position
                .map(|x| if x == 0. { 0 } else { x.to_bits() })
        };
        let mut order: Vec<_> = (0..self.vertices.len() as u32).collect();
        order.sort_unstable_by_key(|&i| key(i));
        let mut ids = vec![0u32; order.len()];
        let mut group = 0u32;
        for (k, &v) in order.iter().enumerate() {
            if k > 0 && key(order[k - 1]) != key(v) {
                group += 1;
            }
            ids[v as usize] = group;
        }
        drop(order);
        // Pack a sorted pair of 31-bit indices and one direction bit.
        let mut edges = Vec::with_capacity(self.indices.len());
        for t in self.indices.as_chunks::<3>().0 {
            let [a, b, c] = t.map(|i| ids[i as usize]);
            for (i, j) in [(a, b), (b, c), (c, a)] {
                edges.push(((i.min(j) as u64) << 32) | ((i.max(j) as u64) << 1) | u64::from(i > j));
            }
        }
        edges.sort_unstable();
        let (pairs, tail) = edges.as_chunks::<2>();
        require(
            tail.is_empty() && pairs.iter().all(|&[a, b]| a ^ b == 1),
            "Unpaired or non-manifold display seam.",
        )
    }
    fn validate(&self, s: &Solid) -> Result<()> {
        let mut total = Sum::default();
        for f in &self.faces {
            total.add(f.area);
        }
        require(
            (total.get() - s.area()).abs() <= s.area() * 1e-9,
            "Display face provenance mismatch.",
        )?;
        require(
            !self.indices.is_empty() && self.indices.len() <= 3 * TRIANGLE_LIMIT,
            "Invalid display triangle count.",
        )?;
        for t in self.indices.as_chunks::<3>().0 {
            let v = |i: usize| self.vertices[t[i] as usize];
            let a = vector(v(0).position);
            let cross = (vector(v(1).position) - a).cross(vector(v(2).position) - a);
            let normal = vector(v(0).normal) + vector(v(1).normal) + vector(v(2).normal);
            require(
                cross.dot(normal) > 0.,
                "Detail is too fine for a reliable display mesh. Reduce the model's size range.",
            )?;
        }
        if matches!(
            s.shape,
            Shape::Isoline(_)
                | Shape::Mantle(_)
                | Shape::Flow(_)
                | Shape::Orbit(_)
                | Shape::Oculus(_)
                | Shape::Rolling(_)
                | Shape::Lamina(_)
                | Shape::Shells(_)
                | Shape::Strata(_)
                | Shape::Lathe(_)
                | Shape::Crossing(_)
                | Shape::Ports(_)
                | Shape::Located { .. }
        ) {
            self.check_seams()?;
        }
        Ok(())
    }
    pub fn byte_size(&self) -> usize {
        self.vertices.capacity() * size_of::<Vertex>()
            + self.indices.capacity() * 4
            + self.lines.capacity() * size_of::<Guide>()
            + self.corners.capacity() * size_of::<V3>()
            + self.edges.capacity() * size_of::<EdgeInfo>()
            + self.faces.capacity() * size_of::<FaceInfo>()
    }
}

use crate::trim::{Loop, Span};
fn sample(edge: Span, tol: f64) -> Result<Vec<V2>> {
    let Some(c) = edge.arc else {
        return Ok(vec![edge.a, edge.b]);
    };
    if !c.ccw {
        let mut points = sample(edge.reverse(), tol)?;
        points.reverse();
        return Ok(points);
    }
    let n = (circle_count(c.radius, tol)? as f64 * edge.angle() / TAU)
        .ceil()
        .max(2.) as usize;
    Ok((0..=n).map(|i| edge.point(i as f64 / n as f64)).collect())
}
fn polygon(w: &Loop, tol: f64) -> Result<Vec<V2>> {
    let mut points = Vec::new();
    for &e in &w.edges {
        let mut pts = sample(e, tol)?;
        pts.pop();
        points.extend(pts);
        require(points.len() <= 8192, "Trim polygon sample limit exceeded.")?;
    }
    Ok(points)
}
fn contains(poly: &[V2], p: V2) -> bool {
    let mut prev = *poly.last().unwrap();
    let mut inside = false;
    for &q in poly {
        inside ^= Span::line(prev, q).crosses(p);
        prev = q;
    }
    inside
}
fn visible(a: V2, b: V2, poly: &[V2], tol: f64) -> bool {
    let mut x = *poly.last().unwrap();
    for &y in poly {
        if x != a && y != a && x != b && y != b && segments_touch(a, b, x, y, tol) {
            return false;
        }
        x = y;
    }
    true
}
/// A pair of oppositely directed copies of each bridge cancels from
/// the cap boundary. No bridge is exposed as a geometric edge.
fn bridge_holes(mut outer: Vec<V2>, mut holes: Vec<Vec<V2>>, tol: f64) -> Result<Vec<V2>> {
    let n = outer.len() + holes.iter().map(|p| p.len() + 2).sum::<usize>();
    require(n <= 8192, "Trim cap exceeds the vertex budget.")?;
    let mut budget = 40_000_000usize;
    while let Some(hole) = holes.pop() {
        let (i, &a) = hole
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.x.total_cmp(&b.1.x))
            .unwrap();
        let mut candidates: Vec<_> = (0..outer.len()).collect();
        candidates.sort_by(|&i, &j| (outer[i] - a).len2().total_cmp(&(outer[j] - a).len2()));
        let mut at = None;
        for j in candidates {
            budget = budget
                .checked_sub(n)
                .ok_or(crate::Error::new("Trim bridge work limit reached."))?;
            let b = outer[j];
            let mid = (a + b) * 0.5;
            if outer.iter().filter(|&&v| v == b).count() > 1 {
                continue;
            }
            if visible(a, b, &outer, tol)
                && visible(a, b, &hole, tol)
                && holes.iter().all(|h| visible(a, b, h, tol))
                && contains(&outer, mid)
                && !contains(&hole, mid)
                && holes.iter().all(|h| !contains(h, mid))
            {
                at = Some(j);
                break;
            }
        }
        let j = at.ok_or(crate::Error::new(
            "Cannot connect a trim hole at this display tolerance.",
        ))?;
        let b = outer[j];
        let chain = (0..=hole.len())
            .map(|k| hole[(i + k) % hole.len()])
            .chain([b]);
        outer.splice(j + 1..j + 1, chain);
    }
    Ok(outer)
}

impl Mesh {
    fn strata(&mut self, shape: &crate::strata::Strata, tol: f64, eps: f64) -> Result<()> {
        let mut ids = Vec::with_capacity(shape.walls.len());
        for (w, &root) in shape.walls.iter().zip(&shape.face_roots) {
            let e = w.edge;
            let dir = |p: V2| (-e.tangent(p).perp()).at(0.).unit();
            let normal = if e.arc.is_some() { V3::ZERO } else { dir(e.a)? };
            let area = e.length() * (w.high - w.low);
            let face = if root == ids.len() {
                self.face(normal, area)
            } else {
                let id = ids[root];
                self.faces[id as usize].area += area;
                id
            };
            ids.push(face);
            let points = sample(e, tol)?;
            require(
                self.indices.len() / 3 + points.len() * 2 <= TRIANGLE_LIMIT,
                "Trim tessellation budget exceeded.",
            )?;
            for (i, &p) in points.iter().enumerate() {
                let n = dir(p)?;
                let id = self.vertex(p.at(w.low), n, face);
                self.vertex(p.at(w.high), n, face);
                if i != 0 {
                    self.quad(id - 2, id, id + 1, id - 1)
                }
            }
        }
        // Emit vertical creases only at changes of supporting surface.
        let mut ends = std::collections::HashMap::new();
        let point_key =
            |p: V2, z: f64| [p.x, p.y, z].map(|x| if x == 0. { 0 } else { x.to_bits() });
        for w in &shape.walls {
            ends.insert(point_key(w.edge.b, w.low), w.edge);
        }
        for w in &shape.walls {
            let e = w.edge;
            let prev = ends[&point_key(e.a, w.low)];
            if (prev.tangent(e.a).unit()? - e.tangent(e.a).unit()?).len() > ANGLE_TOL {
                let a = e.a.at(w.low);
                let b = e.a.at(w.high);
                let id = self.edge(a, b, w.high - w.low);
                self.line(a, b, id);
                self.corners.extend([a, b]);
            }
        }
        for cap in &shape.caps {
            let n = if cap.up { V3::Z } else { -V3::Z };
            let face = self.face(n, cap.area());
            let outer = polygon(&cap.outer, tol)?;
            let holes = cap
                .holes
                .iter()
                .map(|h| polygon(h, tol))
                .collect::<Result<Vec<_>>>()?;
            let polygon = bridge_holes(outer, holes, eps)?;
            let base = self.vertices.len() as u32;
            for &p in &polygon {
                self.vertex(p.at(cap.z), n, face);
            }
            for mut t in crate::profile::triangulate(&polygon, eps)? {
                if !cap.up {
                    t.swap(1, 2)
                }
                self.indices.extend(t.map(|i| base + i));
            }
            for wire in std::iter::once(&cap.outer).chain(&cap.holes) {
                let n = wire.edges.len();
                let start = (0..n)
                    .find(|&i| !wire.edges[(i + n - 1) % n].same_support(wire.edges[i]))
                    .unwrap_or(0);
                let mut id = 0;
                for i in 0..n {
                    let k = (start + i) % n;
                    let e = wire.edges[k];
                    if i == 0 || !wire.edges[(k + n - 1) % n].same_support(e) {
                        id = self.edge(e.a.at(cap.z), e.b.at(cap.z), e.length());
                    } else {
                        let span = &mut self.edges[id as usize];
                        span.length += e.length();
                        span.b = e.b.at(cap.z);
                    }
                    for pair in sample(e, tol)?.windows(2) {
                        self.line(pair[0].at(cap.z), pair[1].at(cap.z), id);
                    }
                }
            }
        }
        Ok(())
    }
}

impl Mesh {
    fn oriented_triangle(
        &mut self,
        mut points: [V3; 3],
        mut normals: [V3; 3],
        face: u32,
    ) -> Result<()> {
        if points[0] == points[1] || points[1] == points[2] || points[0] == points[2] {
            return Ok(());
        }
        require(
            self.indices.len() / 3 < TRIANGLE_LIMIT,
            "Surface triangle budget exceeded.",
        )?;
        let n = (points[1] - points[0]).cross(points[2] - points[0]);
        if n.dot(normals[0] + normals[1] + normals[2]) < 0. {
            points.swap(1, 2);
            normals.swap(1, 2);
        }
        let ids = [0, 1, 2].map(|i| self.vertex(points[i], normals[i], face));
        self.indices.extend(ids);
        Ok(())
    }
    fn strip(&mut self, a: [V3; 2], b: [V3; 2], na: V3, nb: V3, face: u32) -> Result<()> {
        self.oriented_triangle([a[0], b[0], b[1]], [na, nb, nb], face)?;
        self.oriented_triangle([a[0], b[1], a[1]], [na, nb, na], face)
    }

    fn crossing(&mut self, c: &crate::crossing::Crossing, tol: f64) -> Result<()> {
        use crate::forge::Boolean;
        let mut stops = c.interval(0).to_vec();
        stops.extend(c.interval(1));
        stops.sort_by(f64::total_cmp);
        stops.dedup();
        // On any one interval both circular coordinates are concave.
        // Split on the largest deviation from its chord in the oblique basis.
        let mut xs = vec![stops[0]];
        for pair in stops.windows(2) {
            let mut stack = vec![(pair[0], pair[1])];
            while let Some((l, h)) = stack.pop() {
                require(
                    xs.len() + stack.len() < 16000,
                    "Crossing subdivision limit exceeded.",
                )?;
                let mut sagitta = [0.; 2];
                let mut slopes = [0.; 2];
                let mut peak = [0.; 2];
                for i in 0..2 {
                    let [a, b] = c.interval(i);
                    if l < a || h > b {
                        continue;
                    }
                    let slope = (c.half(i, h) - c.half(i, l)) / (h - l);
                    let x = c.center(i) - c.cylinders[i].radius * slope / slope.hypot(1.);
                    let sag = c.half(i, x) - c.half(i, l) - slope * (x - l);
                    sagitta[i] = sag.max(0.);
                    slopes[i] = slope.abs();
                    peak[i] = x;
                }
                // Parameterizing by x alone over-refines the vertical tangent.
                // Project each sag onto the normal plane of the shared chord.
                // For one radial term the distance to the chord is bounded by
                // the smaller of its own length and the other two components.
                let error = |i: usize| {
                    let bound = if slopes[i] == 0. {
                        1.
                    } else {
                        ((c.sine + slopes[1 - i]) / slopes[i]).min(1.)
                    };
                    sagitta[i] * bound / c.sine
                };
                let dominant = usize::from(sagitta[1] > sagitta[0]);
                let mid = peak[dominant];
                let normal_error = if c.interval(0) == c.interval(1) {
                    2. * sagitta[0] / slopes[0].hypot(1.) / c.sine
                } else {
                    error(0) + error(1)
                };
                if normal_error > tol || (h - l) > c.cylinders[0].radius.min(c.cylinders[1].radius)
                {
                    require(mid > l && mid < h, "Unresolved intersection subdivision.")?;
                    stack.extend([(mid, h), (l, mid)]);
                } else {
                    xs.push(h)
                }
            }
        }
        for i in 0..2 {
            let outer = c.op == Boolean::Union || c.op == Boolean::Difference && i == 0;
            let invert = c.op == Boolean::Difference && i == 1;
            let tube = c.cylinders[i];
            let axis = tube.axis;
            let transverse = (c.cylinders[1 - i].axis - axis * c.cosine) / c.sine;
            let [lo, hi] = c.interval(i);
            let center = c.center(i);
            let axial = [-c.axial[i], tube.height - c.axial[i]];
            let point = |x, r, t| {
                if i == 0 {
                    c.point(x, r, t)
                } else {
                    c.point(x, t, r)
                }
            };
            let amount = if outer {
                TAU * tube.radius * tube.height - c.interior[i]
            } else {
                c.interior[i]
            };
            let separate = if outer {
                c.range == [lo, hi]
            } else {
                c.range[0] > lo && c.range[1] < hi
            };
            let faces = if separate {
                [
                    self.face(
                        V3::ZERO,
                        if outer {
                            -TAU * tube.radius * axial[0] - c.interior[i] / 2.
                        } else {
                            amount / 2.
                        },
                    ),
                    self.face(
                        V3::ZERO,
                        if outer {
                            TAU * tube.radius * axial[1] - c.interior[i] / 2.
                        } else {
                            amount / 2.
                        },
                    ),
                ]
            } else {
                [self.face(V3::ZERO, amount); 2]
            };
            let mut caps = [(0, 0); 2];
            if outer {
                for k in 0..2 {
                    let p = point(lo, 0., axial[k] * c.sine);
                    caps[k] = (
                        self.face(
                            axis * if k == 0 { -1. } else { 1. },
                            PI * tube.radius * tube.radius,
                        ),
                        self.edge(p, p, TAU * tube.radius),
                    );
                }
            }
            for &sign in &[-1., 1.] {
                let station = |x: f64| {
                    let r = sign * c.half(i, x);
                    let q = c.half(1 - i, x);
                    let rim = axial.map(|t| point(x, r, t * c.sine - c.cosine * r));
                    let middle = [point(x, r, -q), point(x, r, q)];
                    let n = (c.normal * (x - center) + transverse * r)
                        * ((if invert { -1. } else { 1. }) / tube.radius);
                    (rim, middle, n)
                };
                for pair in xs.windows(2) {
                    let (x, y) = (pair[0], pair[1]);
                    if x < lo || y > hi {
                        continue;
                    }
                    let (left, a, n) = station(x);
                    let (right, b, m) = station(y);
                    if outer {
                        for k in 0..2 {
                            self.strip([left[k], a[k]], [right[k], b[k]], n, m, faces[k])?;
                            let normal = axis * if k == 0 { -1. } else { 1. };
                            let apex = tube.base + axis * if k == 0 { 0. } else { tube.height };
                            self.oriented_triangle(
                                [apex, left[k], right[k]],
                                [normal; 3],
                                caps[k].0,
                            )?;
                            self.line(left[k], right[k], caps[k].1);
                        }
                    } else if x >= c.range[0] && y <= c.range[1] {
                        self.strip(a, b, n, m, faces[usize::from(sign > 0.)])?;
                    }
                }
            }
        }
        for a in [-1., 1.] {
            for b in [-1., 1.] {
                let at = |x| c.branch(x, a, b);
                let [lo, hi] = c.range;
                let id = self.edge(at(lo), at(hi), c.lengths[usize::from(a != b)]);
                for pair in xs.windows(2) {
                    if pair[0] >= lo && pair[1] <= hi {
                        self.line(at(pair[0]), at(pair[1]), id);
                    }
                }
            }
        }
        Ok(())
    }
}
impl Mesh {
    fn ports(&mut self, p: &crate::port::Ports, tol: f64, eps: f64) -> Result<()> {
        let mut openings: Vec<Vec<Vec<V3>>> =
            vec![Vec::new(); p.stock.as_ref().map_or(0, |b| b.faces().len())];
        for s in &p.segments {
            let u = s.tube.axis;
            let (x, y) = crate::lathe::basis(u)?;
            let steps = circle_count(s.tube.radius * s.stretch(0).max(s.stretch(1)), tol)?;
            require(
                self.indices.len() / 3 + 4 * steps <= TRIANGLE_LIMIT,
                "Port mesh exceeds triangle budget.",
            )?;
            let radial: Vec<_> = (0..steps)
                .map(|i| {
                    let d = polar(i, steps);
                    x * d.x + y * d.y
                })
                .collect();
            let sign = if s.inward { -1. } else { 1. };
            let side = self.face(V3::ZERO, s.lateral());
            let mut rings: [Vec<V3>; 2] =
                [0, 1].map(|k| radial.iter().map(|&d| s.rim(k, d)).collect());
            for i in 0..steps {
                let j = (i + 1) % steps;
                self.strip(
                    [rings[0][i], rings[1][i]],
                    [rings[0][j], rings[1][j]],
                    radial[i] * sign,
                    radial[j] * sign,
                    side,
                )?;
            }
            for (k, ring) in rings.iter_mut().enumerate() {
                let id = self.edge(ring[0], ring[0], s.perimeter(k)?);
                for i in 0..steps {
                    self.line(ring[i], ring[(i + 1) % steps], id);
                }
                if let Some(host) = s.ends[k].host {
                    openings[host].push(std::mem::take(ring));
                } else {
                    let n = s.ends[k].normal * sign;
                    let face = self.face(n, s.disk(k));
                    for i in 0..steps {
                        self.oriented_triangle(
                            [s.center(k), ring[i], ring[(i + 1) % steps]],
                            [n; 3],
                            face,
                        )?;
                    }
                }
            }
        }
        if let Some(b) = &p.stock {
            let ids = self.surface_ids(b);
            self.physical_edges(b, &ids)?;
            for (i, f) in b.faces().iter().enumerate() {
                let face = ids[i];
                for s in &p.segments {
                    for k in 0..2 {
                        if s.ends[k].host == Some(i) {
                            self.faces[face as usize].area -= s.disk(k);
                        }
                    }
                }
                require(
                    self.faces[face as usize].area > eps * eps,
                    "Unresolved remaining face.",
                )?;
                let origin = b.vertices()[b.half_edges()[f.first as usize].start as usize];
                let (x, y) = crate::lathe::basis(f.normal)?;
                let mut originals = std::collections::HashMap::new();
                let key = |p: V2| [p.x.to_bits(), p.y.to_bits()];
                let mut flat = |v: V3| {
                    let q = V2::new((v - origin).dot(x), (v - origin).dot(y));
                    originals.insert(key(q), v);
                    q
                };
                let outer = b
                    .loop_of(f)
                    .map(|v| flat(b.vertices()[v as usize]))
                    .collect();
                let holes = openings[i]
                    .iter()
                    .map(|ring| {
                        let mut poly: Vec<_> = ring.iter().copied().map(&mut flat).collect();
                        if orient(poly[0], poly[1], poly[2]) > 0. {
                            poly.reverse()
                        }
                        poly
                    })
                    .collect();
                let polygon = bridge_holes(outer, holes, eps)?;
                let first = self.vertices.len() as u32;
                for &q in &polygon {
                    self.vertex(originals[&key(q)], f.normal, face);
                }
                for t in crate::profile::triangulate(&polygon, eps)? {
                    self.indices.extend(t.map(|j| first + j));
                }
            }
        }
        Ok(())
    }
}

impl Mesh {
    fn lamina(
        &mut self,
        m: &crate::spline::lamina::Lamina,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        use crate::spline::lamina::Band;
        let knots = m.stations(false);
        let v_knots = m.stations(true);
        let min_span = v_knots
            .windows(2)
            .map(|p| p[1] - p[0])
            .fold(f64::INFINITY, f64::min);
        let v_spans = ((v_knots.last().unwrap() - v_knots[0]) / min_span).ceil();
        require(
            v_spans <= 8192.,
            "NURBS knot spacing exceeds display resolution.",
        )?;
        let v_spans = v_spans as usize;
        let stations = |n: usize| {
            let mut u = Vec::new();
            for k in knots.windows(2) {
                for i in 0..n {
                    u.push(k[0] + (k[1] - k[0]) * (i as f64 / n as f64));
                }
            }
            u.push(*knots.last().unwrap());
            u
        };
        // All adjoining strips share the same section stations. Resolve
        // curvature along both directions and across the triangle diagonal.
        let mut divisions = m.minimum_divisions();
        let (us, nv) = loop {
            let nu = (knots.len() - 1) * divisions;
            let nv = v_spans * divisions;
            require(
                4 * (nu * nv + nu + nv) * m.bands.len() <= TRIANGLE_LIMIT,
                "NURBS mesh exceeds triangle budget.",
            )?;
            let us = stations(divisions);
            // Reuse each solved seam along an entire parameter row.
            // Only three rows need to be live for the refinement test.
            let row = |b: &Band, u: f64| -> Result<Vec<[V3; 2]>> {
                check_cancel(cancel)?;
                let cuts = m.cuts(b, u)?;
                (0..=2 * nv)
                    .map(|j| {
                        let t = j as f64 / (2 * nv) as f64;
                        let v = if j == 2 * nv {
                            cuts[1].t
                        } else {
                            cuts[0].t + (cuts[1].t - cuts[0].t) * t
                        };
                        m.positions(b, cuts, u, v)
                    })
                    .collect()
            };
            let mut resolved = true;
            'check: for band in &m.bands {
                let mut a = row(band, us[0])?;
                for p in us.windows(2) {
                    let m = row(band, (p[0] + p[1]) * 0.5)?;
                    let b = row(band, p[1])?;
                    for j in (0..2 * nv).step_by(2) {
                        for (x, y, exact) in [
                            (a[j], b[j], m[j]),
                            (b[j], b[j + 2], b[j + 1]),
                            (a[j], b[j + 2], m[j + 1]),
                            (a[j], a[j + 2], a[j + 1]),
                            (a[j + 2], b[j + 2], m[j + 2]),
                        ] {
                            if (0..2).any(|s| (exact[s] - (x[s] + y[s]) * 0.5).len() > tol * 0.75) {
                                resolved = false;
                                break 'check;
                            }
                        }
                    }
                    a = b;
                }
            }
            if resolved {
                break (us, nv);
            }
            divisions *= 2;
        };
        let nu = us.len() - 1;
        let mut edges = std::collections::HashSet::new();
        let local_origin = self.origin;
        let key = |p: V3| array(p - local_origin).map(|x| if x == 0. { 0 } else { x.to_bits() });
        let mut corners = std::collections::HashSet::new();
        for band in &m.bands {
            let mut grid = Vec::with_capacity((nu + 1) * (nv + 1));
            for &u in &us {
                check_cancel(cancel)?;
                let cuts = m.cuts(band, u)?;
                for j in 0..=nv {
                    let v = if j == nv {
                        cuts[1].t
                    } else {
                        cuts[0].t + (cuts[1].t - cuts[0].t) * (j as f64 / nv as f64)
                    };
                    grid.push([
                        m.sample(band, cuts, u, v, 0)?,
                        m.sample(band, cuts, u, v, 1)?,
                    ]);
                }
            }
            let at = |i: usize, j: usize| grid[i * (nv + 1) + j];
            for s in 0..2 {
                let id = self.face(V3::ZERO, band.areas[s]);
                for i in 0..nu {
                    for j in 0..nv {
                        let [a, b, c, d] =
                            [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)].map(|q| q[s]);
                        for tri in [[a, b, c], [a, c, d]] {
                            self.oriented_triangle(tri.map(|q| q.0), tri.map(|q| q.1), id)?;
                        }
                    }
                }
            }
            for k in 0..4 {
                let count = if k < 2 { nv } else { nu };
                let rim = |j| match k {
                    0 => at(0, j),
                    1 => at(nu, j),
                    2 => at(j, 0),
                    _ => at(j, nv),
                };
                if band.areas[k + 2] > 0. {
                    let wall_normal = |j: usize| -> Result<V3> {
                        let u = us[if k == 0 {
                            0
                        } else if k == 1 {
                            nu
                        } else {
                            j
                        }];
                        let cuts = m.cuts(band, u)?;
                        let v = if k < 2 {
                            cuts[0].t + (cuts[1].t - cuts[0].t) * (j as f64 / nv as f64)
                        } else {
                            cuts[k - 2].t
                        };
                        m.side_normal(u, v, k)
                    };
                    let face = self.face(V3::ZERO, band.areas[k + 2]);
                    let mut previous = wall_normal(0)?;
                    for j in 0..count {
                        let next = wall_normal(j + 1)?;
                        self.strip(
                            rim(j).map(|p| p.0),
                            rim(j + 1).map(|p| p.0),
                            previous,
                            next,
                            face,
                        )?;
                        previous = next;
                    }
                }
                for side in 0..2 {
                    let pt = |j| rim(j)[side].0;
                    let (a, b) = (pt(0), pt(count));
                    if edges.insert((key(a), key(b), key(pt(count / 2)))) {
                        let id = self.edge(a, b, band.lengths[side][k]);
                        for j in 0..count {
                            self.line(pt(j), pt(j + 1), id);
                        }
                    }
                }
                if k < 2 {
                    for j in [0, count] {
                        let [a, b] = rim(j).map(|p| p.0);
                        for p in [a, b] {
                            if corners.insert(key(p)) {
                                self.corners.push(p);
                            }
                        }
                        if a != b && edges.insert((key(a), key(b), key((a + b) * 0.5))) {
                            let id = self.edge(a, b, (a - b).len());
                            self.line(a, b, id);
                        }
                    }
                }
            }
        }
        Ok(())
    }
}

impl Mesh {
    fn rolling(
        &mut self,
        roll: &crate::blend::Rolling,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        use crate::blend::{angle, solid_angle};
        let b = &roll.core;
        let r = roll.radius;
        let subdivide = |[x, y, z]: [V3; 3]| -> Result<[[V3; 3]; 4]> {
            let a = (x + y).unit()?;
            let b = (y + z).unit()?;
            let c = (z + x).unit()?;
            Ok([[x, a, c], [a, y, b], [c, b, z], [a, b, c]])
        };
        // Within any spherical triangle, the squared norm of a convex
        // combination of its normals is >= 1 - max_chord_squared / 3.
        let mut steps = 1;
        let mut patches = roll.corners.clone();
        loop {
            check_cancel(cancel)?;
            let count = patches.len() + b.half_edges().len() * (steps + 1);
            require(
                count < TRIANGLE_LIMIT,
                "Rolling fillet mesh exceeds triangle budget.",
            )?;
            let error = (tol / r).min(0.5);
            let max2 = 3. * error * (2. - error);
            if patches
                .iter()
                .all(|&[a, b, c]| (a - b).len2().max((a - c).len2()).max((b - c).len2()) <= max2)
            {
                break;
            }
            require(
                patches.len() * 4 < TRIANGLE_LIMIT,
                "Spherical corner exceeds chord budget.",
            )?;
            let mut children = Vec::with_capacity(4 * patches.len());
            for patch in patches {
                children.extend(subdivide(patch)?);
            }
            steps *= 2;
            patches = children;
        }
        for f in b.faces() {
            let n = f.normal;
            let id = self.face(n, f.area);
            let start = self.vertices.len() as u32;
            for i in b.loop_of(f) {
                self.vertex(b.vertices()[i as usize] + n * r, n, id);
            }
            for t in b.triangles(f)? {
                self.indices.extend(t.map(|i| start + i));
            }
        }
        for (i, e) in b.half_edges().iter().enumerate() {
            if i > e.twin as usize {
                continue;
            }
            let twin = b.half_edges()[e.twin as usize];
            check_cancel(cancel)?;
            let a = b.vertices()[e.start as usize];
            let c = b.vertices()[twin.start as usize];
            let x = b.faces()[e.face as usize].normal;
            let y = b.faces()[twin.face as usize].normal;
            let arc = angle(x, y) * r;
            let length = (c - a).len();
            let face = self.face(V3::ZERO, length * arc);
            for n in [x, y] {
                let (p, q) = (a + n * r, c + n * r);
                let id = self.edge(p, q, length);
                self.line(p, q, id);
                self.corners.extend([p, q]);
            }
            let ids = [a, c].map(|p| self.edge(p + x * r, p + y * r, arc));
            let mut stack = vec![(x, y, steps)];
            while let Some((u, v, n)) = stack.pop() {
                if n == 1 {
                    let p = [a + u * r, c + u * r];
                    let q = [a + v * r, c + v * r];
                    self.strip(p, q, u, v, face)?;
                    for k in 0..2 {
                        self.line(p[k], q[k], ids[k]);
                    }
                } else {
                    let mid = (u + v).unit()?;
                    stack.extend([(mid, v, n / 2), (u, mid, n / 2)]);
                }
            }
        }
        let mut seen = std::collections::HashSet::new();
        self.corners.retain(|p| {
            seen.insert([p.x, p.y, p.z].map(|v| if v == 0. { 0 } else { v.to_bits() }))
        });
        for (i, triangles) in patches.chunks_exact(steps * steps).enumerate() {
            let p = b.vertices()[i];
            let face = self.face(V3::ZERO, solid_angle(roll.corners[i]) * r * r);
            for &normals in triangles {
                self.oriented_triangle(normals.map(|n| p + n * r), normals, face)?;
            }
        }
        Ok(())
    }
}

impl Mesh {
    fn oculus(
        &mut self,
        o: &crate::spline::lamina::Oculus,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        let (lo, hi) = (o.stock.lo, o.stock.hi);
        let corners = [lo.xy(), V2::new(hi.x, lo.y), hi.xy(), V2::new(lo.x, hi.y)];
        let center = o.center;
        let r = o.radius;
        let outer = |i: usize, n: usize| {
            let k = (i / n) % 4;
            corners[k] + (corners[(k + 1) % 4] - corners[k]) * ((i % n) as f64 / n as f64)
        };
        // Subdivide both the true section curve and radial generator strips.
        let mut n = 4;
        let mut depth = 2;
        let (ring, grid) = loop {
            let count = 4 * n;
            require(
                count * (2 * depth + 12) <= TRIANGLE_LIMIT,
                "NURBS bore mesh exceeds budget.",
            )?;
            let mut ring = Vec::new();
            let mut grid = Vec::new();
            let mut angle_ok = true;
            let mut radial_ok = true;
            for i in 0..count {
                check_cancel(cancel)?;
                let a = outer(i, n);
                let d = (a - center).unit()?;
                let b = center + d * r;
                let next = (outer(i + 1, n) - center).unit()?;
                let mid = center + (d + next).unit()? * r;
                let other = center + next * r;
                let rim = o.at(b)?.0;
                if (o.at(mid)?.0 - (rim + o.at(other)?.0) * 0.5).len() > tol * 0.6 {
                    angle_ok = false;
                    break;
                }
                ring.push((rim, d.at(0.)));
                let (p, q) = if o.outside { (b, a) } else { (center, b) };
                for j in 0..=depth {
                    let xy = if j == depth {
                        q
                    } else {
                        p + (q - p) * (j as f64 / depth as f64)
                    };
                    grid.push(o.at(xy)?);
                }
            }
            if !angle_ok {
                n *= 2;
                continue;
            }
            let at = |i: usize, j: usize| grid[(i % count) * (depth + 1) + j].0;
            let bad = |p: V3, q: V3| -> Result<bool> {
                let mid = (p + q) * 0.5;
                Ok((o.at(mid.xy())?.0.z - mid.z).abs() > tol * 0.65)
            };
            'check: for i in 0..count {
                check_cancel(cancel)?;
                for j in 0..depth {
                    let (a, b, c, d) = (at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1));
                    if bad(a, d)? {
                        radial_ok = false;
                        break 'check;
                    }
                    if bad(a, b)? || bad(c, d)? {
                        angle_ok = false;
                        break 'check;
                    }
                    if bad(a, c)? {
                        angle_ok = false;
                        radial_ok = false;
                        break 'check;
                    }
                }
            }
            if angle_ok && radial_ok {
                break (ring, grid);
            }
            if !angle_ok {
                n *= 2
            }
            if !radial_ok {
                depth *= 2
            }
        };
        let count = 4 * n;
        let at = |i: usize, j: usize| grid[(i % count) * (depth + 1) + j];
        let roof = self.face(V3::ZERO, o.roof_area);
        let sign = if o.above && !o.outside { -1. } else { 1. };
        let cylinder = self.face(V3::ZERO, o.cylinder_area);
        let radial = if o.outside && !o.above { -1. } else { 1. };
        let curved = self.edge(ring[0].0, ring[0].0, o.rim_length);
        let disk = PI * r * r;
        let base = if o.outside {
            Some(self.face(-V3::Z, o.stock.span().x * o.stock.span().y - disk))
        } else {
            None
        };
        let cone = |p: V3| p.xy().at(if o.above { o.high } else { lo.z });
        let flat = cone(ring[0].0);
        let circle = self.edge(flat, flat, TAU * r);
        for i in 0..count {
            let j = (i + 1) % count;
            for k in 0..depth {
                let (a, b, c, d) = (at(i, k), at(j, k), at(j, k + 1), at(i, k + 1));
                for tri in [[a, b, c], [a, c, d]] {
                    self.oriented_triangle(tri.map(|q| q.0), tri.map(|q| q.1 * sign), roof)?;
                }
            }
            let ((p, x), (q, y)) = (ring[i], ring[j]);
            self.strip([p, cone(p)], [q, cone(q)], x * radial, y * radial, cylinder)?;
            self.line(p, q, curved);
            self.line(cone(p), cone(q), circle);
            if let Some(id) = base {
                let a = [p.xy(), outer(i, n)].map(|v| v.at(lo.z));
                let b = [q.xy(), outer(j, n)].map(|v| v.at(lo.z));
                self.strip(a, b, -V3::Z, -V3::Z, id)?;
            }
        }
        if o.outside {
            for (k, wall) in [2, 1, 3, 0].into_iter().enumerate() {
                let normal = [-V3::Y, V3::X, V3::Y, -V3::X][k];
                let id = self.face(normal, o.walls[wall]);
                let edge = |i| at(i, depth).0;
                let p = edge(k * n);
                let q = edge((k + 1) * n);
                let base = p.xy().at(lo.z);
                let end = q.xy().at(lo.z);
                let up = self.edge(p, q, o.perimeter[wall]);
                let down = self.edge(base, end, (end - base).len());
                let vertical = self.edge(base, p, p.z - lo.z);
                self.line(base, p, vertical);
                self.corners.extend([base, p]);
                for i in k * n..(k + 1) * n {
                    let (a, b) = (edge(i), edge(i + 1));
                    let (c, d) = (a.xy().at(lo.z), b.xy().at(lo.z));
                    self.line(a, b, up);
                    self.line(c, d, down);
                    self.strip([a, c], [b, d], normal, normal, id)?;
                }
            }
        }
        let mut caps = Vec::new();
        if o.above {
            caps.push((o.high, V3::Z));
            if o.outside || o.low < lo.z {
                caps.push((o.low, -V3::Z));
            }
            if o.low < lo.z {
                if !o.outside {
                    caps.push((lo.z, V3::Z));
                }
                let low = self.face(V3::ZERO, TAU * r * (lo.z - o.low));
                for i in 0..count {
                    let (a, x) = ring[i];
                    let (b, y) = ring[(i + 1) % count];
                    self.strip(
                        [a.xy().at(o.low), a.xy().at(lo.z)],
                        [b.xy().at(o.low), b.xy().at(lo.z)],
                        x,
                        y,
                        low,
                    )?;
                }
                for z in [o.low, lo.z] {
                    let p = ring[0].0.xy().at(z);
                    let id = self.edge(p, p, TAU * r);
                    for i in 0..count {
                        self.line(ring[i].0.xy().at(z), ring[(i + 1) % count].0.xy().at(z), id);
                    }
                }
            }
        } else if !o.outside {
            caps.push((lo.z, -V3::Z));
        }
        for (z, normal) in caps {
            let id = self.face(normal, disk);
            for i in 0..count {
                self.oriented_triangle(
                    [
                        center.at(z),
                        ring[i].0.xy().at(z),
                        ring[(i + 1) % count].0.xy().at(z),
                    ],
                    [normal; 3],
                    id,
                )?;
            }
        }
        Ok(())
    }
}

impl Mesh {
    fn orbit(&mut self, q: &crate::lathe::Orbit, tol: f64, cancel: &AtomicBool) -> Result<()> {
        let n = circle_count(q.max_r, tol * 0.5)?;
        let (x, y) = crate::lathe::basis(q.axis)?;
        let rays: Vec<_> = (0..n)
            .map(|i| {
                let d = polar(i, n);
                x * d.x + y * d.y
            })
            .collect();
        let at = |p: V2, i: usize| q.origin + q.axis * p.y + rays[i % n] * p.x;
        for w in &q.loops {
            let count = w.edges.len();
            let start = (0..count)
                .find(|&i| !w.edges[(i + count - 1) % count].same_support(w.edges[i]))
                .ok_or(crate::Error::new("Unsupported unbroken meridian."))?;
            let mut face = 0;
            for k in 0..count {
                let i = (start + k) % count;
                let e = w.edges[i];
                if e.a.x == 0. && e.b.x == 0. {
                    continue;
                }
                let prev = w.edges[(i + count - 1) % count];
                let (area, _) = crate::lathe::measures(e);
                if !prev.same_support(e) {
                    if e.a.x > 0. {
                        let a = at(e.a, 0);
                        let id = self.edge(a, a, TAU * e.a.x);
                        for j in 0..n {
                            self.line(at(e.a, j), at(e.a, j + 1), id);
                        }
                    }
                    let normal = if e.arc.is_none() && e.a.y == e.b.y {
                        q.axis * (e.a.x - e.b.x).signum()
                    } else {
                        V3::ZERO
                    };
                    face = self.face(normal, area);
                } else {
                    self.faces[face as usize].area += area;
                }
                check_cancel(cancel)?;
                let gen_points = sample(e, tol * 0.5)?;
                require(
                    self.indices.len() / 3 + 2 * n * (gen_points.len() - 1) <= TRIANGLE_LIMIT,
                    "Rotational mesh exceeds triangle budget.",
                )?;
                let mut last = None;
                for p in gen_points {
                    let normal = -e.tangent(p).perp().unit()?;
                    let base = self.vertices.len() as u32;
                    for (j, &ray) in rays.iter().enumerate() {
                        self.vertex(at(p, j), ray * normal.x + q.axis * normal.y, face);
                    }
                    if let Some((old, radius)) = last {
                        for j in 0..n {
                            let a = j as u32;
                            let b = ((j + 1) % n) as u32;
                            if radius > 0. {
                                self.indices.extend([old + a, old + b, base + b]);
                            }
                            if p.x > 0. {
                                self.indices.extend([old + a, base + b, base + a]);
                            }
                        }
                    }
                    last = Some((base, p.x));
                }
            }
        }
        Ok(())
    }
}

impl Mesh {
    fn flow(&mut self, f: &crate::blend::Flow, tol: f64, cancel: &AtomicBool) -> Result<()> {
        let r = f.rim;
        let turns = if r == 0. {
            0
        } else {
            circle_count(r, tol * 0.45)? / 4
        };
        let mut cap_points = [Vec::new(), Vec::new()];
        let mut steps = Vec::new();
        let mut total = 0;
        let offset = |e: Span, t: f64| -> Result<V2> {
            let p = e.point(t);
            Ok(p + e.tangent(p).perp().unit()? * r)
        };
        let max_error = f.cubic.iter().map(|p| p.axial_error()).fold(0., f64::max);
        let axial = (max_error / (0.45 * tol)).sqrt().ceil().max(1.);
        require(axial <= 8192., "Cubic radius law exceeds display budget.")?;
        let axial = axial as usize;
        for (i, &[a, b]) in f.pairs.iter().enumerate() {
            check_cancel(cancel)?;
            let count = if let (Some(c), Some(d)) = (a.arc, b.arc) {
                let radius = f
                    .cubic
                    .get(i)
                    .map(|p| {
                        p.net
                            .iter()
                            .filter_map(|e| e.arc.map(|c| c.radius))
                            .fold(0., f64::max)
                    })
                    .unwrap_or(c.radius.max(d.radius));
                let n = circle_count(radius + r, tol * 0.45)?;
                ((n as f64 * a.angle().abs() / TAU).ceil() as usize).max(2)
            } else {
                1
            };
            total += count;
            require(
                total <= 8192 && 2 * total * (2 * turns + 1 + axial) <= TRIANGLE_LIMIT,
                "Blend tessellation exceeds budget.",
            )?;
            steps.push(count);
            for j in 0..count {
                let t = j as f64 / count as f64;
                cap_points[0].push(offset(a, t)?);
                cap_points[1].push(offset(b, t)?);
            }
        }
        for (k, points) in cap_points.iter().enumerate() {
            let n = if k == 0 { -V3::Z } else { V3::Z };
            let z = if k == 0 { f.low } else { f.high };
            let face = self.face(n, f.caps[k]);
            let start = self.vertices.len() as u32;
            for &p in points {
                self.vertex(p.at(z), n, face);
            }
            for mut t in crate::profile::triangulate(points, ABS_TOL)? {
                if k == 0 {
                    t.swap(1, 2)
                }
                self.indices.extend(t.map(|j| start + j));
            }
        }
        let mut first = 0;
        for (i, &[a, b]) in f.pairs.iter().enumerate() {
            check_cancel(cancel)?;
            let count = steps[i];
            let h = f.high - f.low;
            let xy = |e: Span, j: usize| e.point(j as f64 / count as f64);
            let normal = |e: Span, p: V2| (-e.tangent(p).perp()).unit();
            let main = self.face(
                if a.arc.is_none() {
                    normal(a, a.a)?.at(0.)
                } else {
                    V3::ZERO
                },
                f.sides[i][0],
            );
            let point = |j: usize, k: usize| -> Result<(V3, V3)> {
                let t = k as f64 / axial as f64;
                let s = j as f64 / count as f64;
                let (p, d) = if let Some(patch) = f.cubic.get(i) {
                    patch.point(s, t)
                } else {
                    let (p, q) = (xy(a, j), xy(b, j));
                    (if k == 0 { p } else { q }, q - p)
                };
                let n = normal(a, xy(a, j))?;
                let z = if k == axial {
                    f.high - r
                } else {
                    f.low + r + t * (h - 2. * r)
                };
                Ok((p.at(z), n.at(-n.dot(d) / h).unit()?))
            };
            let (p, q) = (point(0, 0)?.0, point(0, axial)?.0);
            let length = f
                .cubic
                .get(i)
                .map_or((p - q).len(), |patch| patch.rail_length);
            let id = self.edge(p, q, length);
            self.corners.extend([p, q]);
            let span = |mesh: &mut Mesh, x: [(V3, V3); 2], y: [(V3, V3); 2], id| -> Result<()> {
                for tri in [[x[0], y[0], y[1]], [x[0], y[1], x[1]]] {
                    mesh.oriented_triangle(tri.map(|q| q.0), tri.map(|q| q.1), id)?;
                }
                Ok(())
            };
            for k in 0..axial {
                check_cancel(cancel)?;
                let mut left = [point(0, k)?, point(0, k + 1)?];
                self.line(left[0].0, left[1].0, id);
                for j in 1..=count {
                    let right = [point(j, k)?, point(j, k + 1)?];
                    span(self, left, right, main)?;
                    left = right;
                }
            }
            for k in 0..2 {
                let e = if k == 0 { a } else { b };
                let sign = if k == 0 { -1. } else { 1. };
                let z = if k == 0 { f.low + r } else { f.high - r };
                let id = self.edge(e.a.at(z), e.b.at(z), e.length());
                for j in 0..count {
                    self.line(xy(e, j).at(z), xy(e, j + 1).at(z), id);
                }
                if turns == 0 {
                    continue;
                }
                let point = |j: usize, t: usize| -> Result<(V3, V3)> {
                    let p = xy(e, j);
                    let n = normal(e, p)?;
                    if t == turns {
                        let end = cap_points[k][(first + j) % total];
                        return Ok((end.at(if k == 0 { f.low } else { f.high }), V3::Z * sign));
                    }
                    let (s, c) = (FRAC_PI_2 * t as f64 / turns as f64).sin_cos();
                    Ok((
                        (p - n * (r * (1. - c))).at(z + sign * r * s),
                        (n * c).at(sign * s),
                    ))
                };
                let face = self.face(V3::ZERO, f.sides[i][1]);
                let cap = self.edge(
                    point(0, turns)?.0,
                    point(count, turns)?.0,
                    e.length() - r * e.angle(),
                );
                let arc = self.edge(point(0, 0)?.0, point(0, turns)?.0, r * FRAC_PI_2);
                self.corners.push(point(0, turns)?.0);
                for j in 0..count {
                    self.line(point(j, turns)?.0, point(j + 1, turns)?.0, cap);
                    for t in 0..turns {
                        if j == 0 {
                            self.line(point(j, t)?.0, point(j, t + 1)?.0, arc);
                        }
                        span(
                            self,
                            [point(j, t)?, point(j, t + 1)?],
                            [point(j + 1, t)?, point(j + 1, t + 1)?],
                            face,
                        )?;
                    }
                }
            }
            first += count;
        }
        Ok(())
    }
}

impl Mesh {
    fn mantle(
        &mut self,
        m: &crate::spline::mantle::Mantle,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        let domain = &m.domain;
        let (triangles, stations) = trim_mesh(m, tol, cancel)?;
        let mut face_ids = Vec::new();
        for (i, w) in domain.walls.iter().enumerate() {
            check_cancel(cancel)?;
            let id = self.face(V3::ZERO, m.areas[i]);
            let low = &m.sheets[w.low as usize];
            let high = &m.sheets[w.high as usize];
            let pair = |uv: V2| -> Result<([V3; 2], V3)> {
                let d = w.edge.tangent(uv);
                let (a, x, y) = low.differential(uv.x, uv.y)?;
                let b = high.at(uv.x, uv.y)?;
                Ok(([a, b], (-(x * d.x + y * d.y).xy().perp()).at(0.).unit()?))
            };
            let mut prev = pair(w.edge.a)?;
            let [p, q] = prev.0;
            let edge = self.edge(p, q, (p - q).len());
            self.line(p, q, edge);
            for uv in stations.points(w.edge)?.into_iter().skip(1) {
                let current = pair(uv)?;
                self.strip(prev.0, current.0, prev.1, current.1, id)?;
                prev = current;
            }
        }
        for (i, c) in domain.caps.iter().enumerate() {
            face_ids.push(self.face(V3::ZERO, m.areas[domain.walls.len() + i]));
            let s = &m.sheets[c.z as usize];
            let at = |uv: V2| s.at(uv.x, uv.y);
            for (e, &length) in std::iter::once(&c.outer)
                .chain(&c.holes)
                .flat_map(|w| &w.edges)
                .zip(&m.lengths[i])
            {
                let mut p = at(e.a)?;
                self.corners.push(p);
                let id = self.edge(p, at(e.b)?, length);
                for uv in stations.points(*e)?.into_iter().skip(1) {
                    let q = at(uv)?;
                    self.line(p, q, id);
                    p = q;
                }
            }
        }
        for (i, (id, mut tri)) in triangles.into_iter().enumerate() {
            if i % 512 == 0 {
                check_cancel(cancel)?;
            }
            let c = &domain.caps[id];
            let s = &m.sheets[c.z as usize];
            if !c.up {
                tri.swap(1, 2);
            }
            for p in tri {
                let (q, x, y) = s.differential(p.x, p.y)?;
                let normal = x.cross(y).unit()?;
                let v = self.vertex(q, if c.up { normal } else { -normal }, face_ids[id]);
                self.indices.push(v);
            }
        }
        Ok(())
    }
}

// Use one ordered set of parameters for every occurrence of a boundary
// curve, even when the two supports have very different curvature.
type PointKey = [u64; 2];
type EdgeKey = [PointKey; 2];
type TraceKey = (EdgeKey, Option<(PointKey, u64)>);
fn uv_key(p: V2) -> PointKey {
    [p.x, p.y].map(|x| if x == 0. { 0 } else { x.to_bits() })
}
fn edge_key(a: V2, b: V2) -> EdgeKey {
    let (p, q) = (uv_key(a), uv_key(b));
    [p.min(q), p.max(q)]
}
fn trace_key(e: Span) -> TraceKey {
    (
        edge_key(e.a, e.b),
        e.arc.map(|c| (uv_key(c.center), c.radius.to_bits())),
    )
}
#[derive(Default)]
struct Stations(std::collections::HashMap<TraceKey, Vec<V2>>);
impl Stations {
    fn points(&self, e: Span) -> Result<Vec<V2>> {
        let mut p = self
            .0
            .get(&trace_key(e))
            .ok_or(crate::Error::new("Missing trim sampling data."))?
            .clone();
        if p[0] != e.a {
            p.reverse();
        }
        Ok(p)
    }
}
type ParamTriangle = (usize, [V2; 3]);
fn trim_mesh(
    m: &crate::spline::mantle::Mantle,
    tol: f64,
    cancel: &AtomicBool,
) -> Result<(Vec<ParamTriangle>, Stations)> {
    use std::collections::HashSet;
    let mut stations = Stations::default();
    let mut fixed = HashSet::new();
    let min = m.min_steps();
    require(min <= 8192, "Unresolved NURBS knot interval.")?;
    let mut sides = 0;
    for w in &m.domain.walls {
        check_cancel(cancel)?;
        let e = w.edge;
        if let std::collections::hash_map::Entry::Vacant(entry) = stations.0.entry(trace_key(e)) {
            let mut count = if e.arc.is_some() { 4 } else { 1 };
            let points = loop {
                check_cancel(cancel)?;
                require(count <= 8192, "Trim exceeds sampling budget.")?;
                let points: Vec<_> = (0..=count)
                    .map(|i| e.point(i as f64 / count as f64))
                    .collect();
                let mut good = true;
                'edge: for (i, pair) in points.windows(2).enumerate() {
                    if (pair[1] - pair[0]).max_abs() * min as f64 > 1.000001 {
                        good = false;
                        break;
                    }
                    for s in &m.sheets {
                        let at = |uv: V2| s.at(uv.x, uv.y);
                        let (a, b) = (at(pair[0])?, at(pair[1])?);
                        for t in [0.25, 0.5, 0.75] {
                            let q = at(e.point((i as f64 + t) / count as f64))?;
                            if (q - (a + (b - a) * t)).len() > tol * 0.45 {
                                good = false;
                                break 'edge;
                            }
                        }
                    }
                }
                if good {
                    break points;
                }
                count *= 2;
            };
            for pair in points.windows(2) {
                fixed.insert(edge_key(pair[0], pair[1]));
            }
            entry.insert(points);
        }
        sides += 2 * (stations.0[&trace_key(e)].len() - 1);
        require(sides < TRIANGLE_LIMIT, "Trim wall budget exceeded.")?;
    }
    let mut triangles = Vec::new();
    for (id, c) in m.domain.caps.iter().enumerate() {
        check_cancel(cancel)?;
        let poly = |w: &Loop| -> Result<Vec<V2>> {
            let mut p = Vec::new();
            for &e in &w.edges {
                let s = stations.points(e)?;
                require(p.len() + s.len() - 1 <= 8192, "Trim cap too large.")?;
                p.extend_from_slice(&s[..s.len() - 1]);
            }
            Ok(p)
        };
        let contour = bridge_holes(
            poly(&c.outer)?,
            c.holes.iter().map(poly).collect::<Result<_>>()?,
            ABS_TOL,
        )?;
        for t in crate::profile::triangulate(&contour, ABS_TOL)? {
            triangles.push((id, t.map(|i| contour[i as usize])));
        }
    }
    let triangles = refine_caps(
        triangles,
        &fixed,
        &HashSet::new(),
        min,
        sides,
        tol,
        cancel,
        |id| m.sheets[m.domain.caps[id].z as usize].as_ref(),
    )?;
    Ok((triangles, stations))
}
fn refine_caps<'a>(
    mut triangles: Vec<ParamTriangle>,
    fixed: &std::collections::HashSet<EdgeKey>,
    pinch: &std::collections::HashSet<PointKey>,
    min: usize,
    sides: usize,
    tol: f64,
    cancel: &AtomicBool,
    support: impl Fn(usize) -> &'a crate::spline::Surface,
) -> Result<Vec<ParamTriangle>> {
    use std::collections::HashSet;
    // Mark a shared edge once and split both incident triangles in the
    // same pass. Boundary chords were checked above and stay fixed.
    for pass in 0..22 {
        improve_diagonals(
            &mut triangles,
            &fixed,
            if pass == 0 { 16 } else { 3 },
            cancel,
        )?;
        let mut marked = HashSet::new();
        require(
            triangles.len() + sides <= TRIANGLE_LIMIT,
            "NURBS surface exceeds triangle budget.",
        )?;
        for (i, (id, t)) in triangles.iter().enumerate() {
            if i % 256 == 0 {
                check_cancel(cancel)?;
            }
            let sheet = support(*id);
            let at = |q: V2| sheet.at(q.x, q.y);
            let p = [at(t[0])?, at(t[1])?, at(t[2])?];
            let mut longest = None;
            let mut size = 0.;
            let mut split = false;
            for j in 0..3 {
                let k = (j + 1) % 3;
                let key = (*id, edge_key(t[j], t[k]));
                if fixed.contains(&key.1) {
                    continue;
                }
                let d = t[j] - t[k];
                if d.len2() > size {
                    size = d.len2();
                    longest = Some(key);
                }
                if (pinch.contains(&uv_key(t[j])) && pinch.contains(&uv_key(t[k])))
                    || d.max_abs() * min as f64 > 1.000001
                    || (at((t[j] + t[k]) * 0.5)? - (p[j] + p[k]) * 0.5).len() > tol * 0.6
                {
                    marked.insert(key);
                    split = true;
                }
            }
            let center = (t[0] + t[1] + t[2]) / 3.;
            if !split
                && (orient(p[0].xy(), p[1].xy(), p[2].xy()) <= 0.
                    || (p[1] - p[0])
                        .cross(p[2] - p[0])
                        .dot(sheet.normal(center.x, center.y)?)
                        <= 0.
                    || (at(center)? - (p[0] + p[1] + p[2]) / 3.).len() > tol * 0.8)
            {
                marked.insert(
                    longest.ok_or(crate::Error::new("Unresolved NURBS boundary triangle."))?,
                );
            }
        }
        if marked.is_empty() {
            return Ok(triangles);
        }
        let mut next = Vec::new();
        for (id, t) in triangles {
            let split = [0, 1, 2].map(|j| marked.contains(&(id, edge_key(t[j], t[(j + 1) % 3]))));
            let count = split.iter().filter(|&&v| v).count();
            let at = split.iter().position(|&v| v == (count == 1)).unwrap_or(0);
            let [a, b, c] = [t[at], t[(at + 1) % 3], t[(at + 2) % 3]];
            let (ab, bc, ca) = ((a + b) * 0.5, (b + c) * 0.5, (c + a) * 0.5);
            let mut emit = |t| next.push((id, t));
            match count {
                0 => emit(t),
                1 => {
                    emit([a, ab, c]);
                    emit([ab, b, c]);
                }
                2 => {
                    emit([ca, bc, c]);
                    if (a - bc).len2() < (b - ca).len2() {
                        emit([a, b, bc]);
                        emit([a, bc, ca]);
                    } else {
                        emit([a, b, ca]);
                        emit([b, bc, ca]);
                    }
                }
                _ => {
                    emit([a, ab, ca]);
                    emit([ab, b, bc]);
                    emit([ca, bc, c]);
                    emit([ab, bc, ca]);
                }
            }
            require(
                next.len() + sides <= TRIANGLE_LIMIT,
                "NURBS refinement budget exceeded.",
            )?;
        }
        triangles = next;
    }
    Err(crate::Error::new("NURBS refinement did not converge."))
}

// Ear clipping can leave long slivers around a hole. Change only interior
// diagonals of convex pairs when the worst normalized area increases.
fn improve_diagonals(
    tris: &mut [ParamTriangle],
    fixed: &std::collections::HashSet<EdgeKey>,
    passes: usize,
    cancel: &AtomicBool,
) -> Result<()> {
    let quality =
        |[a, b, c]: [V2; 3]| orient(a, b, c) / ((b - a).len2() + (c - b).len2() + (c - a).len2());
    for _ in 0..passes {
        let mut seen = std::collections::HashMap::new();
        let mut touched = vec![false; tris.len()];
        let mut changed = false;
        for i in 0..tris.len() {
            if i % 512 == 0 {
                check_cancel(cancel)?;
            }
            let (face, t) = tris[i];
            for k in 0..3 {
                let [a, b, c] = [t[k], t[(k + 1) % 3], t[(k + 2) % 3]];
                let key = edge_key(a, b);
                if fixed.contains(&key) {
                    continue;
                }
                if let Some((j, d)) = seen.insert((face, key), (i, c)) {
                    if touched[j] || j == i {
                        continue;
                    }
                    let new1 = [c, a, d];
                    let new2 = [c, d, b];
                    if quality(new1).min(quality(new2))
                        > quality(t).min(quality(tris[j].1)) * 1.000001
                    {
                        tris[i].1 = new1;
                        tris[j].1 = new2;
                        touched[i] = true;
                        touched[j] = true;
                        changed = true;
                        break;
                    }
                }
            }
        }
        if !changed {
            break;
        }
    }
    Ok(())
}

impl Mesh {
    fn isoline(
        &mut self,
        m: &crate::spline::isoline::Isoline,
        tol: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        use std::collections::HashSet;
        let min = m.min_steps();
        require(min <= 8192, "Unresolved seam knot spacing.")?;
        let mut seam = HashSet::new();
        for e in m
            .regions
            .iter()
            .flat_map(|r| &r.paths)
            .flatten()
            .filter(|e| !m.field && e.axis != 2)
        {
            seam.insert(uv_key(e.start));
            seam.insert(uv_key(e.end));
        }
        let mut seen = HashSet::new();
        let mut vertical = HashSet::new();
        for region in &m.regions {
            let mut fixed = HashSet::new();
            let mut polygons = Vec::new();
            let mut pending = Vec::new();
            let mut point_count = 0;
            for path in &region.paths {
                let mut outline = Vec::new();
                for &e in path {
                    check_cancel(cancel)?;
                    // Both incident faces evaluate exactly the same sequence.
                    let flip = uv_key(e.start) > uv_key(e.end);
                    let edge = if flip { e.flipped() } else { e };
                    let mut n = 4;
                    let mut samples = loop {
                        require(
                            point_count + n <= 8192,
                            "Implicit trim exceeds display budget.",
                        )?;
                        let values = (0..=2 * n)
                            .map(|i| m.evaluate(edge, i as f64 / (2 * n) as f64).map(|q| q.0))
                            .collect::<Result<Vec<_>>>()?;
                        let mut good = true;
                        for s in &m.sheets[..if m.field { 2 } else { 3 }] {
                            let at = |p: V2| s.at(p.x, p.y);
                            for j in 0..n {
                                let (a, b, c) =
                                    (values[2 * j], values[2 * j + 1], values[2 * j + 2]);
                                if (a - c).max_abs() * min as f64 > 1.000001
                                    || (at(b)? - (at(a)? + at(c)?) * 0.5).len() > 0.4 * tol
                                {
                                    good = false;
                                    break;
                                }
                            }
                            if !good {
                                break;
                            }
                        }
                        if good {
                            break values.into_iter().step_by(2).collect::<Vec<_>>();
                        }
                        n *= 2;
                    };
                    if flip {
                        samples.reverse();
                    }
                    point_count += samples.len() - 1;
                    if !m.field && e.axis != 2 {
                        for &p in &samples {
                            seam.insert(uv_key(p));
                        }
                    }
                    for pair in samples.windows(2) {
                        fixed.insert(edge_key(pair[0], pair[1]));
                    }
                    outline.extend_from_slice(&samples[..samples.len() - 1]);
                    pending.push((e, samples));
                }
                let mut area = Sum::default();
                for i in 0..outline.len() {
                    area.add(orient(
                        outline[0],
                        outline[i],
                        outline[(i + 1) % outline.len()],
                    ));
                }
                require(area.get().abs() > 1e-12, "Collapsed display loop.")?;
                polygons.push((area.get(), outline));
            }
            let at = |i: usize, uv: V2| {
                let id = if i != 0 && seam.contains(&uv_key(uv)) {
                    1
                } else {
                    i
                };
                m.sheets[id].at(uv.x, uv.y)
            };
            let [a, b] = region.supports;
            for (e, samples) in pending {
                if m.field || e.axis == 2 {
                    let face = self.face(V3::ZERO, e.wall_area);
                    let station = |p: V2| -> Result<([V3; 2], V3)> {
                        let (_, du, dv) = m.sheets[a].differential(p.x, p.y)?;
                        let d = if e.axis == 2 {
                            e.end - e.start
                        } else {
                            let start = if e.axis == 0 { e.start.y } else { e.start.x };
                            let end = if e.axis == 0 { e.end.y } else { e.end.x };
                            let coord = if e.axis == 0 { p.y } else { p.x };
                            m.evaluate(e, ((coord - start) / (end - start)).clamp(0., 1.))?
                                .1
                        };
                        let n = (-(du * d.x + dv * d.y).xy().perp()).at(0.).unit()?;
                        Ok(([at(a, p)?, at(b, p)?], n))
                    };
                    let mut last = station(samples[0])?;
                    for p in [e.start, e.end] {
                        if vertical.insert(uv_key(p)) {
                            let [p, q] = station(p)?.0;
                            if p != q {
                                let edge = self.edge(p, q, (p - q).len());
                                self.line(p, q, edge);
                                self.corners.extend([p, q]);
                            }
                        }
                    }
                    for &uv in &samples[1..] {
                        let next = station(uv)?;
                        self.strip(last.0, next.0, last.1, next.1, face)?;
                        last = next;
                    }
                }
                for (k, &id) in region.supports.iter().enumerate() {
                    if !m.field
                        && e.axis != 2
                        && (id == 0
                            || !seen.insert((
                                edge_key(e.start, e.end),
                                uv_key(samples[samples.len() / 2]),
                            )))
                    {
                        continue;
                    }
                    let edge = self.edge(at(id, e.start)?, at(id, e.end)?, e.lengths[k]);
                    for p in samples.windows(2) {
                        self.line(at(id, p[0])?, at(id, p[1])?, edge);
                    }
                }
            }
            let mut caps = Vec::new();
            let (mut outer, inner): (Vec<_>, Vec<_>) = polygons.into_iter().partition(|p| p.0 > 0.);
            outer.sort_by(|p, q| p.0.total_cmp(&q.0));
            let mut holes = vec![vec![]; outer.len()];
            for (_, hole) in inner {
                let i = outer
                    .iter()
                    .position(|(_, o)| contains(o, hole[0]))
                    .ok_or(crate::Error::new("Implicit hole lost its outer face."))?;
                holes[i].push(hole);
            }
            require(!outer.is_empty(), "No exterior freeform boundary.")?;
            for ((_, outline), holes) in outer.into_iter().zip(holes) {
                let p = bridge_holes(outline, holes, ABS_TOL)?;
                for tri in crate::profile::triangulate(&p, ABS_TOL)? {
                    let [x, y, z] = tri.map(|k| p[k as usize]);
                    if a != 0 && [x, y, z].iter().all(|&v| seam.contains(&uv_key(v))) {
                        let center = (x + y + z) / 3.;
                        caps.extend([[x, y, center], [y, z, center], [z, x, center]]);
                    } else {
                        caps.push([x, y, z]);
                    }
                }
            }
            let empty = HashSet::new();
            let pinch = if a != 0 { &seam } else { &empty };
            for (k, &id) in region.supports.iter().enumerate() {
                let face = self.face(V3::ZERO, region.areas[k]);
                let tris = refine_caps(
                    caps.iter().map(|&t| (id, t)).collect(),
                    &fixed,
                    pinch,
                    min,
                    self.indices.len() / 3,
                    tol,
                    cancel,
                    |j| &m.sheets[j],
                )?;
                for (_, mut tri) in tris {
                    if k == 0 {
                        tri.swap(1, 2);
                    }
                    for uv in tri {
                        let n = m.sheets[id].normal(uv.x, uv.y)?;
                        let v = self.vertex(at(id, uv)?, if k == 0 { -n } else { n }, face);
                        self.indices.push(v);
                    }
                }
            }
        }
        Ok(())
    }
}
