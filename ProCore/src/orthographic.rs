//! Linework. Orthographic projection of a clipped immutable scene.
//! Planar faces stay in f64 from the B-Rep. Curved faces have drawing-only
//! chordal linework and the report explicitly counts those bodies.
use crate::{Result, boundary::Boundary, datum::*, facet::Mesh, relay::Scene, require};
use std::{
    collections::BTreeMap,
    sync::atomic::{AtomicBool, Ordering},
};

const MAX_PATCHES: usize = 200_000;
const MAX_OUTPUT: usize = 2_400_000;
const MAX_TESTS: usize = 18_000_000;
const LIMIT: &str = "Drawing complexity limit reached. Isolate fewer layers or bodies.";
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct Path {
    pub body: u32,
    pub kind: u32, // 0 surface, 1 physical edge, 2 cut surface, 3 cut edge
    pub first: u32,
    pub count: u32,
    pub light: f64,
}
#[derive(Debug, Default)]
pub struct Drawing {
    pub paths: Vec<Path>,
    pub points: Vec<V2>,
    pub curved: u32,
}
impl Drawing {
    fn add(&mut self, body: usize, kind: u32, points: &[V2], light: f64) -> Result<()> {
        require(self.points.len() + points.len() <= MAX_OUTPUT, LIMIT)?;
        require(
            points.iter().all(|p| p.valid()),
            "Unresolved drawing coordinate.",
        )?;
        self.paths.push(Path {
            body: body as u32,
            kind,
            first: self.points.len() as u32,
            count: points.len() as u32,
            light,
        });
        self.points.extend_from_slice(points);
        Ok(())
    }
}

