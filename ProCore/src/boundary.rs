//! Loop. Indexed planar boundary. Constructors are crate-private: manifold
//! incidence alone cannot prove an arbitrary input surface is embedded.
use crate::{Error, Result, datum::*, profile, require};
use std::collections::HashMap;

pub const MAX_FACES: usize = 100_000;
const NO_EDGE: u32 = u32::MAX;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct HalfEdge {
    pub start: u32,
    pub twin: u32,
    pub next: u32,
    pub face: u32,
}
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Face {
    pub first: u32,
    pub count: u32,
    pub normal: V3,
    pub area: f64,
}
#[derive(Clone, Debug)]
pub struct Boundary {
    vertices: Vec<V3>,
    edges: Vec<HalfEdge>,
    faces: Vec<Face>,
    bounds: Bounds,
    area: f64,
    volume: f64,
    shells: u32,
}

#[derive(Default)]
pub(crate) struct Builder {
    pub vertices: Vec<V3>,
    starts: Vec<u32>,
    corners: Vec<u32>,
}
impl Builder {
    pub fn with_capacity(vertices: usize, faces: usize) -> Self {
        Self {
            vertices: Vec::with_capacity(vertices),
            starts: Vec::with_capacity(faces),
            corners: Vec::with_capacity(faces * 4),
        }
    }
    pub fn face(&mut self, ids: impl IntoIterator<Item = u32>) {
        self.starts.push(self.corners.len() as u32);
        self.corners.extend(ids);
    }
    pub fn finish(mut self) -> Result<Boundary> {
        let bounds = Bounds::of(&self.vertices)?;
        let tol = bounds.tol();
        require(
            (4..=MAX_FACES).contains(&self.starts.len()) && self.corners.len() <= MAX_FACES * 6,
            "Boundary exceeds face budget or is incomplete.",
        )?;
        let n = self.corners.len();
        let mut faces = Vec::with_capacity(self.starts.len());
        let mut edges: Vec<HalfEdge> = Vec::with_capacity(n);
        let mut open = HashMap::<(u32, u32), u32>::with_capacity(n / 2);
        let mut incidence = vec![0u32; self.vertices.len()];
        let mut outgoing = vec![NO_EDGE; self.vertices.len()];
        let mut area = Sum::default();
        let mut volume = Sum::default();
        let reference = bounds.center();
        self.starts.push(n as u32);
        for (fi, range) in self.starts.windows(2).enumerate() {
            let first = range[0];
            let count = range[1] - first;
            require(
                (3..=profile::MAX_PROFILE as u32).contains(&count),
                "Invalid face loop.",
            )?;
            let ids = &self.corners[first as usize..range[1] as usize];
            require(
                ids.iter().all(|&i| (i as usize) < self.vertices.len()),
                "Face index outside vertex arena.",
            )?;
            let at = |i: u32| self.vertices[i as usize];
            let origin = at(ids[0]);
            let mut twice = [Sum::default(); 3];
            for (offset, &a) in ids.iter().enumerate() {
                let j = (offset + 1) % ids.len();
                let b = ids[j];
                let side = at(b) - at(a);
                require(side.len() > tol, "Boundary edge below model resolution.")?;
                let cross = (at(a) - origin).cross(at(b) - origin);
                twice[0].add(cross.x);
                twice[1].add(cross.y);
                twice[2].add(cross.z);
                let index = edges.len() as u32;
                let twin = if let Some(&t) = open.get(&(b, a)) {
                    require(
                        edges[t as usize].twin == NO_EDGE,
                        "More than two faces meet an edge.",
                    )?;
                    edges[t as usize].twin = index;
                    t
                } else {
                    require(
                        open.insert((a, b), index).is_none(),
                        "Duplicate oriented edge. Check for edge-only contact.",
                    )?;
                    NO_EDGE
                };
                incidence[a as usize] += 1;
                outgoing[a as usize] = index;
                edges.push(HalfEdge {
                    start: a,
                    next: first + j as u32,
                    twin,
                    face: fi as u32,
                });
            }
            let vector = V3::new(twice[0].get(), twice[1].get(), twice[2].get()) * 0.5;
            let measure = vector.len();
            require(measure > tol * tol, "Degenerate planar face.")?;
            let normal = vector / measure;
            require(
                ids.iter()
                    .all(|&i| (at(i) - origin).dot(normal).abs() <= tol),
                "Face is not planar within tolerance.",
            )?;
            area.add(measure);
            volume.add((origin - reference).dot(vector));
            faces.push(Face {
                first,
                count,
                normal,
                area: measure,
            });
        }
        require(
            edges.iter().all(|e| e.twin != NO_EDGE),
            "Open edge in boundary.",
        )?;
        // A pair of otherwise closed solids can meet at a single vertex.
        // The link must consist of one cycle, not two disjoint fans.
        for (&first, &degree) in outgoing.iter().zip(&incidence) {
            require(
                first != NO_EDGE && degree >= 3,
                "Unused or dangling boundary vertex.",
            )?;
            let mut e = first;
            for i in 0..degree {
                e = edges[edges[e as usize].twin as usize].next;
                require(
                    (e == first) == (i + 1 == degree),
                    "Non-manifold point contact at boundary vertex.",
                )?;
            }
        }
        let volume = volume.get() / 3.;
        let area = area.get();
        require(
            area.is_finite() && volume.is_finite() && volume > tol * area / 8.,
            "Inverted or unresolved solid volume.",
        )?;
        let mut visited = vec![false; faces.len()];
        let mut stack = Vec::new();
        let mut shells = 0;
        for f in 0..faces.len() {
            if visited[f] {
                continue;
            }
            shells += 1;
            stack.push(f);
            while let Some(fi) = stack.pop() {
                if std::mem::replace(&mut visited[fi], true) {
                    continue;
                }
                let face = faces[fi];
                for e in &edges[face.first as usize..(face.first + face.count) as usize] {
                    let other = edges[e.twin as usize].face as usize;
                    if !visited[other] {
                        stack.push(other);
                    }
                }
            }
        }
        Ok(Boundary {
            vertices: self.vertices,
            edges,
            faces,
            bounds,
            area,
            volume,
            shells,
        })
    }
}
impl Boundary {
    pub fn vertices(&self) -> &[V3] {
        &self.vertices
    }
    pub fn half_edges(&self) -> &[HalfEdge] {
        &self.edges
    }
    pub fn faces(&self) -> &[Face] {
        &self.faces
    }
    pub fn bounds(&self) -> Bounds {
        self.bounds
    }
    pub fn area(&self) -> f64 {
        self.area
    }
    pub fn volume(&self) -> f64 {
        self.volume
    }
    pub fn shells(&self) -> u32 {
        self.shells
    }
    pub fn loop_of(&self, f: &Face) -> impl Iterator<Item = u32> + '_ {
        self.edges[f.first as usize..(f.first + f.count) as usize]
            .iter()
            .map(|e| e.start)
    }
    pub fn check_volume(&self, reference: f64) -> Result<()> {
        let tol = reference.abs() * 1e-10 + self.area * self.bounds.tol() * 0.5;
        require(
            reference.is_finite() && reference > 0. && (self.volume - reference).abs() <= tol,
            "Solid volume disagrees with its construction.",
        )
    }
    /// Only for positively oriented, construction-validated planar loops.
    pub(crate) fn triangles(&self, f: &Face) -> Result<Vec<[u32; 3]>> {
        let points: Vec<_> = self.loop_of(f).map(|i| self.vertices[i as usize]).collect();
        let origin = points[0];
        let u = (points[1] - origin).unit()?;
        let v = f.normal.cross(u);
        let projection: Vec<_> = points
            .iter()
            .map(|&p| V2::new(u.dot(p - origin), v.dot(p - origin)))
            .collect();
        let triangles = profile::triangulate(&projection, self.bounds.tol())?;
        let mut area = Sum::default();
        for t in &triangles {
            let [a, b, c] = t.map(|i| projection[i as usize]);
            let twice = orient(a, b, c);
            require(twice > 0., "Degenerate or inverted cap triangle.")?;
            area.add(twice * 0.5);
        }
        if (area.get() - f.area).abs() > f.area * 1e-9 + self.bounds.tol().powi(2) {
            return Err(Error::new("Cap triangulation area mismatch."));
        }
        Ok(triangles)
    }
}

