//! PlanLift. A single pass over a grayscale raster identifies both horizontal
//! and vertical runs. Uniform 16-byte spans with unchanged vertical occupancy
//! skip per-column work. Merging is local to the previous scanline.
use crate::{Result, require};
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Segment {
    pub ax: f64,
    pub ay: f64,
    pub bx: f64,
    pub by: f64,
}
#[derive(Clone, Copy)]
struct Band {
    first: usize,
    last: usize,
    start: usize,
    end: usize,
}

#[inline]
fn unchanged(row: &[u8], above: &[u8], threshold: u8) -> Option<bool> {
    #[cfg(all(target_arch = "aarch64", target_feature = "neon"))]
    {
        use std::arch::aarch64::*;
        let (Ok(a), Ok(b)) = (<&[u8; 16]>::try_from(row), <&[u8; 16]>::try_from(above)) else {
            return None;
        };
        // SAFETY: both references span exactly 16 initialized, readable bytes.
        // The target has NEON and vld1q_u8 supports unaligned byte loads.
        unsafe {
            let x = vld1q_u8(a.as_ptr());
            let y = vld1q_u8(b.as_ptr());
            if vminvq_u8(vminq_u8(x, y)) >= threshold {
                return Some(false);
            }
            if vmaxvq_u8(vmaxq_u8(x, y)) < threshold {
                return Some(true);
            }
        }
    }
    #[cfg(not(all(target_arch = "aarch64", target_feature = "neon")))]
    let _ = (row, above, threshold);
    None
}

pub fn detect(
    pixels: &[u8],
    width: usize,
    height: usize,
    threshold: u8,
    fast: bool,
) -> Result<Vec<Segment>> {
    require(
        (8..=2048).contains(&width)
            && (8..=2048).contains(&height)
            && pixels.len() == width * height,
        "Invalid scan buffer.",
    )?;
    let minimum = 10.max(width.max(height) / 24);
    let mut cols = vec![None; width];
    let mut runs = [Vec::<(usize, usize, usize)>::new(), Vec::new()];
    let mut record = |axis: usize, row: usize, start: usize, end: usize| {
        if end - start >= minimum {
            runs[axis].push((row, start, end));
        }
    };
    for y in 0..height {
        let row = &pixels[y * width..(y + 1) * width];
        let mut start = None;
        let mut x = 0;
        while x < width {
            if fast && y > 0 && x + 16 <= width {
                let prev = (y - 1) * width + x;
                if let Some(dark) = unchanged(&row[x..x + 16], &pixels[prev..prev + 16], threshold)
                {
                    if dark {
                        start.get_or_insert(x);
                    } else if let Some(a) = start.take() {
                        record(0, y, a, x);
                    }
                    x += 16;
                    continue;
                }
            }
            let end = (x + 16).min(width);
            while x < end {
                if row[x] < threshold {
                    start.get_or_insert(x);
                    cols[x].get_or_insert(y);
                } else {
                    if let Some(a) = start.take() {
                        record(0, y, a, x);
                    }
                    if let Some(a) = cols[x].take() {
                        record(1, x, a, y);
                    }
                }
                x += 1;
            }
        }
        if let Some(a) = start {
            record(0, y, a, width);
        }
    }
    for (x, item) in cols.into_iter().enumerate() {
        if let Some(a) = item {
            record(1, x, a, height);
        }
    }
    let mut out = Vec::new();
    for (axis, mut lines) in runs.into_iter().enumerate() {
        let rows = if axis == 0 { height } else { width };
        if axis == 1 {
            lines.sort_unstable();
        }
        let mut bands = Vec::<Band>::new();
        let mut previous = Vec::<usize>::new();
        let mut current = Vec::new();
        let mut last = None;
        for (row, start, end) in lines {
            if last != Some(row) {
                std::mem::swap(&mut previous, &mut current);
                current.clear();
                last = Some(row);
            }
            let matched = previous.iter().copied().find(|&i| {
                let b = bands[i];
                b.last + 1 == row && b.start.abs_diff(start) <= 3 && b.end.abs_diff(end) <= 3
            });
            if let Some(i) = matched {
                bands[i].last = row;
                current.push(i);
            } else {
                require(
                    bands.len() < 8192,
                    "Plan is too dense. Crop the drawing or isolate a DXF wall layer.",
                )?;
                current.push(bands.len());
                bands.push(Band {
                    first: row,
                    last: row,
                    start,
                    end,
                });
            }
        }
        for b in bands {
            if b.last - b.first >= 5.max(rows / 15) || b.end - b.start <= 2 * (b.last - b.first + 1)
            {
                continue;
            }
            let mid = (b.first + b.last + 1) as f64 * 0.5;
            let point = |x: usize| {
                if axis == 0 {
                    (x as f64, height as f64 - mid)
                } else {
                    (mid, (height - x) as f64)
                }
            };
            let (ax, ay) = point(b.start);
            let (bx, by) = point(b.end);
            out.push(Segment { ax, ay, bx, by });
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn exact_threshold_equivalence() {
        let mut seed = 417_u64;
        for width in 8..=175 {
            let h = 183;
            let mut pixels = vec![255; width * h];
            for (i, p) in pixels.iter_mut().enumerate() {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
                if i % width % 53 < 3 || (i / width) % 50 < 5 || seed >> 59 == 0 {
                    *p = (seed >> 56) as u8 % 148;
                }
            }
            assert_eq!(
                detect(&pixels, width, h, 145, true),
                detect(&pixels, width, h, 145, false)
            );
        }
        let mut p = vec![255; 128 * 96];
        for y in 9..15 {
            p[y * 128 + 12..y * 128 + 120].fill(0);
        }
        assert_eq!(
            detect(&p, 128, 96, 145, true).unwrap(),
            vec![Segment {
                ax: 12.,
                ay: 84.,
                bx: 120.,
                by: 84.
            }]
        );
    }
}
