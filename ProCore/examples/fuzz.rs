//! Bench deterministic mutation driver. Reproduce with cargo run --release
//! --example fuzz -- <iterations> <seed>. A failure exits with the seed.
use procore::{
    datum::*,
    exchange::{Format, export},
    facet::Mesh,
    forge::*,
    prism,
    profile::Profile,
    relay::*,
};
use std::{env, panic::catch_unwind, sync::atomic::AtomicBool};
struct Random(u64);
impl Random {
    fn next(&mut self) -> u64 {
        self.0 = self
            .0
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        self.0 ^ self.0.rotate_left(17)
    }
    fn index(&mut self, n: usize) -> usize {
        self.next() as usize % n
    }
    fn perturb(&mut self, n: f64) -> f64 {
        match self.index(10) {
            0 => f64::NAN,
            1 => f64::INFINITY,
            2 => f64::from_bits(self.next()),
            3 => -n,
            4 => n + 1e-10,
            5 => 0.,
            6 => f64::from_bits(n.to_bits() ^ 1),
            7 => 1e9,
            8 => 1e-165,
            _ => n,
        }
    }
    fn mutate(&mut self, bytes: &mut Vec<u8>) {
        let times = 1 + self.index(8);
        for _ in 0..times {
            if bytes.is_empty() {
                break;
            }
            let i = self.index(bytes.len());
            match self.index(8) {
                0 => bytes.truncate(i),
                1 => {
                    bytes.remove(i);
                }
                2 => bytes.insert(i, self.next() as u8),
                3 => bytes[i] = b'0' + self.index(10) as u8,
                4 => bytes[i] = b'#',
                _ => bytes[i] ^= 1 << self.index(8),
            }
        }
    }
}
fn main() {
    let rounds = env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(20_000usize);
    let seed = env::args()
        .nth(2)
        .and_then(|s| s.parse().ok())
        .unwrap_or(4729021951u64);
    let mut rng = Random(seed);
    let pose = Placement::default();
    let cancel = AtomicBool::new(false);
    let size = V3::new(120., 82., 50.);
    let scene = Scene::evaluate(
        vec![Node {
            id: 1,
            pose,
            recipe: Recipe::Block(size),
        }],
        None,
        &cancel,
        1,
    )
    .unwrap();
    let corpus = [Format::Step, Format::Stl].map(|f| export(&scene, &[1], f, 0.01).unwrap());
    let mut accepted = 0;
    for case in 0..rounds {
        let iteration_seed = rng.0;
        let outcome = catch_unwind(std::panic::AssertUnwindSafe(|| {
            let mut s = vec![
                V2::ZERO,
                V2::new(20., 0.),
                V2::new(20., 8.),
                V2::new(8., 8.),
                V2::new(8., 20.),
                V2::new(0., 20.),
            ];
            for _ in 0..=rng.index(6) {
                let i = rng.index(s.len());
                if rng.next() & 1 == 0 {
                    s[i].x = rng.perturb(s[i].x)
                } else {
                    s[i].y = rng.perturb(s[i].y)
                }
            }
            if let Ok(p) = Profile::new(s.clone()) {
                assert!(p.area().is_finite() && p.area() > 0.);
                if let Ok(tris) = p.triangulate() {
                    assert_eq!(tris.len() + 2, p.points().len());
                }
            }
            let solid = match rng.index(8) {
                0 => Solid::revolve(s, pose),
                1 => Solid::extrude(s, rng.perturb(3.), pose),
                2 => Solid::fillet(size, rng.perturb(5.), pose),
                3 => Solid::wall(
                    size,
                    &[Opening {
                        start: rng.perturb(2.),
                        width: 8.,
                        sill: 2.,
                        height: rng.perturb(10.),
                    }],
                    pose,
                    &cancel,
                ),
                4 => Solid::pitched(size, rng.perturb(3.), rng.index(2) == 0, pose),
                5 => Solid::planting(
                    V3::new(120., 120., rng.perturb(190.)),
                    rng.index(2) == 0,
                    pose,
                ),
                6 => {
                    let mut grid = procore::grade::Grid {
                        columns: 3,
                        rows: 2,
                        elevations: vec![V2::ZERO; 6],
                        size,
                        proposed: true,
                    };
                    let k = rng.index(6);
                    grid.elevations[k] = V2::new(rng.perturb(10.), rng.perturb(25.));
                    if let Ok(study) = grid.study(pose, 5., &cancel) {
                        assert!(
                            study.stats.area.is_finite()
                                && study.stats.cut >= 0.
                                && study.stats.fill >= 0.
                        );
                    }
                    grid.solid(pose, &cancel)
                }
                _ => Solid::cylinder(rng.perturb(12.), rng.perturb(23.), rng.perturb(5.), pose),
            };
            if let Ok(solid) = solid {
                assert!(
                    solid.area().is_finite()
                        && solid.area() > 0.
                        && solid.volume().is_finite()
                        && solid.volume() > 0.
                );
                if let Ok(mesh) = Mesh::build(&solid, 0.025) {
                    assert!(
                        mesh.indices
                            .iter()
                            .all(|&i| (i as usize) < mesh.vertices.len())
                    );
                    assert!(
                        mesh.vertices
                            .iter()
                            .all(|v| v.position.iter().all(|x| x.is_finite()))
                    );
                }
            }
            let k = rng.index(2);
            let mut bytes = corpus[k].clone();
            rng.mutate(&mut bytes);
            if let Ok(p) = if k == 0 {
                prism::step(&bytes)
            } else {
                prism::stl(&bytes)
            } {
                Solid::extrude(
                    p.points,
                    p.height,
                    Placement {
                        origin: V3::Z * p.z,
                        ..pose
                    },
                )
                .unwrap();
                accepted += 1;
            }
        }));
        if outcome.is_err() {
            panic!("Case {case}, rerun with -- 1 {iteration_seed}")
        }
    }
    println!(
        "Seed {seed}: {rounds} numeric and {rounds} file mutations completed. {accepted} mutated files retained a valid prism."
    );
}
