//! Exact-coordinate CSG for finite unions of axis-aligned boxes.
//! Occupancy lives on half-open intervals between *input* breakpoints.
//! No voxel resolution, midpoint tests or fuzzy breakpoint merging.
use crate::{
    Error, Result,
    boundary::{Boundary, Builder, MAX_FACES},
    datum::*,
    require,
};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};

const CELL_BUDGET: usize = 2_000_000;
const BOX_BUDGET: usize = 100_000;
const QUADS: [[usize; 4]; 6] = [
    [0, 4, 6, 2],
    [1, 3, 7, 5],
    [0, 1, 5, 4],
    [2, 6, 7, 3],
    [0, 2, 3, 1],
    [4, 5, 7, 6],
];

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Boolean {
    Union,
    Difference,
    Intersection,
}

pub(crate) fn construct(
    a: &[Bounds],
    b: &[Bounds],
    op: Boolean,
    cancel: &AtomicBool,
) -> Result<(Boundary, Vec<Bounds>)> {
    require(
        a.len() + b.len() <= BOX_BUDGET && !a.is_empty(),
        "Invalid orthogonal operand count.",
    )?;
    let mut grid = [Vec::new(), Vec::new(), Vec::new()];
    for &bx in a.iter().chain(b) {
        require(
            bx.lo.valid() && bx.hi.valid(),
            "Box coordinate outside model range.",
        )?;
        for (i, axis) in grid.iter_mut().enumerate() {
            require(
                bx.lo.axis(i) < bx.hi.axis(i),
                "Box must have three positive dimensions.",
            )?;
            axis.push(bx.lo.axis(i));
            axis.push(bx.hi.axis(i));
        }
    }
    let mut dims = [0; 3];
    let mut count = 1usize;
    for (i, axis) in grid.iter_mut().enumerate() {
        axis.sort_unstable_by(|x, y| x.partial_cmp(y).unwrap());
        axis.dedup();
        let tol = tolerance(axis[0].abs().max(axis[axis.len() - 1].abs()));
        require(
            axis.windows(2).all(|p| p[1] - p[0] > tol),
            "Distinct Boolean planes are below model resolution.",
        )?;
        dims[i] = axis.len() - 1;
        count = count
            .checked_mul(dims[i])
            .ok_or(Error::new("Boolean grid size overflow."))?;
    }
    require(
        count <= CELL_BUDGET,
        "Boolean partition exceeds two million cells. Split this operation.",
    )?;
    let mut cells = vec![0u8; count];
    let [nx, ny, nz] = dims;
    let locate = |p: V3| -> [usize; 3] {
        std::array::from_fn(|i| grid[i].partition_point(|&x| x < p.axis(i)))
    };
    let mut writes = 0;
    for (boxes, mask) in [(a, 1), (b, 2)] {
        for &bx in boxes {
            let [x0, y0, z0] = locate(bx.lo);
            let [x1, y1, z1] = locate(bx.hi);
            writes += (x1 - x0) * (y1 - y0) * (z1 - z0);
            require(
                writes <= 8 * CELL_BUDGET,
                "Excessive overlapping Boolean intervals.",
            )?;
            for z in z0..z1 {
                require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
                for y in y0..y1 {
                    let row = (z * ny + y) * nx;
                    for c in &mut cells[row + x0..row + x1] {
                        *c |= mask;
                    }
                }
            }
        }
    }
    let mut occupied = 0;
    for c in &mut cells {
        *c = u8::from(match op {
            Boolean::Union => *c != 0,
            Boolean::Intersection => *c == 3,
            Boolean::Difference => *c == 1,
        });
        occupied += *c as usize;
    }
    require(
        occupied > 0,
        "Boolean result is empty. No positive-volume material remains.",
    )?;
    let point = |x, y, z| V3::new(grid[0][x], grid[1][y], grid[2][z]);
    let mut boundary = Builder::with_capacity(occupied.min(8192) * 4, occupied.min(8192) * 6);
    let mut indices = HashMap::new();
    let mut boxes = Vec::new();
    let mut face_count = 0;
    let mut volume = Sum::default();
    for z in 0..nz {
        require(!cancel.load(Ordering::Relaxed), "Canceled.")?;
        for y in 0..ny {
            let row = (z * ny + y) * nx;
            let mut run = 0;
            for x in 0..nx {
                let i = row + x;
                if cells[i] == 0 {
                    continue;
                }
                let emit = [
                    x == 0 || cells[i - 1] == 0,
                    x + 1 == nx || cells[i + 1] == 0,
                    y == 0 || cells[i - nx] == 0,
                    y + 1 == ny || cells[i + nx] == 0,
                    z == 0 || cells[i - nx * ny] == 0,
                    z + 1 == nz || cells[i + nx * ny] == 0,
                ];
                if emit[0] {
                    run = x;
                }
                if emit[1] {
                    let bx = Bounds {
                        lo: point(run, y, z),
                        hi: point(x + 1, y + 1, z + 1),
                    };
                    volume.add(bx.volume());
                    require(
                        boxes.len() < BOX_BUDGET,
                        "Boolean decomposition exceeds interval budget.",
                    )?;
                    boxes.push(bx);
                }
                for (visible, corners) in emit.into_iter().zip(QUADS) {
                    if !visible {
                        continue;
                    }
                    face_count += 1;
                    require(
                        face_count <= MAX_FACES,
                        "Boolean boundary exceeds face budget.",
                    )?;
                    let ids = corners.map(|bits| {
                        let u = x + (bits & 1);
                        let v = y + ((bits >> 1) & 1);
                        let w = z + (bits >> 2);
                        let key = ((w * (ny + 1) + v) * (nx + 1) + u) as u32;
                        *indices.entry(key).or_insert_with(|| {
                            let id = boundary.vertices.len() as u32;
                            boundary.vertices.push(point(u, v, w));
                            id
                        })
                    });
                    boundary.face(ids);
                }
            }
        }
    }
    let shell = boundary.finish()?;
    shell.check_volume(volume.get())?;
    Ok((shell, boxes))
}

