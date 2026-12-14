use procore::{datum::*, facet::*, forge::*};
use std::{collections::HashMap, sync::atomic::AtomicBool};
fn verify(mesh: &Mesh) -> f64 {
    let mut pairs = HashMap::new();
    let mut sum = Sum::default();
    for tri in mesh.indices.as_chunks::<3>().0 {
        let vertices: [Vertex; 3] = std::array::from_fn(|i| mesh.vertices[tri[i] as usize]);
        let [a, b, c] = vertices.map(|v| {
            let [x, y, z] = v.position;
            assert!(v.face == vertices[0].face);
            V3::new(x as f64, y as f64, z as f64)
        });
        assert!((b - a).cross(c - a).len() > 0.);
        sum.add(a.dot(b.cross(c)));
        let ids = vertices.map(|v| v.position.map(|x| if x == 0. { 0 } else { x.to_bits() }));
        for i in 0..3 {
            let edge = (ids[i], ids[(i + 1) % 3]);
            assert!(pairs.insert(edge, true).is_none());
        }
    }
    for &(a, b) in pairs.keys() {
        assert!(pairs.contains_key(&(b, a)));
    }
    sum.get() / 6.
}
#[test]
fn tessellation_closedness_and_monotone_chord_error() {
    let p = Placement {
        origin: V3::new(1234., 45., -100.),
        angle: 1.3,
        scale: 2.,
    };
    let size = V3::new(16., 12., 5.);
    for body in [
        Solid::fillet(size, 3., p),
        Solid::cylinder(5., 7., 0., p),
        Solid::cylinder(5., 7., 4., p),
        Solid::revolve(
            vec![V2::ZERO, V2::new(4., 0.), V2::new(3., 4.), V2::new(0., 8.)],
            p,
        ),
    ] {
        let s = body.unwrap();
        let coarse = Mesh::build(&s, 0.5).unwrap();
        let fine = Mesh::build(&s, 0.002).unwrap();
        assert!(coarse.indices.len() < fine.indices.len());
        let e = (verify(&coarse) - s.volume()).abs();
        let d = (verify(&fine) - s.volume()).abs();
        assert!(d < e && d / s.volume() < 0.001);
        assert_eq!(coarse.edges.len(), fine.edges.len());
        assert_eq!(coarse.faces.len(), fine.faces.len());
    }
}
#[test]
fn planar_tessellation() {
    let size = V3::new(12., 15., 19.);
    let p = Placement::default();
    let a = Solid::block(size, p).unwrap();
    let b = Solid::block(size * 0.5, Placement { origin: V3::Z, ..p }).unwrap();
    let pts = vec![V2::ZERO, V2::new(4., 0.), V2::new(1., 1.), V2::new(0., 4.)];
    for s in [
        Solid::chamfer(size, 3., p),
        Solid::shell(size, 1., p),
        a.combine(&b, Boolean::Difference, &AtomicBool::new(false)),
        Solid::extrude(pts, 4., p),
    ] {
        let s = s.unwrap();
        let mesh = Mesh::build(&s, 0.1).unwrap();
        assert!((verify(&mesh) - s.volume()).abs() < 1e-8);
    }
    let m = Mesh::build(&a, 0.1).unwrap();
    assert_eq!(
        (
            m.indices.len(),
            m.lines.len(),
            m.corners.len(),
            m.faces.len()
        ),
        (36, 24, 8, 6)
    );
}

#[test]
fn partition_planes_are_not_design_edges() {
    let a = Solid::block(V3::new(6., 6., 6.), Placement::default()).unwrap();
    let b = Solid::block(
        V3::new(2., 2., 2.),
        Placement {
            origin: V3::Z * 2.,
            ..Placement::default()
        },
    )
    .unwrap();
    let body = a
        .combine(&b, Boolean::Union, &AtomicBool::new(false))
        .unwrap();
    let mesh = Mesh::build(&body, 0.01).unwrap();
    assert_eq!(mesh.faces.len(), 6);
    assert_eq!(mesh.edges.len(), 12);
    assert_eq!(mesh.corners.len(), 8);
    assert!(mesh.faces.iter().all(|f| f.area == 36.));
    assert!(mesh.edges.iter().all(|e| e.length == 6.));
    assert_eq!(verify(&mesh), 216.);
}

#[test]
fn through_and_blind_circular_cuts() {
    use std::f64::consts::PI;
    let p = Placement::default();
    let stock = Solid::block(V3::new(60., 40., 10.), p).unwrap();
    let flag = AtomicBool::new(false);
    for (z, h, depth, through) in [
        (-1., 12., 10., true),
        (2., 14., 8., false),
        (-1., 6., 5., false),
    ] {
        let bore = Solid::cylinder(
            8.,
            h,
            0.,
            Placement {
                origin: V3::new(-3., 5., z),
                ..p
            },
        )
        .unwrap();
        let result = stock.combine(&bore, Boolean::Difference, &flag).unwrap();
        assert!((result.volume() - (24000. - PI * 64. * depth)).abs() < 1e-9);
        let reference = stock.area() + PI * 16. * depth - if through { 128. * PI } else { 0. };
        assert!((result.area() - reference).abs() < 1e-9);
        let mesh = Mesh::build(&result, 0.001).unwrap();
        assert_eq!(mesh.faces.len(), if through { 7 } else { 8 });
        assert!((verify(&mesh) - result.volume()).abs() < 0.5);
    }
    for (x, z, h) in [(22., -1., 11.), (10., 2., 5.), (0., 15., 8.)] {
        let bore = Solid::cylinder(
            8.,
            h,
            0.,
            Placement {
                origin: V3::new(x, 0., z),
                ..p
            },
        )
        .unwrap();
        let result = stock.combine(&bore, Boolean::Difference, &flag);
        if x == 22. {
            assert!(result.is_err());
            continue;
        }
        let result = result.unwrap();
        let cavity = z == 2.;
        assert_eq!(result.shell_count(), if cavity { 2 } else { 1 });
        let removed = if cavity { PI * 64. * 5. } else { 0. };
        let extra = if cavity { PI * (128. + 80.) } else { 0. };
        assert!((result.volume() - (stock.volume() - removed)).abs() < 1e-8);
        assert!((result.area() - (stock.area() + extra)).abs() < 1e-8);
        assert!((verify(&Mesh::build(&result, 0.001).unwrap()) - result.volume()).abs() < 0.5);
    }
}
#[test]
fn common_axis_ring_booleans() {
    use std::f64::consts::PI;
    let p = Placement::default();
    let cancel = AtomicBool::new(false);
    let a = Solid::cylinder(10., 12., 0., p).unwrap();
    let b = Solid::cylinder(
        5.,
        8.,
        0.,
        Placement {
            origin: V3::Z * 8.,
            ..p
        },
    )
    .unwrap();
    for (op, vol) in [
        (Boolean::Union, 1300.),
        (Boolean::Difference, 1100.),
        (Boolean::Intersection, 100.),
    ] {
        let result = a.combine(&b, op, &cancel).unwrap();
        assert!((result.volume() - vol * PI).abs() < 1e-9);
        let mesh = Mesh::build(&result, 0.002).unwrap();
        assert!((verify(&mesh) / result.volume() - 1.).abs() < 0.001);
    }
    let tool = Solid::cylinder(2., 20., 0., p).unwrap();
    let tube = a.combine(&tool, Boolean::Difference, &cancel).unwrap();
    assert!((tube.volume() - 1152. * PI).abs() < 1e-9);
    let offset = Solid::cylinder(1., 20., 0., Placement { origin: V3::X, ..p }).unwrap();
    let eccentric = a.combine(&offset, Boolean::Difference, &cancel).unwrap();
    assert!((eccentric.volume() - 1188. * PI).abs() < 1e-9);
    assert!((eccentric.area() - (198. + 264.) * PI).abs() < 1e-9);
    assert!(
        (verify(&Mesh::build(&eccentric, 0.001).unwrap()) / eccentric.volume() - 1.).abs() < 0.001
    );
}

