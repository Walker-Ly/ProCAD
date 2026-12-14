//! Facet body BVH. Triangle intersections are visual picking only. Distances
//! and areas reported by the inspector come from the defining geometry.
use crate::{
    datum::*,
    facet::Mesh,
    relay::{Body, Scene},
};
use std::sync::Arc;
#[derive(Debug)]
pub(crate) struct Tree {
    nodes: Vec<Branch>,
}
#[derive(Debug)]
struct Branch {
    bounds: Bounds,
    next: usize,
    body: Option<usize>,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Filter {
    Body,
    Face,
    Edge,
    Vertex,
}
#[derive(Clone, Copy, Debug)]
pub struct Ray {
    pub origin: V3,
    pub direction: V3,
    pub radius: f64,
    pub max_z: f64,
}
#[derive(Clone, Copy, Debug)]
pub struct Hit {
    pub body: usize,
    pub element: u32,
    pub position: V3,
    pub depth: f64,
}
impl Tree {
    pub(crate) fn new(bodies: &[Arc<Body>]) -> Self {
        let mut tree = Tree {
            nodes: Vec::with_capacity(bodies.len() * 2),
        };
        let mut indices: Vec<_> = (0..bodies.len()).collect();
        if !indices.is_empty() {
            tree.push(bodies, &mut indices);
        }
        tree
    }
    fn push(&mut self, bodies: &[Arc<Body>], indices: &mut [usize]) {
        let bounds = |i: usize| bodies[i].solid.bounds();
        let b = indices
            .iter()
            .fold(bounds(indices[0]), |b, &i| b.union(bounds(i)));
        let start = self.nodes.len();
        self.nodes.push(Branch {
            bounds: b,
            next: start + 1,
            body: None,
        });
        if indices.len() == 1 {
            self.nodes[start].body = Some(indices[0]);
            return;
        }
        let span = b.span();
        let axis = if span.x >= span.y && span.x >= span.z {
            0
        } else if span.y >= span.z {
            1
        } else {
            2
        };
        let mid = indices.len() / 2;
        let key = |i| bounds(i).center().axis(axis);
        indices.select_nth_unstable_by(mid, |&a, &b| key(a).total_cmp(&key(b)));
        let (left, right) = indices.split_at_mut(mid);
        self.push(bodies, left);
        self.push(bodies, right);
        self.nodes[start].next = self.nodes.len();
    }
}
impl Ray {
    fn overlaps(self, b: Bounds, limit: f64) -> bool {
        let mut lo = 0f64;
        let mut hi = limit;
        if b.lo.z > self.max_z {
            return false;
        }
        for i in 0..3 {
            let a = b.lo.axis(i) - self.origin.axis(i) - self.radius;
            let c = b.hi.axis(i) - self.origin.axis(i) + self.radius;
            let d = self.direction.axis(i);
            if d == 0. {
                if a > 0. || c < 0. {
                    return false;
                }
                continue;
            }
            let u = a / d;
            let v = c / d;
            lo = lo.max(u.min(v));
            hi = hi.min(u.max(v));
            if lo > hi {
                return false;
            }
        }
        true
    }
    fn triangle(self, [a, b, c]: [V3; 3]) -> Option<f64> {
        let e = b - a;
        let f = c - a;
        let p = self.direction.cross(f);
        let det = e.dot(p);
        if det.abs() <= ANGLE_TOL * e.len() * f.len() {
            return None;
        }
        let t = self.origin - a;
        let u = t.dot(p) / det;
        if !(0.0..=1.0).contains(&u) {
            return None;
        }
        let q = t.cross(e);
        let v = self.direction.dot(q) / det;
        if v < 0. || u + v > 1. {
            return None;
        }
        let d = f.dot(q) / det;
        (d > 0.).then_some(d)
    }
    fn scan(self, mesh: &Mesh, filter: Filter, mut consider: impl FnMut(u32, V3, f64)) {
        match filter {
            Filter::Vertex => {
                for (i, &p) in mesh.corners.iter().enumerate() {
                    consider(i as u32, p, (p - self.origin).dot(self.direction));
                }
            }
            Filter::Edge => {
                for pair in mesh.lines.as_chunks::<2>().0 {
                    let [a, b] = pair.map(|g| {
                        let [x, y, z] = g.position;
                        mesh.origin + V3::new(x as f64, y as f64, z as f64)
                    });
                    let dir = b - a;
                    let v = a - self.origin;
                    let proj = dir - self.direction * dir.dot(self.direction);
                    let u = if proj.len2() == 0. {
                        0.
                    } else {
                        (-v.dot(proj) / proj.len2()).clamp(0., 1.)
                    };
                    let p = a + dir * u;
                    consider(pair[0].edge, p, (p - self.origin).dot(self.direction));
                }
            }
            Filter::Body | Filter::Face => {
                for i in 0..mesh.indices.len() / 3 {
                    if let Some(d) = self.triangle(mesh.triangle(i)) {
                        let face = mesh.vertices[mesh.indices[3 * i] as usize].face;
                        consider(face, self.origin + self.direction * d, d);
                    }
                }
            }
        }
    }
}
impl Scene {
    pub fn pick(&self, mut ray: Ray, visible: &[u8], filter: Filter) -> Option<Hit> {
        if visible.len() != self.bodies.len()
            || !ray.direction.valid()
            || !ray.origin.max_abs().is_finite()
            || !valid(ray.radius)
            || ray.radius < 0.
            || ray.max_z.is_nan()
        {
            return None;
        }
        ray.direction = ray.direction.unit().ok()?;
        let mut hit = None;
        let mut limit = f64::INFINITY;
        let mut i = 0;
        while i < self.tree.nodes.len() {
            let node = &self.tree.nodes[i];
            if !ray.overlaps(node.bounds, limit) {
                i = node.next;
                continue;
            }
            i += 1;
            let Some(index) = node.body else { continue };
            if visible[index] == 0 {
                continue;
            }
            ray.scan(&self.bodies[index].mesh, filter, |element, p, depth| {
                if depth <= 0. || depth >= limit || p.z > ray.max_z {
                    return;
                }
                if matches!(filter, Filter::Vertex | Filter::Edge)
                    && (p - ray.origin - ray.direction * depth).len2() > ray.radius * ray.radius
                {
                    return;
                }
                hit = Some(Hit {
                    body: index,
                    element,
                    position: p,
                    depth,
                });
                limit = depth;
            });
        }
        hit
    }
}
