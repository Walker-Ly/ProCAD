use procore::{datum::*, gauge::Kind::*, gauge::*};
fn r(kind: Kind, indices: [usize; 4], value: f64) -> Rule {
    Rule {
        kind,
        indices,
        value,
    }
}
#[test]
fn solve_rectangle() {
    let p = [
        V2::new(1., 0.),
        V2::new(4., 2.),
        V2::new(4., 4.),
        V2::new(-1., 3.),
    ];
    let mut rules = vec![
        r(X, [0; 4], 0.),
        r(Y, [0; 4], 0.),
        r(Horizontal, [0, 1, 0, 0], 0.),
        r(Vertical, [1, 2, 0, 0], 0.),
        r(Horizontal, [2, 3, 0, 0], 0.),
        r(Vertical, [3, 0, 0, 0], 0.),
        r(Distance, [0, 1, 0, 0], 12.),
        r(Distance, [1, 2, 0, 0], 7.),
    ];
    let s = solve(&p, &rules).unwrap();
    assert!((s.points[2] - V2::new(12., 7.)).len() < 1e-7);
    assert!(s.iterations < 12 && s.max_error < 1e-7);
    rules.push(r(Dx, [0, 1, 0, 0], -3.));
    assert!(solve(&p, &rules).is_err());
    assert!(solve(&p, &[r(X, [4; 4], 0.)]).is_err());
}
#[test]
fn angle_and_equal_length() {
    let p = [V2::ZERO, V2::new(10., 1.), V2::new(9., 5.), V2::new(1., 5.)];
    let s = solve(
        &p,
        &[
            r(Parallel, [0, 1, 2, 3], 0.),
            r(Perpendicular, [0, 1, 1, 2], 0.),
            r(Equal, [0, 1, 2, 3], 0.),
        ],
    )
    .unwrap();
    let p = s.points;
    let u = p[1] - p[0];
    let v = p[2] - p[1];
    assert!(u.dot(v).abs() < 1e-7 && (p[2] - p[3] - u).len() < 1e-7);
    assert!(solve(&[V2::ZERO; 4], &[r(Parallel, [0, 1, 2, 3], 0.)]).is_err());
}