#[test]
fn transverse_arcs_and_repeated_cuts() {
    use std::f64::consts::PI;
    let flag = AtomicBool::new(false);
    let p = Placement::default();
    let cylinder = |x| {
        Solid::cylinder(
            3.,
            10.,
            0.,
            Placement {
                origin: V3::X * x,
                ..p
            },
        )
        .unwrap()
    };
    let a = cylinder(0.);
    for i in 1..12 {
        let d = i as f64 * 0.5;
        let b = cylinder(d);
        let theta = (d / 6.).acos();
        let lens = 18. * theta - 0.5 * d * (36. - d * d).sqrt();
        for (op, area, perimeter) in [
            (Boolean::Intersection, lens, 12. * theta),
            (Boolean::Union, 18. * PI - lens, 12. * (PI - theta)),
            (Boolean::Difference, 9. * PI - lens, 6. * PI),
        ] {
            let r = a.combine(&b, op, &flag).unwrap();
            assert!((r.volume() - area * 10.).abs() < 1e-8);
            assert!((r.area() - (2. * area + 10. * perimeter)).abs() < 1e-8);
            let m = Mesh::build(&r, 0.003).unwrap();
            assert!((verify(&m) - r.volume()).abs() < 1.);
        }
    }
    let stock = Solid::block(V3::new(32., 20., 10.), p).unwrap();
    let mut result = stock;
    for (i, x) in [-9., 0., 9.].into_iter().enumerate() {
        result = result
            .combine(&cylinder(x), Boolean::Difference, &flag)
            .unwrap();
        let n = (i + 1) as f64;
        assert!((result.volume() - (6400. - n * 90. * PI)).abs() < 1e-8);
        let mesh = Mesh::build(&result, 0.002).unwrap();
        assert_eq!(mesh.faces.len(), 7 + i);
        assert_eq!(mesh.edges.len(), 14 + 2 * i);
        assert_eq!(
            mesh.edges
                .iter()
                .filter(|e| (e.length - 6. * PI).abs() < 1e-8)
                .count(),
            2 * (i + 1)
        );
        assert!((verify(&mesh) - result.volume()).abs() < 2.);
    }
    let tangent = cylinder(6.);
    assert!(a.combine(&tangent, Boolean::Union, &flag).is_err());
    let round = Solid::fillet(V3::new(20., 16., 10.), 2., p).unwrap();
    let c = cylinder(9.);
    for op in [Boolean::Union, Boolean::Intersection, Boolean::Difference] {
        let r = round.combine(&c, op, &flag).unwrap();
        let mesh = Mesh::build(&r, 0.003).unwrap();
        assert!((verify(&mesh) - r.volume()).abs() < 1.);
    }
}

#[test]
fn crossed_cylinders_steinmetz_and_skew() {
    use std::f64::consts::PI;
    let cancel = AtomicBool::new(false);
    let make = |axis: V3, r: f64, shift: V3| {
        Solid::cylinder_along(shift - axis * 20., axis, r, 40., 0.).unwrap()
    };
    let a = make(V3::Z, 3., V3::ZERO);
    for angle in [0.5, 0.9, PI / 2.] {
        let axis = V3::new(angle.sin(), 0., angle.cos());
        let b = make(axis, 3., V3::ZERO);
        let common = 16. * 27. / (3. * angle.sin());
        for op in [Boolean::Intersection, Boolean::Union] {
            let s = a.combine(&b, op, &cancel).unwrap();
            let volume = if op == Boolean::Intersection {
                common
            } else {
                2. * a.volume() - common
            };
            assert!((s.volume() - volume).abs() < 1e-7);
            if op == Boolean::Intersection {
                assert!((s.area() - 16. * 9. / angle.sin()).abs() < 1e-7);
            }
            let m = Mesh::build(&s, 0.003).unwrap();
            assert!((verify(&m) / s.volume() - 1.).abs() < 0.004);
        }
        assert!(a.combine(&b, Boolean::Difference, &cancel).is_err());
        for offset in [0., 0.5, 2.5] {
            let c = make(axis, 2., V3::Y * offset);
            let lens = a.combine(&c, Boolean::Intersection, &cancel).unwrap();
            let union = a.combine(&c, Boolean::Union, &cancel).unwrap();
            let diff = a.combine(&c, Boolean::Difference, &cancel).unwrap();
            let reverse = c.combine(&a, Boolean::Difference, &cancel).unwrap();
            assert!((union.volume() + lens.volume() - a.volume() - c.volume()).abs() < 1e-7);
            assert!((diff.volume() + lens.volume() - a.volume()).abs() < 1e-7);
            assert!((reverse.volume() + lens.volume() - c.volume()).abs() < 1e-7);
            for s in [lens, union, diff, reverse] {
                let m = Mesh::build(&s, 0.001).unwrap();
                assert!((verify(&m) / s.volume() - 1.).abs() < 0.004);
            }
        }
    }
}
#[test]
fn cone_cut_and_internal_meridian() {
    let cancel = AtomicBool::new(false);
    let p = Placement::default();
    let cone = Solid::revolve(vec![V2::ZERO, V2::new(5., 0.), V2::new(0., 10.)], p).unwrap();
    let cutter = Solid::cylinder(2., 12., 0., p).unwrap();
    let ring = cone.combine(&cutter, Boolean::Difference, &cancel).unwrap();
    assert!(
        (ring.volume() - std::f64::consts::PI * (6. * (25. + 10. + 4.) / 3. - 24.)).abs() < 1e-8
    );
    assert!((verify(&Mesh::build(&ring, 0.001).unwrap()) / ring.volume() - 1.).abs() < 0.002);
    let a = Solid::cylinder(9., 12., 0., p).unwrap();
    let b = Solid::cylinder(
        5.,
        6.,
        3.,
        Placement {
            origin: V3::Z * 3.,
            ..p
        },
    )
    .unwrap();
    let shell = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    assert_eq!(shell.shell_count(), 2);
    assert!((verify(&Mesh::build(&shell, 0.001).unwrap()) / shell.volume() - 1.).abs() < 0.002);
}
#[test]
fn oblique_ellipses() {
    use std::f64::consts::PI;
    let p = Placement::default();
    let cancel = AtomicBool::new(false);
    let a = Solid::block(V3::new(80., 50., 10.), p).unwrap();
    for axis in [
        V3::new(1., 0., 1.),
        V3::new(0., -0.5, -1.),
        V3::new(0.3, 0.2, 1.),
    ] {
        let axis = axis.unit().unwrap();
        let t = Solid::cylinder_along(V3::Z * 5. - axis * 20., axis, 3., 40., 0.).unwrap();
        let depth = 10. / axis.z.abs();
        let vol = depth * PI * 9.;
        let cap = PI * 9. / axis.z.abs();
        let cut = a.combine(&t, Boolean::Difference, &cancel).unwrap();
        assert!((cut.volume() - a.volume() + vol).abs() < 1e-8);
        assert!((cut.area() - a.area() + 2. * cap - 6. * PI * depth).abs() < 1e-8);
        let r = t.combine(&a, Boolean::Difference, &cancel).unwrap();
        assert_eq!(r.shell_count(), 2);
        assert!((r.volume() - t.volume() + vol).abs() < 1e-8);
        let i = a.combine(&t, Boolean::Intersection, &cancel).unwrap();
        let u = a.combine(&t, Boolean::Union, &cancel).unwrap();
        assert!((u.volume() - a.volume() - t.volume() + vol).abs() < 1e-8);
        assert!((i.volume() - vol).abs() < 1e-8);
        for body in [cut, r, i, u] {
            let m = Mesh::build(&body, 0.002).unwrap();
            assert!((verify(&m) / body.volume() - 1.).abs() < 0.002);
        }
    }
}

