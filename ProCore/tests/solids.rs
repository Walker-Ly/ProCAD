use procore::{datum::*, forge::*};
use std::{f64::consts::PI, sync::atomic::AtomicBool};
fn check(s: &Solid, vol: f64, area: f64) {
    assert!(
        (s.volume() / vol - 1.).abs() < 1e-9,
        "volume {} != {vol}",
        s.volume()
    );
    assert!(
        (s.area() / area - 1.).abs() < 1e-9,
        "area {} != {area}",
        s.area()
    );
}
fn pose() -> Placement {
    Placement::default()
}
fn square() -> Vec<V2> {
    vec![V2::ZERO, V2::new(2., 0.), V2::new(2., 2.), V2::new(0., 2.)]
}
#[test]
fn box_and_modifiers() {
    let size = V3::new(10., 8., 6.);
    let base = Solid::block(size, pose()).unwrap();
    check(&base, 480., 376.);
    let b = base.planar().unwrap();
    assert_eq!(
        (b.vertices().len(), b.half_edges().len(), b.faces().len()),
        (8, 24, 6)
    );
    let shell = Solid::shell(size, 1., pose()).unwrap();
    check(&shell, 480. - 240., 376. + 140.);
    assert!(shell.is_orthogonal());
    let fillet = Solid::fillet(size, 2., pose()).unwrap();
    let cap = 80. - 4. * (4. - PI);
    check(&fillet, cap * 6., 2. * cap + (20. + 4. * PI) * 6.);
    let chamfer = Solid::chamfer(size, 2., pose()).unwrap();
    check(&chamfer, 72. * 6., 144. + (20. + 8. * 2f64.sqrt()) * 6.);
    for t in [0., -1., 4., 9., f64::NAN] {
        assert!(Solid::fillet(size, t, pose()).is_err());
        assert!(Solid::chamfer(size, t, pose()).is_err());
        assert!(Solid::shell(size, t, pose()).is_err());
    }
}
#[test]
fn lathe_reference_cases() {
    let cone = Solid::revolve(vec![V2::ZERO, V2::new(3., 0.), V2::new(0., 4.)], pose()).unwrap();
    check(&cone, 12. * PI, 24. * PI);
    check(
        &Solid::cylinder(3., 4., 0., pose()).unwrap(),
        36. * PI,
        42. * PI,
    );
    check(
        &Solid::cylinder(3., 4., 1., pose()).unwrap(),
        32. * PI,
        48. * PI,
    );
    assert!(Solid::revolve(vec![V2::ZERO, V2::new(1., 1.), V2::new(1., -1.)], pose()).is_err());
    assert!(Solid::revolve(vec![V2::ZERO, V2::new(-1., 1.), V2::new(0., 1.)], pose()).is_err());
    assert!(Solid::cylinder(2., 4., 2., pose()).is_err());
}
#[test]
fn homothetic_and_translation_sweep() {
    let a = Section {
        offset: V3::ZERO,
        scale: 1.,
    };
    let b = Section {
        offset: V3::Z * 3.,
        scale: 2.,
    };
    let s = Solid::loft(
        square(),
        &[a, b],
        Placement {
            scale: 2.,
            angle: 1.2,
            ..pose()
        },
    )
    .unwrap();
    assert!((s.volume() - 224.).abs() < 1e-10);
    let path = [V3::ZERO, V3::new(1., 2., 3.), V3::new(-3., 1., 4.)];
    assert!((Solid::sweep(square(), &path, pose()).unwrap().volume() - 16.).abs() < 1e-10);
    assert!(Solid::sweep(square(), &[path[1], path[0]], pose()).is_err());
    assert!(Solid::loft(square(), &[a, Section { scale: 0., ..b }], pose()).is_err());
}
#[test]
fn concave_prism_boolean() {
    let p = vec![
        V2::ZERO,
        V2::new(3., 0.),
        V2::new(3., 1.),
        V2::new(1., 1.),
        V2::new(1., 2.),
        V2::new(0., 2.),
    ];
    let base = Solid::extrude(p, 4., pose()).unwrap();
    check(&base, 16., 48.);
    let tool = Solid::block(V3::new(1.5, 1.5, 2.), pose()).unwrap();
    let c = AtomicBool::new(false);
    for (op, v) in [
        (Boolean::Union, 19.375),
        (Boolean::Intersection, 1.125),
        (Boolean::Difference, 14.875),
    ] {
        let r = base.combine(&tool, op, &c).unwrap();
        assert_eq!(r.volume(), v);
    }
    let pinch = Solid::block(V3::new(2., 2., 2.), pose()).unwrap();
    assert!(base.combine(&pinch, Boolean::Difference, &c).is_err());
    assert!(
        base.combine(&tool, Boolean::Union, &AtomicBool::new(true))
            .is_err()
    );
    let disk = Solid::cylinder(2., 3., 0., pose()).unwrap();
    let union = base.combine(&disk, Boolean::Union, &c).unwrap();
    let overlap = 3. * (3f64.sqrt() - 1. + 2. * PI / 3.);
    assert!((union.volume() - (16. + 12. * PI - overlap)).abs() < 1e-9);
    let cut = base.combine(&disk, Boolean::Intersection, &c).unwrap();
    assert!((cut.volume() - overlap).abs() < 1e-9);
}
#[test]
fn generated_box_booleans_and_transform() {
    let mut state = 57u64;
    let mut value = || {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
        ((state >> 32) % 1000) as f64 / 1024. + 0.015625
    };
    for _ in 0..256 {
        let a = V3::new(value(), value(), value());
        let b = V3::new(value(), value(), value());
        let p = V3::new(value(), value(), value()) * 0.5;
        let left = Solid::block(a, pose()).unwrap();
        let right = Solid::block(
            b,
            Placement {
                origin: p,
                ..pose()
            },
        )
        .unwrap();
        let (x, y) = (left.bounds(), right.bounds());
        let overlap = (x.hi.min(y.hi) - x.lo.max(y.lo)).max(V3::ZERO);
        let common = overlap.x * overlap.y * overlap.z;
        for (op, v) in [
            (Boolean::Union, x.volume() + y.volume() - common),
            (Boolean::Intersection, common),
            (Boolean::Difference, x.volume() - common),
        ] {
            let solid = left.combine(&right, op, &AtomicBool::new(false));
            if v.abs() < 1e-12 {
                assert!(solid.is_err());
            } else {
                assert!((solid.unwrap().volume() - v).abs() < 1e-12);
            }
        }
    }
    let t = Placement {
        origin: V3::new(9e8, 8e8, 7e8),
        scale: 5.,
        angle: 1.7,
    };
    let v = Solid::block(V3::new(8., 6., 4.), t).unwrap();
    assert!((v.volume() - 24000.).abs() < 1e-3);
}
