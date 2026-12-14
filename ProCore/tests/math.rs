use procore::{datum::*, profile::Profile};
#[test]
fn filtered_orientation_matches_integer_reference() {
    let mut seed = 41_u64;
    let mut random = || {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        ((seed >> 32) as i128 % 1_800_000_000) - 900_000_000
    };
    for _ in 0..30000 {
        let (a, b, c, d, e, f) = (random(), random(), random(), random(), random(), random());
        let exact = (a - e) * (d - f) - (b - f) * (c - e);
        let real = orient(
            V2::new(a as f64, b as f64),
            V2::new(c as f64, d as f64),
            V2::new(e as f64, f as f64),
        );
        assert_eq!(real.signum(), (exact as f64).signum());
    }
    let v = V2::new(900000000., 899999999.);
    let w = V2::new(899999999., 899999998.);
    assert_eq!(v.cross(w), 0.);
    assert_eq!(orient(v, w, V2::ZERO), -1.);
    assert_eq!(orient(w, v, V2::ZERO), 1.);
}
#[test]
fn profile_preflight_and_cap_area() {
    for offset in [0., 1e6, 9e8] {
        let p = |x, y| V2::new(offset + x, offset + y);
        let shape = Profile::new(vec![
            p(0., 0.),
            p(0., 4.),
            p(1., 4.),
            p(1., 1.),
            p(5., 1.),
            p(5., 0.),
        ])
        .unwrap();
        assert_eq!(shape.area(), 8.);
        let pts = shape.points();
        let t = shape.triangulate().unwrap();
        assert_eq!(t.len(), 4);
        let area: f64 = t
            .iter()
            .map(|ijk| {
                let [a, b, c] = ijk.map(|i| pts[i as usize]);
                orient(a, b, c) * 0.5
            })
            .sum();
        assert_eq!(area, 8.);
        for invalid in [
            vec![p(0., 0.), p(1., 1.), p(0., 1.), p(1., 0.)],
            vec![p(0., 0.), p(0., 0.), p(1., 1.)],
            vec![p(0., 0.), p(1., 0.), p(0., 1e-9)],
            vec![p(0., 0.), p(4., 0.), p(1., 0.), p(0., 1.)],
            vec![p(0., 0.), p(4., 0.), p(4., 5.), p(1., 0.), p(0., 1.)],
            vec![p(0., 0.), p(f64::NAN, 1.), p(1., 1.)],
        ] {
            assert!(Profile::new(invalid).is_err());
        }
    }
}
#[test]
fn contacts_and_transforms() {
    let xy = Plane::new(V3::ZERO, V3::Z).unwrap();
    let yz = Plane::new(V3::X, V3::X).unwrap();
    assert_eq!(xy.intersect(xy).unwrap(), Contact::Coincident);
    assert_eq!(xy.intersect(yz).unwrap(), Contact::One((V3::X, V3::Y)));
    assert_eq!(
        xy.intersect_line(V3::X, V3::Y).unwrap(),
        Contact::Coincident
    );
    assert_eq!(xy.intersect_line(V3::Z, V3::Y).unwrap(), Contact::None);
    assert_eq!(
        xy.intersect_line(V3::Z, -V3::Z).unwrap(),
        Contact::One(V3::ZERO)
    );
    let x = V2::new(1., 0.);
    let y = x.perp();
    assert_eq!(
        line_circle(y, x, V2::ZERO, 1.).unwrap(),
        Contact::Tangent(y)
    );
    assert_eq!(
        line_circle(V2::ZERO, x, V2::ZERO, 1.).unwrap(),
        Contact::Two(-x, x)
    );
    let t = Placement {
        origin: V3::new(12., -5., 24.),
        angle: 1.2,
        scale: 4.,
    };
    assert!((t.inverse(t.apply(V3::X)) - V3::X).len() < 1e-12);
}