#[test]
fn arbitrary_rigid_solids_and_planar_clipping() {
    use procore::rigid::Frame;
    let flag = AtomicBool::new(false);
    let a = Solid::block(V3::new(10., 10., 10.), Placement::default()).unwrap();
    let b = Solid::block(V3::new(5., 4., 8.), Placement::default()).unwrap();
    for i in 1..=16 {
        let r = Frame::new(V3::new(1., 2., 3.), i as f64 * 0.12, V3::new(3., -2., 4.)).unwrap();
        let p = b.transformed(r).unwrap();
        let intersection = a.combine(&p, Boolean::Intersection, &flag).unwrap();
        let diff = a.combine(&p, Boolean::Difference, &flag).unwrap();
        let union = a.combine(&p, Boolean::Union, &flag).unwrap();
        assert!((diff.volume() + intersection.volume() - a.volume()).abs() < 1e-7);
        assert!((union.volume() + intersection.volume() - a.volume() - b.volume()).abs() < 1e-7);
        for solid in [diff, union, intersection] {
            let m = Mesh::build(&solid, 0.001).unwrap();
            assert!((verify(&m) - solid.volume()).abs() < 0.002);
        }
    }
    let rotated = Frame::new(V3::new(1., 2., 3.), 0.34, V3::new(1., 3., 4.)).unwrap();
    let cylinder = Solid::cylinder(2., 6., 0., Placement::default()).unwrap();
    let second = Solid::cylinder(
        2.,
        6.,
        0.,
        Placement {
            origin: V3::X,
            ..Default::default()
        },
    )
    .unwrap();
    let local = cylinder.combine(&second, Boolean::Union, &flag).unwrap();
    let moved = cylinder
        .transformed(rotated)
        .unwrap()
        .combine(&second.transformed(rotated).unwrap(), Boolean::Union, &flag)
        .unwrap();
    assert!((local.volume() - moved.volume()).abs() < 1e-8);
    let m = Mesh::build(&moved, 0.001).unwrap();
    assert!((verify(&m) / moved.volume() - 1.).abs() < 0.002);
}

#[test]
fn mixed_curved_shells() {
    use procore::rigid::Frame;
    let flag = AtomicBool::new(false);
    let stock = Solid::cylinder_along(-V3::X * 12., V3::X, 10., 24., 0.).unwrap();
    let cone = Solid::revolve_about(
        vec![V2::ZERO, V2::new(2., 0.), V2::new(0., 4.)],
        -V3::Z * 2.,
        V3::Z,
    )
    .unwrap();
    let cavity = stock.combine(&cone, Boolean::Difference, &flag).unwrap();
    assert_eq!(cavity.shell_count(), 2);
    assert!((cavity.volume() - stock.volume() + cone.volume()).abs() < 1e-8);
    assert_eq!(
        stock
            .combine(&cone, Boolean::Intersection, &flag)
            .unwrap()
            .volume(),
        cone.volume()
    );
    assert_eq!(
        cone.combine(&stock, Boolean::Union, &flag)
            .unwrap()
            .volume(),
        stock.volume()
    );
    assert!(cone.combine(&stock, Boolean::Difference, &flag).is_err());
    let translated = cone
        .transformed(Frame::new(V3::Y, 0., V3::X * 22.).unwrap())
        .unwrap();
    let group = cavity.combine(&translated, Boolean::Union, &flag).unwrap();
    assert_eq!(group.shell_count(), 3);
    assert!((group.volume() - stock.volume()).abs() < 1e-8);
    let rotated = group
        .transformed(Frame::new(V3::new(1., 2., -3.), 0.27, V3::Z * 3.).unwrap())
        .unwrap();
    for s in [cavity, group, rotated] {
        let m = Mesh::build(&s, 0.001).unwrap();
        assert!((verify(&m) / s.volume() - 1.).abs() < 0.001);
    }
}

#[test]
fn mixed_bores_independent_of_order() {
    let p = Placement::default();
    let cancel = AtomicBool::new(false);
    let stock = Solid::block(V3::new(60., 40., 10.), p).unwrap();
    let straight = Solid::cylinder(
        2.,
        16.,
        0.,
        Placement {
            origin: V3::new(-12., 0., -3.),
            ..p
        },
    )
    .unwrap();
    let drill =
        |x| Solid::cylinder_along(V3::new(x, 0., -5.), V3::new(0., 0.5, 1.), 3., 30., 0.).unwrap();
    let angled = drill(10.);
    let cut = |a: &Solid, b: &Solid| a.combine(b, Boolean::Difference, &cancel);
    let first = cut(&stock, &straight).unwrap();
    assert!(cut(&first, &drill(-12.)).is_err());
    let a = cut(&first, &angled).unwrap();
    let b = cut(&cut(&stock, &angled).unwrap(), &straight).unwrap();
    assert!((a.volume() - b.volume()).abs() < 1e-9);
    assert!((a.area() - b.area()).abs() < 1e-9);
    for s in [a, b] {
        let mesh = Mesh::build(&s, 0.002).unwrap();
        assert_eq!(mesh.faces.len(), 8);
        assert!((verify(&mesh) / s.volume() - 1.).abs() < 0.001);
    }
}

#[test]
fn selected_prismatic_blends() {
    use procore::{blend::EdgeBlend, rigid::Frame};
    use std::f64::consts::PI;
    let cancel = AtomicBool::new(false);
    let points =
        [(0., 0.), (8., 0.), (8., 4.), (4., 4.), (4., 7.), (0., 7.)].map(|(x, y)| V2::new(x, y));
    let prism = Solid::extrude(points.to_vec(), 6., Placement::default()).unwrap();
    let select = |i: usize, r| EdgeBlend {
        start: points[i].at(0.),
        end: points[i].at(6.),
        radius: r,
    };
    let picks = [select(1, 1.25), select(3, 0.75), select(4, 0.5)];
    let expected =
        prism.volume() - 6. * (1. - PI / 4.) * (1.25_f64.powi(2) - 0.75_f64.powi(2) + 0.25);
    let result = prism.fillet_edges(&picks, &cancel).unwrap();
    assert!((result.volume() - expected).abs() < 1e-8);
    let mesh = Mesh::build(&result, 0.001).unwrap();
    assert!((verify(&mesh) - expected).abs() < 0.1);
    assert_eq!(mesh.faces.len(), 11);
    let frame = Frame::new(V3::new(1., 2., 1.), 0.73, V3::new(5., 3., 2.)).unwrap();
    let moved = prism.transformed(frame).unwrap();
    let picks2 = picks.map(|e| EdgeBlend {
        start: frame.point(e.end),
        end: frame.point(e.start),
        radius: e.radius,
    });
    let tilted = moved.fillet_edges(&picks2, &cancel).unwrap();
    assert!((tilted.volume() - expected).abs() < 1e-8);
    assert!((verify(&Mesh::build(&tilted, 0.002).unwrap()) - expected).abs() < 0.1);
    let too_large = [select(1, 3.), select(2, 1.)];
    for bad in [
        &too_large[..],
        &[picks[0], picks[0]],
        &[select(0, -1.)],
        &[select(3, 6.)],
    ] {
        assert!(prism.fillet_edges(bad, &cancel).is_err());
    }
    let tri = Solid::extrude(
        vec![V2::ZERO, V2::new(12., 0.), V2::new(6., 6. * 3_f64.sqrt())],
        6.,
        Placement::default(),
    )
    .unwrap();
    let s = tri.fillet_edges(&[select(0, 1.)], &cancel).unwrap();
    assert!((s.volume() - tri.volume() + 6. * (3_f64.sqrt() - PI / 3.)).abs() < 1e-8);
    verify(&Mesh::build(&s, 0.001).unwrap());
}

