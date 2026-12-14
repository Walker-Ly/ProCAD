use procore::{datum::*, forge::Opening, orthographic::Drawing, relay::*};
use std::sync::atomic::AtomicBool;
fn node(id: u64, origin: V3, recipe: Recipe) -> Node {
    Node {
        id,
        pose: Placement {
            origin,
            ..Placement::default()
        },
        recipe,
    }
}
fn make(nodes: Vec<Node>) -> Scene {
    Scene::evaluate(nodes, None, &AtomicBool::new(false), 2).unwrap()
}
fn view(s: &Scene, side: u32, z: f64) -> Drawing {
    s.drawing(&vec![1; s.nodes.len()], side, z, &AtomicBool::new(false))
        .unwrap()
}
fn area(d: &Drawing, kind: u32, id: u32) -> f64 {
    d.paths
        .iter()
        .filter(|p| p.kind == kind && p.body == id)
        .map(|p| {
            let v = &d.points[p.first as usize..(p.first + p.count) as usize];
            v[1..]
                .windows(2)
                .map(|t| orient(v[0], t[0], t[1]) * 0.5)
                .sum::<f64>()
        })
        .sum()
}
fn check(a: f64, b: f64) {
    assert!((a - b).abs() <= 1e-6 * b.abs().max(1.), "{a} != {b}")
}
#[test]
fn depth_hidden_surfaces_and_repeatability() {
    let m = make(vec![
        node(1, V3::ZERO, Recipe::Block(V3::new(20., 8., 2.))),
        node(2, V3::new(5., 0., 15.), Recipe::Block(V3::new(5., 8., 2.))),
    ]);
    let d = view(&m, 0, 2e9);
    check(area(&d, 0, 0), 120.);
    check(area(&d, 0, 1), 40.);
    // No edge of the lower block crosses beneath the nearer patch.
    for path in d.paths.iter().filter(|p| p.kind == 1 && p.body == 0) {
        let p = (d.points[path.first as usize] + d.points[path.first as usize + 1]) * 0.5;
        assert!(p.x < 2.50001 || p.x > 7.49999);
    }
    assert_eq!(d.points, view(&m, 0, 2e9).points);
    let slice = view(&m, 0, 1.);
    check(area(&slice, 2, 0), 160.);
    check(area(&slice, 0, 0), 0.);
    check(area(&slice, 0, 1), 0.);
    assert!(view(&m, 0, -2.).points.is_empty());
    for side in [1, 3] {
        check(area(&view(&m, side, 2e9), 0, 0), 40.)
    }
    for side in [2, 4] {
        check(area(&view(&m, side, 2e9), 0, 0), 16.)
    }
    check(area(&view(&m, 5, 2e9), 0, 0), 160.);
    assert!(m.drawing(&[1, 1], 0, 0., &AtomicBool::new(true)).is_err());
    assert!(m.drawing(&[1], 0, 0., &AtomicBool::new(false)).is_err());
    assert!(m.drawing(&[1, 1], 7, 0., &AtomicBool::new(false)).is_err());
    assert!(
        m.drawing(&[1, 1], 0, f64::NAN, &AtomicBool::new(false))
            .is_err()
    );
}
#[test]
fn apertures_rotations_and_sills() {
    let mut wall = node(
        1,
        V3::new(1800., -200., 30.),
        Recipe::Wall(
            V3::new(4000., 150., 2700.),
            vec![
                Opening {
                    start: 400.,
                    width: 900.,
                    height: 2200.,
                    sill: 0.,
                },
                Opening {
                    start: 1600.,
                    width: 1700.,
                    height: 1450.,
                    sill: 780.,
                },
            ],
        ),
    );
    let env = make(vec![wall.clone()]);
    let net = 4000. * 2700. - 900. * 2200. - 1700. * 1450.;
    check(area(&view(&env, 1, 2e9), 0, 0), net);
    check(area(&view(&env, 1, 200.), 2, 0), net);
    for a in [0., 0.25, 0.76, std::f64::consts::FRAC_PI_2, 2.23] {
        wall.pose.angle = a;
        let m = make(vec![wall.clone()]);
        for (z, x) in [(500., 3100.), (1200., 1400.), (2450., 4000.)] {
            check(area(&view(&m, 0, z), 2, 0), x * 150.);
        }
    }
}
#[test]
fn section_preserves_holes_and_coincident_order() {
    let shell = make(vec![node(
        1,
        V3::ZERO,
        Recipe::Shell(V3::new(60., 38., 41.), 3.),
    )]);
    check(area(&view(&shell, 0, 8.), 2, 0), 60. * 38. - 54. * 32.);
    check(area(&view(&shell, 0, 2.), 2, 0), 60. * 38.);
    let b = node(1, V3::ZERO, Recipe::Block(V3::new(4., 5., 6.)));
    let same = make(vec![b.clone(), Node { id: 2, ..b }]);
    let d = view(&same, 0, 2e9);
    check(area(&d, 0, 0), 0.);
    check(area(&d, 0, 1), 20.);
    let pipe = make(vec![node(
        1,
        V3::ZERO,
        Recipe::Cylinder {
            radius: 60.,
            height: 30.,
            bore: 30.,
        },
    )]);
    let cut = view(&pipe, 0, 15.);
    assert_eq!(cut.curved, 1);
    let reference = std::f64::consts::PI * 2700.;
    assert!((area(&cut, 2, 0) / reference - 1.).abs() < 0.001);
}
#[test]
fn crossing_roof_planes() {
    let s = V3::new(4000., 8000., 1200.);
    let p = make(vec![
        node(1, V3::ZERO, Recipe::Pitched(s, 100., false)),
        Node {
            id: 2,
            pose: Placement {
                angle: std::f64::consts::PI,
                ..Placement::default()
            },
            recipe: Recipe::Pitched(s, 100., false),
        },
    ]);
    let d = view(&p, 0, 2e9);
    check(area(&d, 0, 0), 16e6);
    check(area(&d, 0, 1), 16e6);
    assert!(
        d.paths.iter().filter(|p| p.kind == 1).any(|p| {
            let a = d.points[p.first as usize];
            let b = d.points[p.first as usize + 1];
            a.y.abs() < 1e-7 && b.y.abs() < 1e-7 && (a.x - b.x).abs() > 3999.
        }),
        "Missing crossing seam"
    );
    let elevation = view(&p, 2, 2e9);
    // Equal strips overlap in a parallelogram, area = t^2 / (2*tan(pitch)).
    check(
        area(&elevation, 0, 0) + area(&elevation, 0, 1),
        2. * 8e5 - 1e4 / 0.3,
    );
}