/// Image X, image Y, depth toward the observer. Each transform has det +1.
fn view(p: V3, side: u32) -> V3 {
    match side {
        0 => p,
        1 => V3::new(p.x, p.z, -p.y),
        2 => V3::new(p.y, p.z, p.x),
        3 => V3::new(-p.x, p.z, p.y),
        4 => V3::new(-p.y, p.z, -p.x),
        _ => V3::new(p.x, -p.y, -p.z),
    }
}
#[derive(Debug)]
struct Patch {
    body: usize,
    vertices: Vec<V2>,
    anchor: V3,
    slope: V2,
    bounds: Bounds,
    cut: bool,
    light: f64,
}
impl Patch {
    fn depth(&self, p: V2) -> f64 {
        self.anchor.z + self.slope.dot(p - self.anchor.xy())
    }
}
#[derive(Clone, Copy)]
struct Edge {
    body: usize,
    a: V3,
    b: V3,
    cut: bool,
}
#[derive(Default)]
struct Draft {
    patches: Vec<Patch>,
    lines: Vec<Edge>,
    tol: f64,
    tests: usize,
}
fn twice_area(p: &[V2]) -> f64 {
    if p.len() < 3 {
        return 0.;
    }
    let mut area = Sum::default();
    for pair in p[1..].windows(2) {
        area.add(orient(p[0], pair[0], pair[1]));
    }
    area.get()
}
fn mix_at(a: V3, b: V3, z: f64) -> V3 {
    if a.z == z {
        return a;
    }
    if b.z == z {
        return b;
    }
    // Canonical direction keeps the same vertex on both sides of an edge.
    let (a, b) = if a.z > b.z { (b, a) } else { (a, b) };
    let t = ((z - a.z) / (b.z - a.z)).clamp(0., 1.);
    (a.xy() + (b.xy() - a.xy()) * t).at(z)
}
fn cut_polygon(poly: &[V3], limit: f64, segments: &mut Vec<(V2, V2)>) -> Vec<V3> {
    let mut out = Vec::with_capacity(poly.len() + 1);
    let mut a = *poly.last().unwrap();
    let mut hit = None;
    for &b in poly {
        if (a.z < limit) != (b.z < limit) {
            let p = mix_at(a, b, limit);
            if let Some(q) = hit {
                if p.xy() != q {
                    segments.push((q, p.xy()))
                }
            } else {
                hit = Some(p.xy())
            }
            out.push(p);
        }
        if b.z < limit {
            out.push(b)
        }
        a = b;
    }
    out
}
impl Draft {
    fn surface(&mut self, body: usize, poly: &[V3], normal: V3, cut: bool) -> Result<()> {
        if poly.len() < 3 || normal.z <= ANGLE_TOL {
            return Ok(());
        }
        let mut v: Vec<_> = poly.iter().map(|p| p.xy()).collect();
        v.dedup();
        if v.first() == v.last() {
            v.pop();
        }
        if twice_area(&v) <= self.tol * self.tol {
            return Ok(());
        }
        let bounds = Bounds::of(poly)?;
        let slope = -normal.xy() / normal.z;
        let light = (0.80 + normal.dot(V3::new(-0.34, 0.52, 0.65)) * 0.23).clamp(0.45, 1.);
        require(self.patches.len() < MAX_PATCHES, LIMIT)?;
        self.patches.push(Patch {
            body,
            vertices: v,
            anchor: poly[0],
            slope,
            bounds,
            cut,
            light,
        });
        Ok(())
    }
    fn segment(&mut self, body: usize, mut a: V3, mut b: V3, limit: f64, cut: bool) -> Result<()> {
        if a.z > limit && b.z > limit {
            return Ok(());
        }
        if a.z > limit {
            a = mix_at(a, b, limit)
        }
        if b.z > limit {
            b = mix_at(b, a, limit)
        }
        if (b.xy() - a.xy()).len() > self.tol {
            require(self.lines.len() < MAX_PATCHES * 3, LIMIT)?;
            self.lines.push(Edge { body, a, b, cut });
        }
        Ok(())
    }
    fn planar(
        &mut self,
        body: usize,
        solid: &Boundary,
        mesh: &Mesh,
        side: u32,
        limit: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        let points: Vec<_> = solid.vertices().iter().map(|&v| view(v, side)).collect();
        let bounds = Bounds::of(&points)?;
        if limit <= bounds.lo.z + self.tol {
            return Ok(());
        }
        let clip = limit < bounds.hi.z - self.tol;
        let limit = if clip { limit } else { 2. * MAX_COORD };
        let mut cuts = Vec::new();
        for (i, face) in solid.faces().iter().enumerate() {
            if i.is_multiple_of(256) {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            }
            let n = view(face.normal, side);
            if !clip && n.z <= ANGLE_TOL {
                continue;
            }
            let mut push = |v: &[V3]| {
                if clip {
                    let poly = cut_polygon(v, limit, &mut cuts);
                    self.surface(body, &poly, n, false)
                } else {
                    self.surface(body, v, n, false)
                }
            };
            let at = |i: u32| points[i as usize];
            let v: Vec<_> = solid.loop_of(face).map(at).collect();
            // Retaining a simple convex quad saves a diagonal and two surface
            // queries for the common case of a rectangular wall or fitting.
            let convex = v.len() == 3
                || (v.len() == 4
                    && (0..4).all(|i| {
                        let a = v[(i + 1) % 4] - v[i];
                        let b = v[(i + 2) % 4] - v[(i + 1) % 4];
                        a.cross(b).dot(n) > 0.
                    }));
            if convex {
                push(&v)?
            } else {
                let ids: Vec<_> = solid.loop_of(face).collect();
                for tri in solid.triangles(face)? {
                    push(&tri.map(|j| at(ids[j as usize])))?;
                }
            }
        }
        for e in &mesh.edges {
            self.segment(body, view(e.a, side), view(e.b, side), limit, false)?;
        }
        self.caps(body, &cuts, limit, cancel)
    }