fn roof(z: [f64; 6], weights: [f64; 3]) -> Solid {
    use procore::spline::*;
    let grid: [V3; 6] =
        std::array::from_fn(|i| V3::new((i % 3) as f64 * 2., (i / 3) as f64 * 2., z[i]));
    let surface = Surface::new(
        Axis::bezier(3).unwrap(),
        Axis::bezier(2).unwrap(),
        &grid,
        &[weights, weights].concat(),
    )
    .unwrap();
    Solid::under_surface(surface, 0., &AtomicBool::new(false)).unwrap()
}

#[test]
fn nurbs_trimmed_booleans() {
    let flag = AtomicBool::new(false);
    // A = 2 + 2v + 2u(1-u), B = 3. The trim is v = 1/2 - u(1-u).
    let a = roof([2., 3., 2., 4., 5., 4.], [1.; 3]);
    let b = Solid::block(
        V3::new(4., 2., 3.),
        Placement {
            origin: V3::new(2., 1., 0.),
            ..Default::default()
        },
    )
    .unwrap();
    let intersect = a.combine(&b, Boolean::Intersection, &flag).unwrap();
    let union = a.combine(&b, Boolean::Union, &flag).unwrap();
    let diff = a.combine(&b, Boolean::Difference, &flag).unwrap();
    let reverse = b.combine(&a, Boolean::Difference, &flag).unwrap();
    // Integral of (1/2-u+u^2)^2 over the unit interval = 7/60.
    let wedge = 8. * 7. / 60.;
    assert!((a.volume() - 8. * (3. + 1. / 3.)).abs() < 1e-8);
    assert!((reverse.volume() - wedge).abs() < 1e-8);
    assert!((intersect.volume() - 24. + wedge).abs() < 1e-8);
    assert!((union.volume() - a.volume() - wedge).abs() < 1e-8);
    assert!((diff.volume() + intersect.volume() - a.volume()).abs() < 1e-8);
    for i in 0..=20 {
        let u = i as f64 / 20.;
        let sections = diff.nurbs_sections(u).unwrap();
        assert_eq!(sections.len(), 1);
        let s = sections[0];
        assert!(!s.swapped);
        let v = s.interval[0];
        assert!((v - (0.5 - u * (1. - u))).abs() < 1e-10);
        let lower = diff.nurbs_support(s.lower).unwrap().at(u, v).unwrap();
        let upper = diff.nurbs_support(s.upper).unwrap().at(u, v).unwrap();
        assert!((lower - upper).len() < 1e-9);
    }
    for s in [&a, &union, &diff, &intersect, &reverse] {
        let mesh = Mesh::build(s, 0.008).unwrap();
        assert!((verify(&mesh) - s.volume()).abs() < 0.05);
    }
    let chained = union.combine(&a, Boolean::Difference, &flag).unwrap();
    assert!((chained.volume() - reverse.volume()).abs() < 1e-9);
}

#[test]
fn rational_roofs_and_multiple_trim_loops() {
    let cancel = AtomicBool::new(false);
    let w = [1., 0.7, 1.];
    let a = roof([2., 3., 2., 5., 6., 5.], w);
    let b = roof([4., 2.5, 4., 4., 4.5, 4.], w);
    let union = a.combine(&b, Boolean::Union, &cancel).unwrap();
    let common = a.combine(&b, Boolean::Intersection, &cancel).unwrap();
    assert!((a.volume() + b.volume() - union.volume() - common.volume()).abs() < 1e-7);
    assert!((a.area() + b.area() - union.area() - common.area()).abs() < 1e-7);
    for s in [&common, &union] {
        let mesh = Mesh::build(s, 0.01).unwrap();
        assert!((verify(&mesh) / s.volume() - 1.).abs() < 0.005);
    }
    let a = roof([4., 1., 4., 4., 1., 4.], [1.; 3]);
    let b = roof([3.; 6], [1.; 3]);
    let two = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    assert_eq!(two.shell_count(), 2);
    assert!(two.nurbs_sections(0.4).unwrap()[0].swapped);
    assert!((verify(&Mesh::build(&two, 0.005).unwrap()) - two.volume()).abs() < 0.04);
    let tangent = roof([4., 2., 4., 4., 2., 4.], [1.; 3]);
    assert!(tangent.combine(&b, Boolean::Intersection, &cancel).is_err());
}

#[test]
fn rolling_ball_box_and_tilted_wedge() {
    use procore::rigid::Frame;
    use std::f64::consts::PI;
    let cancel = AtomicBool::new(false);
    let stock = Solid::block(V3::new(10., 8., 6.), Placement::default()).unwrap();
    let b = stock.fillet_all(1., &cancel).unwrap();
    let area = 2. * (8. * 6. + 8. * 4. + 6. * 4.) + 2. * PI * 18. + 4. * PI;
    let volume = 8. * 6. * 4. + 2. * (8. * 6. + 8. * 4. + 6. * 4.) + PI * 18. + 4. * PI / 3.;
    assert!((b.volume() - volume).abs() < 1e-8 && (b.area() - area).abs() < 1e-8);
    let m = Mesh::build(&b, 0.003).unwrap();
    assert_eq!(
        (m.faces.len(), m.edges.len(), m.corners.len()),
        (26, 48, 24)
    );
    assert!((verify(&m) - volume).abs() < 0.2);
    assert!(stock.fillet_all(3., &cancel).is_err());
    let w = Solid::extrude(
        vec![V2::ZERO, V2::new(10., 0.), V2::new(3., 7.)],
        5.,
        Placement::default(),
    )
    .unwrap();
    let pose = Frame::new(V3::new(3., 5., 6.), 0.42, V3::new(-10., 2., 7.)).unwrap();
    let a = w.fillet_all(0.7, &cancel).unwrap();
    let tilted = w
        .transformed(pose)
        .unwrap()
        .fillet_all(0.7, &cancel)
        .unwrap();
    assert!((a.area() - tilted.area()).abs() < 1e-8);
    assert!((a.volume() - tilted.volume()).abs() < 1e-8);
    assert!((verify(&Mesh::build(&tilted, 0.004).unwrap()) / a.volume() - 1.).abs() < 0.002);
}

#[test]
fn cylindrical_trim_of_a_curved_surface() {
    let cancel = AtomicBool::new(false);
    let a = roof([2., 3., 2., 4., 5., 4.], [1.; 3]);
    let radius = 0.65;
    let b = Solid::cylinder_along(V3::new(2., 1., -1.), V3::Z, radius, 8., 0.).unwrap();
    // Centered disk. Mean roof height = 3.5 - E[(x-2)^2]/8.
    let expected = std::f64::consts::PI * radius * radius * (3.5 - radius * radius / 32.);
    let i = a.combine(&b, Boolean::Intersection, &cancel).unwrap();
    let u = a.combine(&b, Boolean::Union, &cancel).unwrap();
    let d = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    let rev = b.combine(&a, Boolean::Difference, &cancel).unwrap();
    assert_eq!(rev.shell_count(), 2);
    assert!((i.volume() - expected).abs() < 1e-9);
    assert!((u.area() + i.area() - a.area() - b.area()).abs() < 1e-7);
    assert!((d.volume() + expected - a.volume()).abs() < 1e-9);
    assert!((rev.volume() + expected - b.volume()).abs() < 1e-9);
    for s in [i, u, d, rev] {
        let mesh = Mesh::build(&s, 0.006).unwrap();
        assert!((verify(&mesh) / s.volume() - 1.).abs() < 0.005);
    }
}

