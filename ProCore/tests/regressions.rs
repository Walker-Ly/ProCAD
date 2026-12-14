use procore::{datum::*, facet::Mesh, forge::*, gauge::*};
use std::{f64::consts::FRAC_PI_2, sync::atomic::AtomicBool};
#[test]
fn lost_clearance_and_quadrant_rotation() {
    let pts = vec![
        V2::ZERO,
        V2::new(1., 0.),
        V2::new(1., 1.),
        V2::new(0.5, 1e-6),
        V2::new(0., 1.),
    ];
    let t = Placement {
        origin: V3::Y * 9e8,
        scale: 0.01,
        angle: 0.,
    };
    assert!(Solid::extrude(pts, 2., t).is_err());
    for a in [0., 1., 2., 3., -1., -2., 1. + 1e-8] {
        let b = Solid::block(
            V3::new(4., 8., 7.),
            Placement {
                angle: a * FRAC_PI_2,
                ..Placement::default()
            },
        )
        .unwrap();
        assert_eq!(b.is_orthogonal(), a.fract() == 0.);
    }
    let x = V2::new(1., 0.);
    assert_eq!(
        line_circle(V2::ZERO, x * 2e-162, V2::ZERO, 1.).unwrap(),
        Contact::Two(-x, x)
    );
}
#[test]
fn extreme_dynamic_range_is_explicit() {
    let block = |x, w| {
        Solid::block(
            V3::new(w, 1., 1.),
            Placement {
                origin: V3::X * x,
                ..Placement::default()
            },
        )
        .unwrap()
    };
    let flag = AtomicBool::new(false);
    let mut b = block(0.5, 1.)
        .combine(&block(1.5005, 0.999), Boolean::Union, &flag)
        .unwrap();
    b = b.combine(&block(1e6, 1.), Boolean::Union, &flag).unwrap();
    assert!(Mesh::build(&b, 1.).is_err());
}
#[test]
fn perpendicular_from_parallel() {
    let pts = [
        V2::ZERO,
        V2::new(10., 0.),
        V2::new(0., 5.),
        V2::new(10., 5.),
    ];
    let r = Rule {
        kind: Kind::Perpendicular,
        indices: [0, 1, 2, 3],
        value: 0.,
    };
    let s = solve(&pts, &[r]).unwrap();
    let p = s.points;
    assert!((p[1] - p[0]).dot(p[3] - p[2]).abs() < 1e-7);
}

#[test]
fn simd_section_matches_scalar_including_tails() {
    let points: Vec<_> = (0..2048)
        .map(|i| {
            V2::new(
                (i as f64 * 1.7).sin() * 17.5,
                (i as f64 * 0.51).cos() * 124.67,
            )
        })
        .collect();
    for n in [0, 1, 4, 31, 32, 33, 129, 777, 2048] {
        for angle in [-0.5, 0., 1.04, FRAC_PI_2] {
            let pose = Placement {
                angle,
                scale: 2.7,
                origin: V3::new(10., 8., 9.),
            };
            let offset = V3::new(17., 0.3, 52.);
            let mut expected = vec![V3::ZERO];
            let mut out = expected.clone();
            expected.extend(
                points[..n]
                    .iter()
                    .map(|&p| pose.apply((p * 3.7).at(0.) + offset)),
            );
            pose.append_section(&points[..n], 3.7, offset, &mut out);
            assert_eq!(expected, out);
        }
    }
}

#[test]
fn coincident_and_near_coincident_curves() {
    let flag = AtomicBool::new(false);
    let cyl = |x| Solid::cylinder_along(V3::X * x, V3::Z, 4., 10., 0.).unwrap();
    let a = cyl(0.);
    for op in [Boolean::Intersection, Boolean::Union] {
        let result = a.combine(&a, op, &flag).unwrap();
        assert!((result.volume() - a.volume()).abs() < 1e-9);
        assert!((result.area() - a.area()).abs() < 1e-9);
    }
    assert!(a.combine(&a, Boolean::Difference, &flag).is_err());
    for d in [1e-10, 1e-8, 8. - 1e-8, 8., 8. + 1e-8] {
        assert!(
            a.combine(&cyl(d), Boolean::Union, &flag).is_err(),
            "offset {d}"
        );
    }
    let b = Solid::cylinder_along(V3::X * (-5.) + V3::Z * 0.5, V3::X, 2., 10., 0.).unwrap();
    assert!(a.combine(&b, Boolean::Intersection, &flag).is_err());
    assert!(
        a.combine(&cyl(1.), Boolean::Intersection, &AtomicBool::new(true))
            .is_err()
    );
}

#[test]
fn sphere_caps_match_independent_reference() {
    use std::f64::consts::PI;
    let cancel = AtomicBool::new(false);
    let base = V3::new(10., -10., 5.);
    let a = Solid::sphere(base, 5.).unwrap();
    for j in 1..=25 {
        let r = 1.5 + j as f64 * 0.18;
        let direction = V3::new(2., -1.5, j as f64).unit().unwrap();
        let gap = (r - 5.).abs() + 0.25 + (2. * r.min(5.) - 0.5) * (j as f64 / 26.);
        let b = Solid::sphere(base + direction * gap, r).unwrap();
        let result = a.combine(&b, Boolean::Intersection, &cancel).unwrap();
        let x = (25. + gap * gap - r * r) / (2. * gap);
        let cap = |radius: f64, h: f64| PI * h * h * (radius - h / 3.);
        let reference = cap(5., 5. - x) + cap(r, r - gap + x);
        assert!((result.volume() - reference).abs() < 1e-8);
        let diff = a.combine(&b, Boolean::Difference, &cancel).unwrap();
        let union = b.combine(&a, Boolean::Union, &cancel).unwrap();
        assert!((a.volume() - reference - diff.volume()).abs() < 1e-8);
        assert!((a.volume() + b.volume() - reference - union.volume()).abs() < 1e-8);
    }
    let tangent = Solid::sphere(base + V3::X * 10., 5.).unwrap();
    assert!(a.combine(&tangent, Boolean::Union, &cancel).is_err());
    assert!(Solid::sphere(base, f64::NAN).is_err());
}
