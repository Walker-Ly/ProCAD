use procore::{datum::*, spline::*};
#[test]
fn polynomial_and_rational_spans() {
    let pts = [V3::X, V3::X + V3::Y, V3::Y];
    let b = Curve::bezier(&pts).unwrap();
    assert_eq!(b.at(0.5).unwrap(), V3::new(0.75, 0.75, 0.));
    let t = b.tessellate_bezier(0.001).unwrap();
    assert!(t.len() > b.tessellate_bezier(0.01).unwrap().len());
    let q = Curve::new(Axis::bezier(3).unwrap(), &pts, &[1., 0.5f64.sqrt(), 1.]).unwrap();
    for i in 0..=1000 {
        assert!((q.at(i as f64 / 1000.).unwrap().len() - 1.).abs() < 1e-14);
    }
    assert!(q.at(f64::NAN).is_err());
    let k = Axis::new(2, vec![0., 0., 0., 0.5, 0.5, 1., 1., 1.]).unwrap();
    let c = Curve::new(k, &[V3::ZERO, V3::X, V3::Y, V3::Z, V3::X], &[1.; 5]).unwrap();
    assert_eq!(c.at(0.5).unwrap(), V3::Y);
    assert!(Axis::new(2, vec![0., 0., 0., 0., 1., 1., 1.]).is_err());
    assert!(Axis::new(1, vec![0., 0., 1., 0.]).is_err());
    assert!(Curve::new(Axis::bezier(3).unwrap(), &pts, &[1., 0., 1.]).is_err());
}
#[test]
fn rational_cylinder_patch() {
    let pts = [
        V3::X,
        V3::X + V3::Y,
        V3::Y,
        V3::X + V3::Z,
        V3::X + V3::Y + V3::Z,
        V3::Y + V3::Z,
    ];
    let s = Surface::new(
        Axis::bezier(3).unwrap(),
        Axis::bezier(2).unwrap(),
        &pts,
        &[1., 0.5f64.sqrt(), 1., 1., 0.5f64.sqrt(), 1.],
    )
    .unwrap();
    let p = s.at(0.5, 0.27).unwrap();
    assert!((p.z - 0.27).abs() < 1e-14 && (p.xy().len() - 1.).abs() < 1e-14);
}

#[test]
fn rational_span_extraction_and_differentials() {
    let k = Axis::new(2, vec![0., 0., 0., 0.2, 0.8, 1., 1., 1.]).unwrap();
    let points = [
        V3::ZERO,
        V3::X + V3::Y,
        V3::X * 2. - V3::Y,
        V3::X * 3. + V3::Y,
        V3::X * 4.,
    ];
    let c = Curve::new(k, &points, &[1., 0.3, 1., 2., 1.]).unwrap();
    let chords = c.tessellate(0.001).unwrap();
    assert_eq!(chords[0], points[0]);
    assert_eq!(*chords.last().unwrap(), points[4]);
    for i in 0..=500 {
        let t = i as f64 / 500.;
        let p = c.at(t).unwrap();
        assert!(
            chords
                .windows(2)
                .any(|w| point_segment_distance(p.xy(), w[0].xy(), w[1].xy()) <= 0.001)
        );
        if i > 0 && i < 500 && i != 100 && i != 400 {
            let approx = (c.at(t + 1e-6).unwrap() - c.at(t - 1e-6).unwrap()) / 2e-6;
            assert!((c.derivative(t).unwrap() - approx).len() < 1e-6);
        }
    }
    let points = [
        V3::X,
        V3::X + V3::Y,
        V3::Y,
        V3::X + V3::Z,
        V3::X + V3::Y + V3::Z,
        V3::Y + V3::Z,
    ];
    let w = 0.5_f64.sqrt();
    let patch = Surface::new(
        Axis::bezier(3).unwrap(),
        Axis::bezier(2).unwrap(),
        &points,
        &[1., w, 1., 1., w, 1.],
    )
    .unwrap();
    for i in 0..=50 {
        let u = i as f64 / 50.;
        let (p, du, dv) = patch.differential(u, 0.38).unwrap();
        assert!((dv - V3::Z).len() < 1e-12);
        assert!(du.dot(p).abs() < 1e-12);
        assert!((patch.normal(u, 0.38).unwrap() - p.xy().at(0.)).len() < 1e-12);
    }
}