#[test]
fn sphere_lens_bore_and_rim_fillets() {
    use std::f64::consts::PI;
    let flag = AtomicBool::new(false);
    let a = Solid::sphere(V3::ZERO, 3.).unwrap();
    let b = Solid::sphere(V3::new(1., 2., 2.), 3.).unwrap();
    assert!((a.volume() - 36. * PI).abs() < 1e-8);
    assert!((a.area() - 36. * PI).abs() < 1e-8);
    let lens = a.combine(&b, Boolean::Intersection, &flag).unwrap();
    let union = a.combine(&b, Boolean::Union, &flag).unwrap();
    let cut = a.combine(&b, Boolean::Difference, &flag).unwrap();
    let exact = PI * (12. + 3.) * 9. / 12.;
    assert!((lens.volume() - exact).abs() < 1e-8);
    assert!((lens.area() - 18. * PI).abs() < 1e-8);
    assert!((union.volume() + exact - 2. * a.volume()).abs() < 1e-8);
    assert!((cut.volume() + exact - a.volume()).abs() < 1e-8);
    let hollow = a
        .combine(
            &Solid::sphere(V3::ZERO, 2.).unwrap(),
            Boolean::Difference,
            &flag,
        )
        .unwrap();
    assert_eq!(hollow.shell_count(), 2);
    let drill = Solid::cylinder_along(-V3::X * 6., V3::X, 1., 12., 0.).unwrap();
    let band = a.combine(&drill, Boolean::Difference, &flag).unwrap();
    assert!((band.volume() - 4. * PI / 3. * 8_f64.powf(1.5)).abs() < 1e-8);
    let barrel = Solid::cylinder_along(-V3::X * 3., V3::X, 3., 6., 0.).unwrap();
    let fillet = barrel
        .fillet_rims(&[(V2::new(3., 0.), 0.5), (V2::new(3., 6.), 0.75)], &flag)
        .unwrap();
    // Pappus: subtract a quarter disk from each radius-by-radius
    // corner square, then revolve that removed section around the axis.
    let loss = |r: f64| 2. * PI * ((3. - r) * r * r * (1. - PI / 4.) + r.powi(3) / 6.);
    assert!((fillet.volume() - barrel.volume() + loss(0.5) + loss(0.75)).abs() < 1e-8);
    let bored = fillet.combine(&drill, Boolean::Difference, &flag).unwrap();
    assert!((bored.volume() - fillet.volume() + 6. * PI).abs() < 1e-8);
    assert!(barrel.fillet_rims(&[(V2::new(3., 6.), 3.)], &flag).is_err());
    for solid in [a, lens, union, cut, hollow, band, fillet, bored] {
        let mesh = Mesh::build(&solid, 0.003).unwrap();
        assert!((verify(&mesh) / solid.volume() - 1.).abs() < 0.005);
    }
}

#[test]
fn rational_closed_rim_and_failure_boundaries() {
    let flag = AtomicBool::new(false);
    let a = roof([2., 3., 2., 4., 5., 4.], [1., 0.7, 1.]);
    let make = |x, r| Solid::cylinder_along(V3::new(x, 1., 0.), V3::Z, r, 8., 0.).unwrap();
    let b = make(1.8, 0.5);
    let trim = a.combine(&b, Boolean::Difference, &flag).unwrap();
    for k in 0..=72 {
        let angle = std::f64::consts::TAU * k as f64 / 72.;
        let (uv, p) = trim.nurbs_bore_rim(angle).unwrap();
        assert!(((p.xy() - V2::new(1.8, 1.)).len() - 0.5).abs() < 1e-11);
        assert_eq!(trim.nurbs_support(1).unwrap().at(uv.x, uv.y).unwrap(), p);
    }
    for op in [Boolean::Union, Boolean::Intersection, Boolean::Difference] {
        let s = a.combine(&b, op, &flag).unwrap();
        let m = Mesh::build(&s, 0.008).unwrap();
        assert!((verify(&m) / s.volume() - 1.).abs() < 0.01);
    }
    assert!(
        a.combine(&make(0.5, 0.5), Boolean::Difference, &flag)
            .is_err()
    );
    assert!(Mesh::build_cancellable(&trim, 0.001, &AtomicBool::new(true)).is_err());
    assert!(
        a.combine(&b, Boolean::Union, &AtomicBool::new(true))
            .is_err()
    );
}

#[test]
fn layered_spline_booleans() {
    let cancel = AtomicBool::new(false);
    let make = |h: f64| roof([h, h + 0.4, h, h, h + 0.4, h], [1.; 3]);
    let bottom = make(1.);
    let top = make(5.)
        .combine(&make(3.), Boolean::Difference, &cancel)
        .unwrap();
    let assembly = bottom.combine(&top, Boolean::Union, &cancel).unwrap();
    assert_eq!(assembly.shell_count(), 2);
    assert_eq!(assembly.nurbs_sections(0.5).unwrap().len(), 2);
    assert!((assembly.volume() - bottom.volume() - 16.).abs() < 1e-8);
    let mesh = Mesh::build(&assembly, 0.005).unwrap();
    assert!((verify(&mesh) - assembly.volume()).abs() < 0.04);
    let a = roof([3.5, 4., 3.5, 5.5, 6., 5.5], [1.; 3]);
    let cut = assembly
        .combine(&a, Boolean::Intersection, &cancel)
        .unwrap();
    assert_eq!(cut.shell_count(), 2);
    assert!(cut.volume() < assembly.volume() && cut.volume() > bottom.volume());
    verify(&Mesh::build(&cut, 0.005).unwrap());
}

#[test]
fn changing_radius_and_reentrant_rolls() {
    use procore::blend::{EdgeBlend, VariableBlend};
    use std::f64::consts::PI;
    let cancel = AtomicBool::new(false);
    let points = [
        (0., 0.),
        (12., 0.),
        (12., 6.),
        (6., 6.),
        (6., 12.),
        (0., 12.),
    ]
    .map(|(x, y)| V2::new(x, y));
    let stock = Solid::extrude(points.to_vec(), 8., Placement::default()).unwrap();
    let edges = points.map(|p| EdgeBlend {
        start: p.at(0.),
        end: p.at(8.),
        radius: 1.,
    });
    let v = |i: usize, a, b| VariableBlend {
        start: edges[i].start,
        end: edges[i].end,
        start_radius: a,
        end_radius: b,
    };
    let blends = [v(1, 0.5, 2.), v(3, 1., 1.5)];
    let tapered = stock.fillet_variable(&blends, &cancel).unwrap();
    let removed = (0.25 + 1. + 4. - 1. - 1.5 - 2.25) * 8. / 3. * (1. - PI / 4.);
    assert!((stock.volume() - removed - tapered.volume()).abs() < 1e-8);
    let r = 0.25;
    let rolled = stock.fillet_corners(&edges, r, &cancel).unwrap();
    let section = 108. - 4. * (1. - PI / 4.);
    let p = 48. - 6. * (2. - PI / 2.);
    let expected =
        section * 8. - 2. * (p * r * r * (1. - PI / 4.) - PI * r * r * r * (5. / 3. - PI / 2.));
    assert!((rolled.volume() - expected).abs() < 1e-8);
    for body in [tapered, rolled] {
        let fine = Mesh::build(&body, 0.002).unwrap();
        assert!((verify(&fine) - body.volume()).abs() < 0.1);
    }
    assert!(stock.fillet_variable(&[v(1, 1., 7.)], &cancel).is_err());
    assert!(stock.fillet_corners(&edges, 1., &cancel).is_err());
}

