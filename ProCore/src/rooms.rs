//! Enclosure. Clear interior areas between rectilinear wall footprints.
//! Door and window voids are treated as closed for room separation.
use crate::{
    Error, Result,
    datum::*,
    profile::{MAX_PROFILE, Profile},
    relay::{Recipe, Scene},
    require,
};
use std::collections::HashMap;

pub struct Room {
    pub area: f64,
    pub perimeter: f64,
    pub center: V2,
    pub loop_xy: Vec<V2>,
}

/// Follow the exposed directed cell sides. Multiple loops mean the space
/// includes an island. Report its net area but do not create a hole-free slab.
fn outline(mut boundary: HashMap<u32, u32>, x: &[f64], y: &[f64]) -> Result<Vec<V2>> {
    let n = boundary.len();
    let Some(&first) = boundary.keys().min() else {
        return Ok(Vec::new());
    };
    let mut a = first;
    let mut ids = Vec::with_capacity(n);
    for _ in 0..n {
        ids.push(a);
        let Some(next) = boundary.remove(&a) else {
            return Ok(Vec::new());
        };
        a = next;
    }
    if a != first {
        return Ok(Vec::new());
    }
    let mut pts = Vec::new();
    let stride = x.len() as u32;
    for i in 0..n {
        let p = ids[(i + n - 1) % n];
        let v = ids[i];
        let q = ids[(i + 1) % n];
        if p % stride == q % stride || p / stride == q / stride {
            continue;
        }
        pts.push(V2::new(x[(v % stride) as usize], y[(v / stride) as usize]));
    }
    if pts.len() > MAX_PROFILE {
        return Ok(Vec::new());
    }
    Ok(Profile::new(pts)?.into_points())
}

impl Scene {
    pub fn rooms(&self, mask: &[u8]) -> Result<Vec<Room>> {
        require(mask.len() == self.bodies.len(), "Room scope mismatch.")?;
        let mut walls = Vec::new();
        let mut x = Vec::new();
        let mut y = Vec::new();
        for (i, &include) in mask.iter().enumerate() {
            if include == 0 {
                continue;
            }
            require(
                matches!(self.nodes[i].recipe, Recipe::Wall(..))
                    && self.bodies[i].solid.is_orthogonal(),
                "Room tracing requires axis-aligned walls. Isolate an orthogonal level.",
            )?;
            let b = self.bodies[i].solid.bounds();
            x.extend([b.lo.x, b.hi.x]);
            y.extend([b.lo.y, b.hi.y]);
            walls.push(b);
        }
        require(
            !walls.is_empty(),
            "No visible construction walls on this level.",
        )?;
        for axis in [&mut x, &mut y] {
            axis.sort_unstable_by(f64::total_cmp);
            axis.dedup();
            let tol = tolerance(axis[0].abs().max(axis[axis.len() - 1].abs()));
            require(
                axis.windows(2).all(|p| p[1] - p[0] > tol),
                "Wall planes are below room-tracing resolution.",
            )?;
        }
        let w = x.len() - 1;
        let h = y.len() - 1;
        require(
            w * h <= 1_000_000,
            "Room partition exceeds one million cells.",
        )?;
        // 0 unvisited, 1 material, 2 reachable from boundary or visited.
        let mut cells = vec![0u8; w * h];
        let mut writes = 0;
        for b in &walls {
            let x0 = x.partition_point(|&v| v < b.lo.x);
            let x1 = x.partition_point(|&v| v < b.hi.x);
            let y0 = y.partition_point(|&v| v < b.lo.y);
            let y1 = y.partition_point(|&v| v < b.hi.y);
            writes += (x1 - x0) * (y1 - y0);
            require(
                writes <= 8_000_000,
                "Room layout has too much overlapping stock.",
            )?;
            for row in y0..y1 {
                cells[row * w + x0..row * w + x1].fill(1);
            }
        }
        let mut rooms = Vec::new();
        let mut work = Vec::new();
        for i in 0..cells.len() {
            if cells[i] != 0 {
                continue;
            }
            let mut area = Sum::default();
            let mut perimeter = Sum::default();
            let mut boundary = HashMap::new();
            let mut outside = false;
            let mut regular = true;
            let mut anchor = V2::ZERO;
            let mut largest = 0.;
            work.push(i);
            cells[i] = 2;
            while let Some(j) = work.pop() {
                let u = j % w;
                let v = j / w;
                let dx = x[u + 1] - x[u];
                let dy = y[v + 1] - y[v];
                let a = dx * dy;
                area.add(a);
                if a > largest {
                    largest = a;
                    anchor = V2::new(x[u] + 0.5 * dx, y[v] + 0.5 * dy);
                }
                let bl = (v * (w + 1) + u) as u32;
                let br = bl + 1;
                let tl = bl + (w + 1) as u32;
                let tr = tl + 1;
                for (edge, k, start, end, len) in [
                    (u == 0, j.wrapping_sub(1), tl, bl, dy),
                    (u + 1 == w, j + 1, br, tr, dy),
                    (v == 0, j.wrapping_sub(w), bl, br, dx),
                    (v + 1 == h, j + w, tr, tl, dx),
                ] {
                    if edge {
                        outside = true;
                        continue;
                    }
                    match cells[k] {
                        0 => {
                            work.push(k);
                            cells[k] = 2;
                        }
                        1 => {
                            perimeter.add(len);
                            if !outside && boundary.insert(start, end).is_some() {
                                regular = false;
                            }
                        }
                        _ => {}
                    }
                }
            }
            if outside {
                continue;
            }
            require(rooms.len() < 4096, "Room limit exceeded.")?;
            let area = area.get();
            let perimeter = perimeter.get();
            let pts = if regular {
                outline(boundary, &x, &y)?
            } else {
                Vec::new()
            };
            if !pts.is_empty() {
                let profile = Profile::new(pts.clone())?;
                let total: f64 = (0..pts.len())
                    .map(|i| (pts[(i + 1) % pts.len()] - pts[i]).len())
                    .sum();
                require(
                    (profile.area() - area).abs() <= 1e-9 * area
                        && (total - perimeter).abs() <= 1e-9 * perimeter,
                    "Room outline disagrees with cell measurements.",
                )?;
            }
            if area <= 0. || perimeter <= 0. {
                return Err(Error::new("Unresolved room."));
            }
            rooms.push(Room {
                area,
                perimeter,
                center: anchor,
                loop_xy: pts,
            });
        }
        Ok(rooms)
    }
}