#[cfg(test)]
mod tests {
    use super::*;
    // Independent link oracle: the occupied and exterior octants incident on
    // every lattice vertex each have one face-connected component (or none).
    fn connected(mut mask: u8) -> bool {
        if mask == 0 {
            return true;
        }
        let mut reached = 1 << mask.trailing_zeros();
        mask ^= reached;
        loop {
            let before = mask;
            for i in 0..8 {
                if reached & (1 << i) == 0 {
                    continue;
                }
                for d in [1, 2, 4] {
                    let m = 1 << (i ^ d);
                    reached |= mask & m;
                    mask &= !m;
                }
            }
            if before == mask {
                return mask == 0;
            }
        }
    }
    fn oracle(mask: u8) -> bool {
        if mask == 0 {
            return false;
        }
        for z in 0..=2 {
            for y in 0..=2 {
                for x in 0..=2 {
                    let mut link = 0;
                    for i in 0..8 {
                        let (u, v, w) = (x + (i & 1) - 1, y + ((i >> 1) & 1) - 1, z + (i >> 2) - 1);
                        if (0..2).contains(&u)
                            && (0..2).contains(&v)
                            && (0..2).contains(&w)
                            && mask & (1 << (u + 2 * v + 4 * w)) != 0
                        {
                            link |= 1 << i;
                        }
                    }
                    if !connected(link) || !connected(!link) {
                        return false;
                    }
                }
            }
        }
        true
    }
    #[test]
    fn exhaustive_local_topology() {
        for mask in 0..=255u8 {
            let mut cells = Vec::new();
            let mut area = 0.;
            for i in 0..8 {
                if mask & (1 << i) == 0 {
                    continue;
                }
                let lo = V3::new((i & 1) as f64, ((i >> 1) & 1) as f64, (i >> 2) as f64);
                cells.push(Bounds {
                    lo,
                    hi: lo + V3::new(1., 1., 1.),
                });
                area += 6.;
                for d in [1, 2, 4] {
                    if mask & (1 << (i ^ d)) != 0 {
                        area -= 1.;
                    }
                }
            }
            let result = construct(&cells, &[], Boolean::Union, &AtomicBool::new(false));
            assert_eq!(
                result.is_ok(),
                oracle(mask),
                "mask {mask:08b} {:?}",
                result.as_ref().err()
            );
            if let Ok((b, _)) = result {
                assert!((b.volume() - cells.len() as f64).abs() < 1e-12);
                assert_eq!(b.area(), area);
            }
        }
    }
    #[test]
    fn enclosed_void_contact_and_coincidence() {
        let v = |n| V3::new(n, n, n);
        let outer = Bounds {
            lo: v(0.),
            hi: v(10.),
        };
        let inner = Bounds {
            lo: v(1.),
            hi: v(9.),
        };
        let run = |b, op| construct(&[outer], &[b], op, &AtomicBool::new(false));
        let (hollow, _) = run(inner, Boolean::Difference).unwrap();
        assert_eq!(hollow.shells(), 2);
        assert_eq!(hollow.volume(), 488.);
        assert_eq!(hollow.area(), 984.);
        assert!(run(outer, Boolean::Difference).is_err());
        assert_eq!(run(outer, Boolean::Intersection).unwrap().0.volume(), 1000.);
        assert_eq!(run(outer, Boolean::Union).unwrap().0.volume(), 1000.);
        let tangent = Bounds {
            lo: V3::X * 10.,
            hi: v(10.) + V3::X * 10.,
        };
        assert!(run(tangent, Boolean::Intersection).is_err());
        assert_eq!(run(tangent, Boolean::Union).unwrap().0.volume(), 2000.);
        let near = Bounds {
            lo: V3::X * (10. - 1e-9),
            ..tangent
        };
        assert!(run(near, Boolean::Union).is_err());
    }
}