fn panel(z: f64, slope: f64) -> procore::spline::Surface {
    use procore::spline::*;
    let p: [V3; 6] = std::array::from_fn(|i| {
        let u = (i % 3) as f64 / 2.;
        let v = (i / 3) as f64;
        let bulge = if i % 3 == 1 { 0.5 } else { 0. };
        V3::new(10. * u, 8. * v + bulge, z + slope * u + bulge * 2. + v)
    });
    Surface::new(
        Axis::bezier(3).unwrap(),
        Axis::bezier(2).unwrap(),
        &p,
        &[1.; 6],
    )
    .unwrap()
}
fn box_uv(low: f64, high: f64) -> Vec<V2> {
    vec![
        V2::new(low, low),
        V2::new(high, low),
        V2::new(high, high),
        V2::new(low, high),
    ]
}
#[test]
fn nested_uv_material_and_curved_cavity() {
    let cancel = AtomicBool::new(false);
    let square = box_uv(0., 1.);
    let void = box_uv(0.2, 0.8);
    let island = box_uv(0.4, 0.6);
    let shape = Solid::trimmed_nurbs(
        panel(0., 0.),
        panel(3., 1.),
        vec![void.clone(), island, square.clone()],
        &cancel,
    )
    .unwrap();
    assert_eq!(shape.shell_count(), 2);
    assert_eq!(
        shape
            .trim_faces()
            .unwrap()
            .iter()
            .filter(|c| c.loops.len() == 2)
            .count(),
        2
    );
    assert!((shape.volume() - 80. * 3.5 * (1. - 0.36 + 0.04)).abs() < 1e-8);
    let mesh = Mesh::build(&shape, 0.02).unwrap();
    assert!((verify(&mesh) - shape.volume()).abs() < 0.08);
    let a =
        Solid::trimmed_nurbs(panel(0., 0.), panel(3., 1.), vec![square.clone()], &cancel).unwrap();
    let b =
        Solid::trimmed_nurbs(panel(1., 0.), panel(2., 0.), vec![void.clone()], &cancel).unwrap();
    let cavity = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    assert_eq!(cavity.shell_count(), 2);
    assert!((cavity.volume() - 280. + 80. * 0.36).abs() < 1e-8);
    let tool =
        Solid::trimmed_nurbs(panel(-1., 0.), panel(6., 0.), vec![void.clone()], &cancel).unwrap();
    let bore = cavity.combine(&tool, Boolean::Difference, &cancel).unwrap();
    assert!((bore.volume() - 280. * 0.64).abs() < 1e-8);
    assert_eq!(bore.shell_count(), 1);
    for body in [cavity, bore] {
        let m = Mesh::build(&body, 0.01).unwrap();
        assert!((verify(&m) / body.volume() - 1.).abs() < 0.002);
    }
    assert!(
        Solid::trimmed_nurbs(
            panel(0., 0.),
            panel(3., 1.),
            vec![void, box_uv(0.5, 0.9)],
            &cancel
        )
        .is_err()
    );
}
#[test]
fn crossing_trim_network_on_curved_supports() {
    let cancel = AtomicBool::new(false);
    let cut =
        |path| Solid::trimmed_nurbs(panel(0., 0.), panel(3., 1.), vec![path], &cancel).unwrap();
    let a = cut(box_uv(0.1, 0.9));
    let b = cut(vec![
        V2::new(0.5, 0.),
        V2::new(1., 0.5),
        V2::new(0.5, 1.),
        V2::new(0., 0.5),
    ]);
    for (op, uv_area) in [
        (Boolean::Union, 0.68),
        (Boolean::Intersection, 0.46),
        (Boolean::Difference, 0.18),
    ] {
        let shape = a.combine(&b, op, &cancel).unwrap();
        assert!((shape.volume() - 280. * uv_area).abs() < 1e-8);
        let mesh = Mesh::build(&shape, 0.02).unwrap();
        assert!((verify(&mesh) / shape.volume() - 1.).abs() < 0.002);
    }
}

#[test]
fn crossings_on_noncartesian_freeform_sheets() {
    let cancel = AtomicBool::new(false);
    let a = Solid::under_surface(panel(2., 2.), 0., &cancel).unwrap();
    let b = Solid::under_surface(panel(3., 0.), 0., &cancel).unwrap();
    let wedge = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    let union = b.combine(&a, Boolean::Union, &cancel).unwrap();
    let intersect = a.combine(&b, Boolean::Intersection, &cancel).unwrap();
    assert!((wedge.volume() - 20.).abs() < 1e-8);
    assert!((union.area() + intersect.area() - a.area() - b.area()).abs() < 1e-7);
    for body in [wedge, union, intersect] {
        let m = Mesh::build(&body, 0.008).unwrap();
        assert!((verify(&m) / body.volume() - 1.).abs() < 0.002);
    }
}

#[test]
fn trims_across_nurbs_knots() {
    use procore::spline::*;
    let axis = Axis::new(2, vec![0., 0., 0., 0.3, 1., 1., 1.]).unwrap();
    let sheet = |z| {
        let p: Vec<_> = [0., 0.15, 0.65, 1.]
            .into_iter()
            .flat_map(|y| [0., 0.15, 0.65, 1.].map(|x| V3::new(x, y, z + x * y)))
            .collect();
        Surface::new(axis.clone(), axis.clone(), &p, &[1.; 16]).unwrap()
    };
    let s = Solid::trimmed_nurbs(
        sheet(0.),
        sheet(2.),
        vec![box_uv(0.05, 0.9), box_uv(0.2, 0.6)],
        &AtomicBool::new(false),
    )
    .unwrap();
    assert!((s.volume() - 2. * (0.85 * 0.85 - 0.16)).abs() < 1e-8);
    assert!((verify(&Mesh::build(&s, 0.005).unwrap()) - s.volume()).abs() < 0.005);
}

#[test]
fn ordinary_tools_on_rational_roof() {
    let cancel = AtomicBool::new(false);
    let a = roof([2., 3., 2., 4., 5., 4.], [1., 0.8, 1.]);
    let cutter = |x| {
        Solid::block(
            V3::new(0.6, 1., 8.),
            Placement {
                origin: V3::new(x, 1., -1.),
                ..Default::default()
            },
        )
        .unwrap()
    };
    let b = cutter(1.);
    let first = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    let plug = b.combine(&a, Boolean::Intersection, &cancel).unwrap();
    let union = a.combine(&b, Boolean::Union, &cancel).unwrap();
    assert!((first.volume() + plug.volume() - a.volume()).abs() < 1e-7);
    assert!((union.area() + plug.area() - a.area() - b.area()).abs() < 1e-7);
    let second = first
        .combine(&cutter(3.), Boolean::Difference, &cancel)
        .unwrap();
    assert!((second.volume() + 2. * plug.volume() - a.volume()).abs() < 1e-7);
    assert!(
        second
            .trim_faces()
            .unwrap()
            .iter()
            .any(|f| f.loops.len() == 3)
    );
    for s in [first, plug, union, second] {
        let mesh = Mesh::build(&s, 0.02).unwrap();
        assert!((verify(&mesh) / s.volume() - 1.).abs() < 0.005);
    }
}