    fn curved(
        &mut self,
        body: usize,
        mesh: &Mesh,
        side: u32,
        limit: f64,
        cancel: &AtomicBool,
    ) -> Result<()> {
        let mut cuts = Vec::new();
        let mut contour = BTreeMap::new();
        let key = |p: V3| [p.x.to_bits(), p.y.to_bits(), p.z.to_bits()];
        require(mesh.indices.len() / 3 <= MAX_PATCHES, LIMIT)?;
        for i in 0..mesh.indices.len() / 3 {
            if i.is_multiple_of(256) {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            }
            let vertices = mesh.triangle(i).map(|p| view(p, side));
            let [a, b, c] = vertices;
            let n = (b - a).cross(c - a).unit()?;
            let poly = cut_polygon(&vertices, limit, &mut cuts);
            if n.z <= ANGLE_TOL || poly.len() < 3 {
                continue;
            }
            self.surface(body, &poly, n, false)?;
            for (a, b) in [(a, b), (b, c), (c, a)] {
                let k = if key(a) < key(b) {
                    (key(a), key(b))
                } else {
                    (key(b), key(a))
                };
                if contour.remove(&k).is_none() {
                    contour.insert(k, (a, b));
                }
            }
        }
        for pair in mesh.lines.as_chunks::<2>().0 {
            let to_point = |p: [f32; 3]| {
                view(
                    mesh.origin + V3::new(p[0] as f64, p[1] as f64, p[2] as f64),
                    side,
                )
            };
            let a = to_point(pair[0].position);
            let b = to_point(pair[1].position);
            let k = if key(a) < key(b) {
                (key(a), key(b))
            } else {
                (key(b), key(a))
            };
            contour.remove(&k);
            self.segment(body, a, b, limit, false)?;
        }
        for (a, b) in contour.into_values() {
            self.segment(body, a, b, limit, false)?;
        }
        self.caps(body, &cuts, limit, cancel)
    }

    /// The intersection consists of straight segments. Between two successive
    /// endpoint abscissas their order cannot change for an embedded boundary.
    /// Pair crossings by parity to preserve voids and disjoint components.
    fn caps(&mut self, body: usize, cuts: &[(V2, V2)], z: f64, cancel: &AtomicBool) -> Result<()> {
        if cuts.is_empty() {
            return Ok(());
        }
        let mut xs = Vec::with_capacity(cuts.len() * 2);
        let mut spans = Vec::with_capacity(cuts.len());
        for &(a, b) in cuts {
            self.segment(body, a.at(z), b.at(z), z, true)?;
            xs.extend([a.x, b.x]);
            if (a.x - b.x).abs() > self.tol {
                spans.push(if a.x < b.x { (a, b) } else { (b, a) });
            }
        }
        xs.sort_by(f64::total_cmp);
        xs.dedup_by(|a, b| (*a - *b).abs() <= self.tol);
        self.tests = self
            .tests
            .saturating_add(xs.len().saturating_mul(spans.len()));
        require(self.tests <= MAX_TESTS, LIMIT)?;
        let mut hits = Vec::new();
        for range in xs.windows(2) {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let (l, r) = (range[0], range[1]);
            let m = (l + r) * 0.5;
            hits.clear();
            for &(a, b) in &spans {
                if m < a.x || m >= b.x {
                    continue;
                }
                let y = |x: f64| a.y + (b.y - a.y) * ((x - a.x) / (b.x - a.x)).clamp(0., 1.);
                hits.push((y(m), y(l), y(r)));
            }
            require(
                hits.len().is_multiple_of(2),
                "Ambiguous section contour. Move the cut plane slightly.",
            )?;
            hits.sort_by(|a, b| a.0.total_cmp(&b.0));
            for pair in hits.as_chunks::<2>().0 {
                let (a, b) = (pair[0], pair[1]);
                if b.0 - a.0 <= self.tol {
                    continue;
                }
                let quad = [
                    V3::new(l, a.1, z),
                    V3::new(r, a.2, z),
                    V3::new(r, b.2, z),
                    V3::new(l, b.1, z),
                ];
                self.surface(body, &quad, V3::Z, true)?;
            }
        }
        Ok(())
    }
}