fn length(d: &Drawing) -> f64 {
    d.paths
        .iter()
        .filter(|p| p.kind == 1 || p.kind == 3)
        .map(|p| (d.points[p.first as usize + 1] - d.points[p.first as usize]).len())
        .sum()
}
#[test]
fn coincident_line_priority_and_resolved_limits() {
    let n = node(1, V3::ZERO, Recipe::Block(V3::new(4., 5., 6.)));
    let single = make(vec![n.clone()]);
    check(length(&view(&single, 0, 6. - 1e-8)), 18.);
    let model = make(vec![n.clone(), Node { id: 2, ..n }]);
    check(length(&view(&model, 0, 1e9)), 18.);
    let round = make(vec![node(
        1,
        V3::ZERO,
        Recipe::Cylinder {
            radius: 45.,
            height: 10.,
            bore: 0.,
        },
    )]);
    let perimeter = length(&view(&round, 0, 1e9));
    assert!(
        (perimeter / (90. * std::f64::consts::PI) - 1.).abs() < 0.001,
        "Perimeter {perimeter}"
    );
    for shrub in [false, true] {
        let plant = make(vec![node(
            1,
            V3::ZERO,
            Recipe::Planting(V3::new(2000., 2000., 3000.), shrub),
        )]);
        let section = area(&view(&plant, 0, 75.), 2, 0);
        let radius: f64 = if shrub { 130. } else { 67. };
        assert!((section / (std::f64::consts::PI * radius * radius) - 1.).abs() < 0.002);
    }
}

#[test]
fn generated_rectangles_match_independent_projected_union() {
    let mut state = 0x38d_971b_a51c_u64;
    let mut pick = || {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
        ((state >> 32) % 300) as f64
    };
    for i in 0..384 {
        let a = V2::new(1. + pick(), 1. + pick());
        let b = V2::new(1. + pick(), 1. + pick());
        let delta = V2::new(pick() - 150., pick() - 150.);
        let anchor = if i % 2 == 0 {
            V3::ZERO
        } else {
            V3::new(8e8, 5e8, 6e7)
        };
        let model = make(vec![
            node(1, anchor, Recipe::Block(a.at(90.))),
            node(2, anchor + delta.at(30.), Recipe::Block(b.at(120.))),
        ]);
        let left = (-a * 0.5).max(delta - b * 0.5);
        let right = (a * 0.5).min(delta + b * 0.5);
        let shared = (right - left).max(V2::ZERO);
        let total = a.x * a.y + b.x * b.y - shared.x * shared.y;
        for (k, z) in [(0, 2e9), (2, anchor.z + 65.)] {
            let result = view(&model, 0, z);
            check(area(&result, k, 0) + area(&result, k, 1), total);
            check(area(&result, k, 1), b.x * b.y);
            assert!(result.points.iter().all(|p| p.valid()));
        }
    }
}