impl Boundary {
    pub(crate) fn byte_size(&self) -> usize {
        self.vertices.capacity() * size_of::<V3>()
            + self.edges.capacity() * size_of::<HalfEdge>()
            + self.faces.capacity() * size_of::<Face>()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn tetra() -> Builder {
        let mut b = Builder {
            vertices: vec![V3::ZERO, V3::X, V3::Y, V3::Z],
            ..Default::default()
        };
        b.face([0, 2, 1]);
        b.face([0, 1, 3]);
        b.face([0, 3, 2]);
        b.face([1, 2, 3]);
        b
    }
    #[test]
    fn oriented_tetrahedron() {
        let b = tetra().finish().unwrap();
        assert!((b.volume() - 1. / 6.).abs() < 1e-14 && b.shells() == 1);
        for f in b.faces() {
            assert_eq!(b.triangles(f).unwrap().len(), 1)
        }
        for (i, e) in b.half_edges().iter().enumerate() {
            assert_eq!(b.half_edges()[e.twin as usize].twin, i as u32);
        }
    }
    #[test]
    fn bad_topology() {
        let mut b = tetra();
        b.face([0, 1, 2]);
        assert!(b.finish().is_err());
        let mut b = tetra();
        b.corners.swap(0, 1);
        assert!(b.finish().is_err());
        let mut b = tetra();
        b.corners[3] = 9;
        assert!(b.finish().is_err());
        let mut b = tetra();
        b.vertices.push(V3::X);
        assert!(b.finish().is_err());
        let mut b = tetra();
        for f in b.corners.chunks_mut(3) {
            f.reverse()
        }
        assert!(b.finish().is_err());
    }
}