#[test]
fn nonlinear_radius_law_and_direction() {
    use procore::blend::CubicBlend;
    let flag = AtomicBool::new(false);
    let a = Solid::block(V3::new(12., 10., 8.), Placement::default()).unwrap();
    let start = V3::new(6., 5., 0.);
    let end = start + V3::Z * 8.;
    let edge = CubicBlend {
        start,
        end,
        radii: [1., 3., 3., 1.],
    };
    let b = a.fillet_cubic(&[edge], &flag).unwrap();
    // r(t)=1+6t(1-t). Integral of r² over [0,1] = 1+2+36/30.
    let expected = a.volume() - 8. * (1. - std::f64::consts::PI / 4.) * 4.2;
    assert!((b.volume() - expected).abs() < 1e-8);
    let coarse = verify(&Mesh::build(&b, 0.04).unwrap());
    let fine = verify(&Mesh::build(&b, 0.002).unwrap());
    assert!((fine - expected).abs() < (coarse - expected).abs());
    assert!((fine - expected).abs() < 0.05);
    let f = a
        .fillet_cubic(
            &[CubicBlend {
                radii: [0.5, 3., 1., 2.],
                ..edge
            }],
            &flag,
        )
        .unwrap();
    let g = a
        .fillet_cubic(
            &[CubicBlend {
                start: end,
                end: start,
                radii: [2., 1., 3., 0.5],
            }],
            &flag,
        )
        .unwrap();
    assert!((f.volume() - g.volume()).abs() < 1e-8);
    assert!((f.area() - g.area()).abs() < 1e-8);
    for r in [0., f64::NAN, 12.] {
        assert!(
            a.fillet_cubic(
                &[CubicBlend {
                    radii: [1., r, 1., 1.],
                    ..edge
                }],
                &flag
            )
            .is_err()
        );
    }
    assert!(a.fillet_cubic(&[edge], &AtomicBool::new(true)).is_err());
}

#[test]
fn curved_trim_networks() {
    use procore::spline::mantle::TrimEdge;
    use std::f64::consts::PI;
    let cancel = AtomicBool::new(false);
    let ring = |x: f64, r: f64| {
        let p = V2::new(x + r, 0.5);
        vec![TrimEdge::Arc {
            start: p,
            end: p,
            center: V2::new(x, 0.5),
            ccw: true,
        }]
    };
    let construct = |paths| Solid::curved_nurbs(panel(0., 0.), panel(2., 0.), paths, &cancel);
    let a = construct(vec![ring(0.375, 0.25)]).unwrap();
    let b = construct(vec![ring(0.625, 0.25)]).unwrap();
    let disk = PI / 16.;
    let lens = 2. * disk / 3. - 3_f64.sqrt() / 32.;
    assert!((a.volume() - 160. * disk).abs() < 1e-8);
    for (op, reference) in [
        (Boolean::Intersection, lens),
        (Boolean::Union, 2. * disk - lens),
        (Boolean::Difference, disk - lens),
    ] {
        let body = a.combine(&b, op, &cancel).unwrap();
        assert!((body.volume() - 160. * reference).abs() < 1e-7);
        assert!(
            body.trim_faces()
                .unwrap()
                .iter()
                .flat_map(|f| &f.boundaries)
                .flatten()
                .all(|e| matches!(e, TrimEdge::Arc { .. }))
        );
        let mesh = Mesh::build(&body, 0.004).unwrap();
        assert!((verify(&mesh) / body.volume() - 1.).abs() < 0.004);
    }
    let annulus = construct(vec![ring(0.5, 0.375), ring(0.5, 0.125)]).unwrap();
    assert!((annulus.volume() - 160. * PI * 0.125).abs() < 1e-8);
    let rect = Solid::trimmed_nurbs(
        panel(0., 0.),
        panel(2., 0.),
        vec![box_uv(0.2, 0.8)],
        &cancel,
    )
    .unwrap();
    let notched = annulus
        .combine(&rect, Boolean::Intersection, &cancel)
        .unwrap();
    let faces = notched.trim_faces().unwrap();
    assert!(faces.iter().any(|f| f.boundaries.len() == 2));
    for body in [annulus, notched] {
        let m = Mesh::build(&body, 0.003).unwrap();
        assert!((verify(&m) / body.volume() - 1.).abs() < 0.004);
    }
    assert!(construct(vec![ring(0.375, 0.25), ring(0.625, 0.25)]).is_err());
    assert!(construct(vec![ring(0.5, 0.56)]).is_err());
}

#[test]
fn closed_implicit_intersection() {
    use procore::spline::{Axis, Surface};
    let cancel = AtomicBool::new(false);
    // Unit paraboloid above a plane inside a circle of radius 0.32.
    let r = 0.32;
    let sheet = |bump: bool| {
        let xyz: Vec<_> = (0..9)
            .map(|k| {
                let (i, j) = (k % 3, k / 3);
                let q = [0.25, -0.25, 0.25];
                V3::new(
                    i as f64 / 2.,
                    j as f64 / 2.,
                    if bump { 1. + r * r - q[i] - q[j] } else { 1. },
                )
            })
            .collect();
        Solid::under_surface(
            Surface::new(
                Axis::bezier(3).unwrap(),
                Axis::bezier(3).unwrap(),
                &xyz,
                &[1.; 9],
            )
            .unwrap(),
            0.,
            &cancel,
        )
        .unwrap()
    };
    let (a, b) = (sheet(true), sheet(false));
    let diff = a.combine(&b, Boolean::Difference, &cancel).unwrap();
    let expected = std::f64::consts::PI * r.powi(4) / 2.;
    assert!((diff.volume() - expected).abs() < 1e-9);
    let paths = diff.seam_paths().unwrap();
    for i in 0..paths[0][0] {
        let (p, a, b) = diff.seam_point(0, 0, i, 0.41).unwrap();
        assert!((a - b).len() < 1e-10);
        assert!(((p - V2::new(0.5, 0.5)).len() - r).abs() < 1e-10);
    }
    let union = a.combine(&b, Boolean::Union, &cancel).unwrap();
    let meet = b.combine(&a, Boolean::Intersection, &cancel).unwrap();
    assert!((union.volume() - 1. - expected).abs() < 1e-9);
    assert!((meet.volume() + expected - a.volume()).abs() < 1e-9);
    for s in [union, meet, diff] {
        let m = Mesh::build(&s, 0.002).unwrap();
        assert!((verify(&m) - s.volume()).abs() < 0.002);
    }
}

#[test]
fn corner_to_corner_region_and_rational_seam() {
    use procore::spline::{Axis, Surface};
    let cancel = AtomicBool::new(false);
    for w in [1., 1.25] {
        let make = |slope: bool| {
            let control: [V3; 4] = std::array::from_fn(|i| {
                let x = (i % 2) as f64;
                let y = (i / 2) as f64;
                V3::new(
                    x,
                    y,
                    if slope {
                        1.625 - x - y + 0.5 * x * y
                    } else {
                        1.
                    },
                )
            });
            let surface = Surface::new(
                Axis::bezier(2).unwrap(),
                Axis::bezier(2).unwrap(),
                &control,
                &[1., w, 1., 1.],
            )
            .unwrap();
            Solid::under_surface(surface, 0., &cancel).unwrap()
        };
        let (a, b) = (make(true), make(false));
        let small = a.combine(&b, Boolean::Difference, &cancel).unwrap();
        let reverse = b.combine(&a, Boolean::Difference, &cancel).unwrap();
        let inter = a.combine(&b, Boolean::Intersection, &cancel).unwrap();
        let union = a.combine(&b, Boolean::Union, &cancel).unwrap();
        assert!((inter.volume() + small.volume() - a.volume()).abs() < 1e-8);
        assert!((inter.volume() + reverse.volume() - b.volume()).abs() < 1e-8);
        assert!((union.area() + inter.area() - a.area() - b.area()).abs() < 1e-8);
        for s in [small, reverse, inter, union] {
            let mesh = Mesh::build(&s, 0.006).unwrap();
            assert!((verify(&mesh) - s.volume()).abs() < 0.005);
        }
    }
}

