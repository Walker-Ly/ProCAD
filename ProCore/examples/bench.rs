//! ProCore Bench. Fixed workloads, wall-clock measurements, no network or fixtures.
use procore::{datum::*, relay::*, spatial::*};
use std::{hint::black_box, sync::atomic::AtomicBool, time::Instant};
fn nodes(n: usize, mixed: bool) -> Vec<Node> {
    (0..n)
        .map(|i| {
            let size = V3::new(40., 35., 24.);
            let recipe = if mixed {
                match i % 4 {
                    0 => Recipe::Cylinder {
                        radius: 16.,
                        height: 25.,
                        bore: 7.,
                    },
                    1 => Recipe::Fillet(size, 6.),
                    2 => Recipe::Shell(size, 1.5),
                    _ => Recipe::Chamfer(size, 4.),
                }
            } else {
                Recipe::Block(size)
            };
            Node {
                id: i as u64 + 1,
                pose: Placement {
                    origin: V3::new((i % 50) as f64 * 60., (i / 50) as f64 * 60., 0.),
                    ..Placement::default()
                },
                recipe,
            }
        })
        .collect()
}
fn measure(mut work: impl FnMut(), name: &str, iterations: usize) {
    for _ in 0..3 {
        work();
    }
    let mut times = Vec::with_capacity(iterations);
    for _ in 0..iterations {
        let now = Instant::now();
        work();
        times.push(now.elapsed().as_secs_f64() * 1e3);
    }
    times.sort_unstable_by(f64::total_cmp);
    println!(
        "{name:42} n={iterations:4} median {:9.4} ms  p95 {:9.4} ms",
        times[iterations / 2],
        times[(iterations * 95).div_ceil(100) - 1]
    );
}
fn main() {
    let w = 2048;
    let image: Vec<_> = (0..w * w)
        .map(|i| {
            if i % w % 213 < 6 || i / w % 195 < 4 {
                20u8
            } else {
                250u8
            }
        })
        .collect();
    for fast in [false, true] {
        measure(
            || {
                black_box(procore::scan::detect(black_box(&image), w, w, 145, fast).unwrap());
            },
            if fast {
                "wall scan NEON"
            } else {
                "wall scan scalar"
            },
            40,
        );
    }
    let points: Vec<_> = (0..256)
        .map(|i| {
            let angle = std::f64::consts::TAU * f64::from(i) / 256.;
            let radius = if i % 2 == 0 { 10000. } else { 8000. };
            V2::new(radius * angle.cos(), radius * angle.sin())
        })
        .collect();
    for (kind, name) in ["run", "concave area", "fixture count"]
        .into_iter()
        .enumerate()
    {
        measure(
            || {
                black_box(procore::profile::trace(black_box(&points), kind as u32).unwrap());
            },
            &format!("Tally 256 points, {name}"),
            80,
        );
    }
    let cancel = AtomicBool::new(false);
    let build = |nodes, prev: Option<&Scene>, workers| {
        Scene::evaluate(nodes, prev, &cancel, workers).unwrap()
    };
    for (n, mixed) in [(256, true), (1000, false), (5000, false)] {
        let nodes = nodes(n, mixed);
        let model = if mixed { "mixed" } else { "blocks" };
        let base = build(nodes.clone(), None, 4);
        println!(
            "\n{n} {model}: {:.2} MiB arrays, {} display triangles",
            base.memory as f64 / 1048576.,
            base.bodies
                .iter()
                .map(|b| b.mesh.indices.len() / 3)
                .sum::<usize>()
        );
        for w in [1, 2, 4] {
            measure(
                || {
                    black_box(build(nodes.clone(), None, w));
                },
                &format!("{model} full {w} worker(s)"),
                if n == 5000 { 15 } else { 40 },
            );
        }
        let mut next = nodes.clone();
        next[n / 2].pose.origin.z = 1.;
        measure(
            || {
                let r = build(next.clone(), Some(&base), 4);
                assert_eq!(r.rebuilt, 1);
                black_box(r);
            },
            "one changed placement",
            80,
        );
        measure(
            || {
                black_box(build(nodes.clone(), Some(&base), 4));
            },
            "unchanged revision",
            80,
        );
        let mask = vec![1; n];
        let ray = Ray {
            origin: V3::new(13., 0., 60.),
            direction: -V3::Z,
            radius: 0.,
            max_z: f64::INFINITY,
        };
        measure(
            || {
                black_box(base.pick(ray, &mask, Filter::Body).unwrap());
            },
            "BVH + surface pick",
            1000,
        );
    }
}