// A stackless bounding hierarchy over the projected surface footprints.
// Includes maximum depth so a hidden patch never clips something in front.
struct Branch {
    bounds: Bounds,
    index: Option<usize>,
    skip: usize,
}
fn build_index(patches: &[Patch], ids: &mut [usize], tree: &mut Vec<Branch>) {
    if ids.is_empty() {
        return;
    }
    let bounds = ids
        .iter()
        .map(|&i| patches[i].bounds)
        .reduce(Bounds::union)
        .unwrap();
    let i = tree.len();
    tree.push(Branch {
        bounds,
        index: None,
        skip: i + 1,
    });
    if ids.len() == 1 {
        tree[i].index = Some(ids[0]);
        return;
    }
    let axis = usize::from(bounds.span().y > bounds.span().x);
    let at = |id: usize| patches[id].bounds.center().axis(axis);
    let m = ids.len() / 2;
    ids.select_nth_unstable_by(m, |&i, &j| at(i).total_cmp(&at(j)).then(i.cmp(&j)));
    let (a, b) = ids.split_at_mut(m);
    build_index(patches, a, tree);
    build_index(patches, b, tree);
    tree[i].skip = tree.len();
}
fn overlaps(a: Bounds, b: Bounds, tol: f64) -> bool {
    a.hi.x + tol >= b.lo.x
        && b.hi.x + tol >= a.lo.x
        && a.hi.y + tol >= b.lo.y
        && b.hi.y + tol >= a.lo.y
        && a.hi.z + tol >= b.lo.z
}
fn candidates(
    tree: &[Branch],
    bounds: Bounds,
    tol: f64,
    ids: &mut Vec<usize>,
    budget: &mut usize,
) -> Result<()> {
    ids.clear();
    let mut i = 0;
    while i < tree.len() {
        let b = &tree[i];
        *budget += 1;
        require(*budget <= MAX_TESTS * 6, LIMIT)?;
        if !overlaps(b.bounds, bounds, tol) {
            i = b.skip;
            continue;
        }
        if let Some(index) = b.index {
            ids.push(index)
        }
        i += 1;
    }
    Ok(())
}

/// Sutherland–Hodgman split. Both pieces use the same crossing point.
fn split(poly: &[V2], half: impl Fn(V2) -> f64) -> (Vec<V2>, Vec<V2>) {
    let mut inside = Vec::with_capacity(poly.len() + 1);
    let mut outside = Vec::with_capacity(poly.len() + 1);
    let mut a = poly[poly.len() - 1];
    let mut u = half(a);
    for &b in poly {
        let v = half(b);
        if (u < 0.) != (v < 0.) {
            let t = (u / (u - v)).clamp(0., 1.);
            let crossing = a + (b - a) * t;
            inside.push(crossing);
            outside.push(crossing);
        }
        if v >= 0. {
            inside.push(b)
        } else {
            outside.push(b)
        }
        a = b;
        u = v;
    }
    inside.dedup();
    outside.dedup();
    (inside, outside)
}

/// Clip the footprint of B to the half-plane where B is closer than A.
/// Exact same-depth sheets use stable body order (cut fills win).
fn cover(a: &Patch, b: &Patch, tol: f64) -> Vec<V2> {
    let delta = |p| b.depth(p) - a.depth(p);
    let mut min = f64::INFINITY;
    let mut max = f64::NEG_INFINITY;
    for &p in &b.vertices {
        let d = delta(p);
        min = min.min(d);
        max = max.max(d);
    }
    if max <= tol {
        if min >= -tol && (b.cut, b.body) > (a.cut, a.body) {
            return b.vertices.clone();
        }
        return Vec::new();
    }
    if min >= -tol {
        return b.vertices.clone();
    }
    split(&b.vertices, delta).0
}
/// A convex polygon minus a convex polygon is partitioned into convex
/// pieces by the latter's successive oriented edge half-planes.
fn separate(a: &[V2], b: &[V2], tol: f64) -> bool {
    let mut q = *a.last().unwrap();
    for &p in a {
        let length = (p - q).len();
        if length > tol && b.iter().all(|&v| orient(q, p, v) <= length * tol) {
            return true;
        }
        q = p;
    }
    false
}
fn subtract(poly: Vec<V2>, clip: &[V2], out: &mut Vec<Vec<V2>>, tol: f64) {
    // Both sets of separating axes are required. Testing only the cutter
    // can split a disjoint polygon along the extension of a short edge.
    if separate(clip, &poly, tol) || separate(&poly, clip, tol) {
        out.push(poly);
        return;
    }
    let eps = tol * tol;
    let mut current = poly;
    let mut q = *clip.last().unwrap();
    for &p in clip {
        if p != q {
            let band = (p - q).len() * tol;
            let (inner, outer) = split(&current, |v| {
                let d = orient(q, p, v);
                if d.abs() <= band { 0. } else { d }
            });
            if twice_area(&outer) > eps {
                out.push(outer)
            }
            if twice_area(&inner) <= eps {
                return;
            }
            current = inner;
        }
        q = p;
    }
}