#[test]
fn invalid_and_tangent_trim_contacts() {
    use procore::spline::mantle::TrimEdge::{Arc, Line};
    let flag = AtomicBool::new(false);
    let a = V2::new(0.1, 0.5);
    let b = V2::new(0.9, 0.5);
    let c = V2::new(0.5, 0.5);
    let build = |wire| Solid::curved_nurbs(panel(0., 0.), panel(2., 0.), vec![wire], &flag);
    let arc = Arc {
        start: a,
        end: b,
        center: c,
        ccw: true,
    };
    let body = build(vec![arc, Line { start: b, end: a }]).unwrap();
    assert!((body.volume() - 160. * std::f64::consts::PI * 0.08).abs() < 1e-8);
    verify(&Mesh::build(&body, 0.005).unwrap());
    assert!(build(vec![arc]).is_err());
    assert!(build(vec![arc, Line { start: b, end: c }]).is_err());
    assert!(
        build(vec![
            arc,
            Arc {
                start: b,
                end: a,
                center: c,
                ccw: false
            }
        ])
        .is_err()
    );
    assert!(
        build(vec![
            Arc {
                start: a,
                end: b,
                center: V2::ZERO,
                ccw: true
            },
            Line { start: b, end: a }
        ])
        .is_err()
    );
}

#[test]
fn implicit_loops_cross_multiple_knot_spans() {
    use procore::spline::{Axis, Surface};
    let flag = AtomicBool::new(false);
    let make = |peak: bool| {
        let knots = Axis::new(2, vec![0., 0., 0., 0.5, 1., 1., 1.]).unwrap();
        let p: Vec<_> = (0..16)
            .map(|k| {
                let (i, j) = (k % 4, k / 4);
                // The inserted knot changes only the polynomial basis.
                let x = [0., 0.25, 0.75, 1.];
                let q = [0.25, 0., 0., 0.25];
                V3::new(x[i], x[j], if peak { 1.09 - q[i] - q[j] } else { 1. })
            })
            .collect();
        Solid::under_surface(
            Surface::new(knots.clone(), knots, &p, &[1.; 16]).unwrap(),
            0.,
            &flag,
        )
        .unwrap()
    };
    let cap = make(true)
        .combine(&make(false), Boolean::Difference, &flag)
        .unwrap();
    assert!((cap.volume() - std::f64::consts::PI * 0.09 * 0.09 / 2.).abs() < 1e-9);
    assert!((verify(&Mesh::build(&cap, 0.002).unwrap()) - cap.volume()).abs() < 0.0005);
}

#[test]
fn rational_scalar_trim_with_closed_hole() {
    use procore::spline::{Axis, Surface};
    let cancel = AtomicBool::new(false);
    let net = |h| {
        let p: Vec<_> = (0..9)
            .map(|k| {
                let x = (k % 3) as f64 / 2.;
                let y = (k / 3) as f64 / 2.;
                V3::new(x, y, h + 0.2 * x * y)
            })
            .collect();
        Surface::new(
            Axis::bezier(3).unwrap(),
            Axis::bezier(3).unwrap(),
            &p,
            &[1.; 9],
        )
        .unwrap()
    };
    let q = [0.25, -0.25, 0.25];
    let field: [f64; 9] = std::array::from_fn(|i| 0.16 - q[i % 3] - 2. * q[i / 3]);
    let ellipse = Solid::implicit_nurbs(net(0.), net(2.), &field, &cancel).unwrap();
    let hole = Solid::implicit_nurbs(net(0.), net(2.), &field.map(|v| -v), &cancel).unwrap();
    assert!((ellipse.volume() - 0.32 * std::f64::consts::PI / 2_f64.sqrt()).abs() < 1e-8);
    assert!((ellipse.volume() + hole.volume() - 2.).abs() < 1e-8);
    assert_eq!(hole.seam_paths().unwrap()[0].len(), 2);
    for s in [ellipse, hole] {
        let mesh = Mesh::build(&s, 0.002).unwrap();
        assert!((verify(&mesh) - s.volume()).abs() < 0.01);
    }
}

#[test]
fn repeated_round_and_rotated_prismatic_tools_on_freeform_roof() {
    use procore::spline::{Axis, Surface};
    let flag = AtomicBool::new(false);
    let stock = Solid::under_surface(
        Surface::new(
            Axis::bezier(2).unwrap(),
            Axis::bezier(2).unwrap(),
            &[
                V3::new(0., 0., 3.),
                V3::new(10., 0., 4.),
                V3::new(0., 10., 5.),
                V3::new(10., 10., 7.),
            ],
            &[1.; 4],
        )
        .unwrap(),
        0.,
        &flag,
    )
    .unwrap();
    let bore = |x: f64| {
        Solid::cylinder(
            1.,
            10.,
            0.,
            Placement {
                origin: V3::new(x, 3., -1.),
                ..Default::default()
            },
        )
        .unwrap()
    };
    let one = stock
        .combine(&bore(3.), Boolean::Difference, &flag)
        .unwrap();
    let two = one.combine(&bore(7.), Boolean::Difference, &flag).unwrap();
    let mean = |x: f64, y: f64| 3. + 0.1 * x + 0.2 * y + 0.01 * x * y;
    assert!(
        (two.volume() - stock.volume() + std::f64::consts::PI * (mean(3., 3.) + mean(7., 3.)))
            .abs()
            < 1e-7
    );
    let box_tool = Solid::block(
        V3::new(2., 2., 12.),
        Placement {
            origin: V3::new(5., 7., -2.),
            angle: 0.53,
            ..Default::default()
        },
    )
    .unwrap();
    let result = two.combine(&box_tool, Boolean::Difference, &flag).unwrap();
    assert!((result.volume() - two.volume() + 4. * mean(5., 7.)).abs() < 1e-7);
    assert!(
        result
            .trim_faces()
            .unwrap()
            .iter()
            .any(|f| f.boundaries.len() == 4)
    );
    assert!((verify(&Mesh::build(&result, 0.01).unwrap()) - result.volume()).abs() < 0.6);
}

#[test]
fn disconnected_quartic_trim() {
    use procore::spline::{Axis, Surface};
    let cancel = AtomicBool::new(false);
    let net = |z| {
        let p: Vec<_> = (0..25)
            .map(|i| V3::new((i % 5) as f64 / 4., (i / 5) as f64 / 4., z))
            .collect();
        Surface::new(
            Axis::bezier(5).unwrap(),
            Axis::bezier(5).unwrap(),
            &p,
            &[1.; 25],
        )
        .unwrap()
    };
    // Product of two disjoint disk equations, in tensor Bernstein form.
    let disk = |x: f64, r: f64| {
        let q = [x * x, x * x - x, (1. - x) * (1. - x)];
        let p = [0.25, -0.25, 0.25];
        std::array::from_fn::<_, 9, _>(|i| r * r - q[i % 3] - p[i / 3])
    };
    let (a, b) = (disk(0.23, 0.13), disk(0.73, 0.18));
    let factor =
        |i: usize, j: usize| [1., 2., 1.][i] * [1., 2., 1.][j] / [1., 4., 6., 4., 1.][i + j];
    let mut c = [0.; 25];
    for i in 0..9 {
        for j in 0..9 {
            c[i % 3 + j % 3 + 5 * (i / 3 + j / 3)] -=
                a[i] * b[j] * factor(i % 3, j % 3) * factor(i / 3, j / 3);
        }
    }
    let s = Solid::implicit_nurbs(net(0.), net(1.), &c, &cancel).unwrap();
    assert_eq!(s.shell_count(), 2);
    assert!((s.volume() - std::f64::consts::PI * (0.13 * 0.13 + 0.18 * 0.18)).abs() < 1e-8);
    assert!((verify(&Mesh::build(&s, 0.002).unwrap()) - s.volume()).abs() < 0.002);
}