#[test]
fn isolated_plane_crossings_and_ambiguous_contacts() {
    let plane = Plane::new(V3::ZERO, V3::Y).unwrap();
    let quadratic = |y| Curve::bezier(&[V3::Y, V3::new(0.5, y, 0.), V3::X + V3::Y]).unwrap();
    let hits = quadratic(-1.5).intersect_plane(plane).unwrap();
    assert_eq!(hits.len(), 2);
    for ((t, p), x) in hits
        .iter()
        .zip([(5. - 5_f64.sqrt()) / 10., (5. + 5_f64.sqrt()) / 10.])
    {
        assert!((t - x).abs() < 1e-12 && (*p - V3::X * x).len() < 1e-12);
    }
    assert!(quadratic(-1.).intersect_plane(plane).is_err());
    assert!(quadratic(-0.99).intersect_plane(plane).unwrap().is_empty());
    assert!(
        Curve::bezier(&[V3::ZERO, V3::X])
            .unwrap()
            .intersect_plane(plane)
            .is_err()
    );
    let axis = Axis::new(1, vec![0., 0., 0.2, 0.7, 1., 1.]).unwrap();
    let c = Curve::new(
        axis,
        &[V3::Y, V3::X, V3::X * 2. - V3::Y, V3::X * 3. + V3::Y],
        &[1., 1., 2., 1.],
    )
    .unwrap();
    let hits = c.intersect_plane(plane).unwrap();
    assert_eq!(hits.len(), 2);
    assert_eq!(hits[0], (0.2, V3::X));
    assert!((hits[1].0 - 0.9).abs() < 1e-12);
}

#[test]
fn lifted_and_refined_graph_operands() {
    use procore::forge::{Boolean, Solid};
    let cancel = std::sync::atomic::AtomicBool::new(false);
    let linear = Surface::new(
        Axis::bezier(2).unwrap(),
        Axis::bezier(2).unwrap(),
        &[
            V3::new(0., 0., 1.),
            V3::new(4., 0., 2.),
            V3::new(0., 2., 5.),
            V3::new(4., 2., 6.),
        ],
        &[1.; 4],
    )
    .unwrap();
    let axis = Axis::new(2, vec![0., 0., 0., 0.5, 1., 1., 1.]).unwrap();
    let points: Vec<_> = [0., 0.5, 1.5, 2.]
        .into_iter()
        .flat_map(|y| [0., 1., 3., 4.].map(|x| V3::new(x, y, 3.5)))
        .collect();
    let flat = Surface::new(axis.clone(), axis, &points, &[2.; 16]).unwrap();
    let a = Solid::under_surface(linear, 0., &cancel).unwrap();
    let b = Solid::under_surface(flat, 0., &cancel).unwrap();
    let cut = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    let other = b.combine(&a, Boolean::Difference, &cancel).unwrap();
    // Mean positive part of 4v+u-2.5 on the unit square is 49/96.
    assert!((cut.volume() - 49. / 12.).abs() < 1e-8);
    assert!((other.volume() - cut.volume()).abs() < 1e-8);
    for i in 0..=30 {
        let u = i as f64 / 30.;
        let section = cut.nurbs_sections(u).unwrap()[0];
        assert!((section.interval[0] - (2.5 - u) / 4.).abs() < 1e-10);
    }
    procore::facet::Mesh::build(&cut, 0.01).unwrap();
}

#[test]
fn graph_rejects_folded_grid_and_unresolved_datum() {
    use procore::forge::Solid;
    let cancel = std::sync::atomic::AtomicBool::new(false);
    let solid = |p: &[V3], weights: &[f64]| {
        let s = Surface::new(
            Axis::bezier(2).unwrap(),
            Axis::bezier(2).unwrap(),
            p,
            weights,
        )
        .unwrap();
        Solid::under_surface(s, 0., &cancel)
    };
    let mut grid = [V3::Z, V3::Z + V3::X, V3::Z + V3::Y, V3::Z + V3::X + V3::Y];
    // Nonseparable weights on a regular chart still enclose a unit cube.
    let cube = solid(&grid, &[1., 1., 1., 1.3]).unwrap();
    assert!((cube.volume() - 1.).abs() < 1e-8 && (cube.area() - 6.).abs() < 1e-8);
    grid.swap(2, 3);
    assert!(solid(&grid, &[1.; 4]).is_err());
    grid.swap(2, 3);
    grid[3].z = 1e-10;
    assert!(solid(&grid, &[1.; 4]).is_err());
}