/// Parameter range on a segment within a convex footprint and behind its
/// plane. An edge on its own supporting face is never occluded by that face.
fn hidden(edge: Edge, patch: &Patch, tol: f64) -> Option<(f64, f64)> {
    let (a, b) = (edge.a, edge.b);
    let front = (patch.cut, patch.body) > (edge.cut, edge.body);
    if patch.bounds.hi.z < a.z.min(b.z) - tol {
        return None;
    }
    let (mut l, mut r) = (0_f64, 1_f64);
    let mut intersect = |x: f64, y: f64| {
        if x < 0. && y < 0. {
            return false;
        }
        if x < 0. {
            l = l.max(x / (x - y))
        }
        if y < 0. {
            r = r.min(x / (x - y))
        }
        r > l
    };
    let da = patch.depth(a.xy()) - a.z;
    let db = patch.depth(b.xy()) - b.z;
    let threshold = if front && da.abs() <= tol && db.abs() <= tol {
        -tol
    } else {
        tol
    };
    if !intersect(da - threshold, db - threshold) {
        return None;
    }
    let mut q = *patch.vertices.last().unwrap();
    for &p in &patch.vertices {
        let offset = tol * (p - q).len() * 0.05;
        if !intersect(orient(q, p, a.xy()) + offset, orient(q, p, b.xy()) + offset) {
            return None;
        }
        q = p;
    }
    Some((l, r))
}

/// Non-parallel visible planes can cross inside both footprints. Their
/// intersection is a line, clipped here to their convex overlap. The usual
/// edge interval pass below will remove portions hidden by a third body.
fn intersection_edge(a: &Patch, b: &Patch, tol: f64) -> Option<Edge> {
    if a.body == b.body
        || a.cut
        || b.cut
        || a.bounds.hi.z <= b.bounds.lo.z
        || b.bounds.hi.z <= a.bounds.lo.z
    {
        return None;
    }
    let normal = a.slope - b.slope;
    let squared = normal.len2();
    if squared <= ANGLE_TOL * ANGLE_TOL {
        return None;
    }
    let start = a.anchor.xy();
    let base = start + normal * ((b.depth(start) - a.anchor.z) / squared);
    let axis = normal.perp() / squared.sqrt();
    let (mut left, mut right) = (f64::NEG_INFINITY, f64::INFINITY);
    for shape in [a, b] {
        let mut prev = *shape.vertices.last()?;
        for &p in &shape.vertices {
            let side = p - prev;
            let cross = side.cross(axis);
            let h = orient(prev, p, base);
            if cross.abs() <= ANGLE_TOL * side.len() {
                if h <= tol * side.len() {
                    return None;
                }
            } else if cross > 0. {
                left = left.max(-h / cross)
            } else {
                right = right.min(-h / cross)
            }
            prev = p;
        }
    }
    if right - left <= tol || !left.is_finite() || !right.is_finite() {
        return None;
    }
    let point = |t| {
        let p = base + axis * t;
        p.at(a.depth(p))
    };
    Some(Edge {
        body: a.body.max(b.body),
        a: point(left),
        b: point(right),
        cut: false,
    })
}

