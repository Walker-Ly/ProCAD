use procore::{datum::V2, profile::trace};

#[test]
fn measures_concave_regions_in_both_windings_and_far_from_origin() {
    for offset in [0., -999_990_000., 999_990_000.] {
        for k in 1..=64 {
            let width = 1000. + f64::from(k * 33);
            let height = 800. + f64::from(k * 25);
            let origin = V2::new(offset, -offset);
            let mut l = [
                (0., 0.),
                (width, 0.),
                (width, 280.),
                (370., 280.),
                (370., height),
                (0., height),
            ]
            .map(|(x, y)| origin + V2::new(x, y));
            for _ in 0..2 {
                let value = trace(&l, 1).unwrap();
                assert_eq!(value.length, 2. * (width + height));
                assert_eq!(value.area, 280. * width + 370. * (height - 280.));
                let p = value.label - origin;
                assert!(
                    p.x > 0.
                        && p.y > 0.
                        && p.x < width
                        && p.y < height
                        && (p.x < 370. || p.y < 280.)
                );
                l.reverse();
            }
        }
    }
}

#[test]
fn measures_retraces_and_rejects_ambiguous_input() {
    let a = V2::ZERO;
    let b = V2::new(300., 400.);
    let c = V2::new(0., 400.);
    let d = V2::new(300., 0.);
    let route = trace(&[a, b, c, a], 0).unwrap();
    assert_eq!(route.length, 1200.);
    assert_eq!(route.label, V2::new(200., 400.));
    assert_eq!(trace(&[a, b, a], 0).unwrap().length, 1000.);
    assert!(trace(&[a, b, c, d], 1).is_err());
    assert!(trace(&[a, b, c, a], 1).is_err());
    assert!(trace(&[a, b, c, a], 2).is_err());
    assert!(trace(&[a, b, c, d], 2).is_ok());
    assert!(trace(&[a], 2).is_ok());
    assert!(trace(&[a], 0).is_err());
    assert!(trace(&[a, a], 0).is_err());
    assert!(trace(&[a, V2::new(f64::NAN, 50.)], 0).is_err());
    assert!(trace(&[a, V2::new(0., 1e-8)], 0).is_err());
    assert!(trace(&[a; 257], 2).is_err());
    assert!(trace(&[a], 3).is_err());
}