impl Draft {
    fn resolve(mut self, cancel: &AtomicBool) -> Result<Drawing> {
        let mut out = Drawing::default();
        let mut tree = Vec::with_capacity(self.patches.len() * 2);
        let mut ids: Vec<_> = (0..self.patches.len()).collect();
        build_index(&self.patches, &mut ids, &mut tree);
        let eps = self.tol * self.tol;
        let mut budget = self.tests;
        let mut examined = 0usize;
        for (index, a) in self.patches.iter().enumerate() {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            candidates(&tree, a.bounds, self.tol, &mut ids, &mut budget)?;
            ids.sort_unstable_by(|&i, &j| {
                self.patches[j]
                    .bounds
                    .hi
                    .z
                    .total_cmp(&self.patches[i].bounds.hi.z)
                    .then(i.cmp(&j))
            });
            let mut fragments = vec![a.vertices.clone()];
            let mut next = Vec::new();
            for &i in &ids {
                if i == index {
                    continue;
                }
                let b = &self.patches[i];
                if b.bounds.hi.x <= a.bounds.lo.x
                    || b.bounds.lo.x >= a.bounds.hi.x
                    || b.bounds.hi.y <= a.bounds.lo.y
                    || b.bounds.lo.y >= a.bounds.hi.y
                {
                    continue;
                }
                if i > index
                    && let Some(edge) = intersection_edge(a, b, self.tol)
                {
                    require(self.lines.len() < MAX_PATCHES * 3, LIMIT)?;
                    self.lines.push(edge);
                }
                let cover = cover(a, b, self.tol);
                if twice_area(&cover) <= eps {
                    continue;
                }
                examined += fragments.len();
                require(
                    examined <= MAX_TESTS,
                    "The hidden surface work limit was reached. Isolate fewer bodies.",
                )?;
                require(
                    fragments.len() < 10000,
                    "Too many visible fragments on one drawing face.",
                )?;
                for (n, f) in fragments.drain(..).enumerate() {
                    if n.is_multiple_of(256) {
                        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                    }
                    subtract(f, &cover, &mut next, self.tol)
                }
                std::mem::swap(&mut fragments, &mut next);
                if fragments.is_empty() {
                    break;
                }
            }
            for f in fragments {
                out.add(a.body, if a.cut { 2 } else { 0 }, &f, a.light)?
            }
        }
        let mut spans = Vec::new();
        for edge in self.lines {
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            let a = edge.a.xy();
            let b = edge.b.xy();
            let d = b - a;
            let length = d.len();
            let bounds = Bounds {
                lo: edge.a.min(edge.b),
                hi: edge.a.max(edge.b),
            };
            candidates(&tree, bounds, self.tol, &mut ids, &mut budget)?;
            spans.clear();
            for &index in &ids {
                if let Some(interval) = hidden(edge, &self.patches[index], self.tol) {
                    spans.push(interval)
                }
            }
            spans.sort_unstable_by(|a, b| a.0.total_cmp(&b.0));
            let mut t = 0_f64;
            for (l, r) in spans.iter().copied().chain([(1., 1.)]) {
                if (l - t) * length > self.tol {
                    out.add(
                        edge.body,
                        if edge.cut { 3 } else { 1 },
                        &[a + d * t, a + d * l],
                        1.,
                    )?;
                }
                t = t.max(r);
                if t >= 1. {
                    break;
                }
            }
        }
        Ok(out)
    }
}
impl Scene {
    pub fn drawing(
        &self,
        mask: &[u8],
        side: u32,
        limit: f64,
        cancel: &AtomicBool,
    ) -> Result<Drawing> {
        require(
            side <= 5 && limit.is_finite() && limit.abs() <= MAX_COORD * 2.,
            "Invalid drawing plane.",
        )?;
        require(
            mask.len() == self.bodies.len() && mask.iter().all(|&x| x <= 1),
            "Invalid drawing visibility mask.",
        )?;
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        let mut draft = Draft {
            tol: ABS_TOL,
            ..Default::default()
        };
        let mut curved = 0;
        for (i, b) in self.bodies.iter().enumerate() {
            if mask[i] == 0 {
                continue;
            }
            draft.tol = draft.tol.max(b.solid.bounds().tol() * 2.);
        }
        for (i, b) in self.bodies.iter().enumerate() {
            if mask[i] == 0 {
                continue;
            }
            require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
            if let Some(boundary) = b.solid.planar() {
                draft
                    .planar(i, boundary, &b.mesh, side, limit, cancel)
                    .map_err(|e| e.at(i))?;
            } else {
                let bounds = b.solid.bounds();
                let (z0, z1) = (view(bounds.lo, side).z, view(bounds.hi, side).z);
                if limit <= z0.min(z1) + draft.tol {
                    continue;
                }
                let cut = if limit >= z0.max(z1) - draft.tol {
                    2. * MAX_COORD
                } else {
                    limit
                };
                draft
                    .curved(i, &b.mesh, side, cut, cancel)
                    .map_err(|e| e.at(i))?;
                curved += 1;
            }
        }
        let mut result = draft.resolve(cancel)?;
        result.curved = curved;
        Ok(result)
    }
}
